{
  pkgs,
  images,
}: let
  refs = pkgs.lib.mapAttrs (_: pkgs.mmell.lib.oci.imageRef) images;
  # Only import images for enabled components. Keep the original OCI descriptors
  # and blobs so the Helm job still runs by the release bundle's digest.
  bootstrapImages = bundle:
    pkgs.runCommand "flux-bootstrap-images.tar" {nativeBuildInputs = [pkgs.zstd pkgs.jq];} ''
      tar --zstd -xf ${bundle}
      jq -e '
        .manifests |= map(select(.annotations["io.containerd.image.name"] |
          test("^docker.io/rancher/(klipper-helm|mirrored-coredns-coredns|mirrored-pause):")))
        | select(.manifests | length == 3)
      ' index.json > filtered.json
      mv filtered.json index.json
      tar --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" oci-layout index.json blobs
    '';
  # Derive the expected Helm job image ID from the pinned k3s release bundle.
  helmImage = bundle:
    pkgs.runCommand "helm-image" {nativeBuildInputs = [pkgs.zstd pkgs.jq];} ''
      tar --zstd -xOf ${bundle} index.json |
        jq -er '.manifests[] | select(.annotations["io.containerd.image.name"] |
          startswith("docker.io/rancher/klipper-helm:")) | "docker.io/rancher/klipper-helm@" + .digest' > "$out"
    '';
in
  pkgs.testers.runNixOSTest {
    name = "flux-bootstrap";
    nodes.machine = {config, ...}: {
      imports = [../lib/test-minimal-base.nix ./flux-standalone.nix];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 8192;
      };
      environment.etc."helm-image".source = helmImage config.services.k3s.package.airgap-images;
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      # Skip unchanged image archives on the recovery restart.
      systemd.tmpfiles.rules = ["f /var/lib/rancher/k3s/agent/images/.cache.json 0600 root root -"];
      services.flux.health = {
        intervalSeconds = 15;
        graceSeconds = 1;
      };
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        images = [(bootstrapImages config.services.k3s.package.airgap-images)];
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
      };
    };
    testScript = ''
      import json
      from datetime import timedelta

      refs = ${builtins.toJSON refs}
      flux = "k3s kubectl -n flux-system "
      timeout = timedelta(minutes=5)

      def check_controller_binding(binding: dict, controllers: set[str]) -> None:
          assert binding["roleRef"] == {
              "apiGroup": "rbac.authorization.k8s.io",
              "kind": "ClusterRole",
              "name": "crd-controller-flux-system",
          }, binding["roleRef"]
          expected = [
              {"kind": "ServiceAccount", "namespace": "flux-system", "name": name}
              for name in sorted(controllers)
          ]
          subjects = binding["subjects"]
          assert sorted(subjects, key=lambda subject: subject["name"]) == expected, subjects

      def status(pod: dict, name: str) -> dict:
          containers = pod["status"]["containerStatuses"]
          return next(c for c in containers if c["name"] == name)

      def healthy() -> str:
          machine.wait_until_succeeds(
              flux + "wait --for=condition=Ready fluxinstance/flux --timeout=10s",
              timeout=timeout,
          )
          for name in refs:
              machine.wait_until_succeeds(
                  flux + f"rollout status deployment/{name} --timeout=10s",
                  timeout=timeout,
              )

          binding = json.loads(machine.succeed(flux + "get clusterrolebinding crd-controller-flux-system -o json"))
          check_controller_binding(binding, set(refs) - {"flux-operator"})
          deployments = json.loads(machine.succeed(flux + "get deployments -o json"))["items"]
          selectors = {d["metadata"]["name"]: d["spec"]["selector"]["matchLabels"] for d in deployments}
          assert set(selectors) == set(refs), selectors
          pods = json.loads(machine.succeed(flux + "get pods -o json"))["items"]
          for name, ref in refs.items():
              labels = selectors[name]
              running = [
                  pod for pod in pods
                  if not pod["metadata"].get("deletionTimestamp")
                  and pod["status"]["phase"] == "Running"
                  and labels.items() <= pod["metadata"]["labels"].items()
              ]
              assert labels and running, (name, pods)
              for pod in running:
                  container = status(pod, "manager")
                  assert container["ready"] and container["imageID"] == ref, container
          return machine.succeed(flux + "get fluxinstance flux -o jsonpath='{.metadata.uid}'")

      machine.start()
      try:
          # Cold image imports delay node registration on nested VM runners.
          # Give Flux its own readiness window once Kubernetes can schedule pods.
          machine.wait_until_succeeds(
              "k3s kubectl wait --for=condition=Ready node/machine --timeout=10s",
              timeout=timedelta(minutes=10),
          )
          uid = healthy()
          machine.succeed("k3s kubectl -n kube-system wait --for=condition=Complete job/helm-install-flux-operator --timeout=30s")
          completed = json.loads(machine.succeed(
              "k3s kubectl -n kube-system get pods -l job-name=helm-install-flux-operator "
              "--field-selector=status.phase=Succeeded -o json"
          ))["items"]
          assert completed, "No successful Helm installation pod"
          expected = machine.succeed("cat /etc/helm-image").strip()
          for pod in completed:
              helm = status(pod, "helm")
              assert helm["imageID"] == expected, helm

          with subtest("Health timer detects an unavailable API and clears failure"):
              machine.succeed("systemctl is-active flux-health.timer")
              # Ask for a new report now the controllers are available. The
              # first cold-start report may precede the FluxInstance.
              machine.succeed(flux + "annotate fluxreport flux reconcile.fluxcd.io/requestedAt=$(date +%s) --overwrite")
              machine.wait_until_succeeds(
                  "journalctl -u flux-health -o cat | grep -q 'Flux healthy'",
                  timeout=timeout,
              )
              # Break only the monitor's client. Let the timer do both transitions.
              override = "/run/systemd/system/flux-health.service.d"
              machine.succeed(
                  f"mkdir -p {override}",
                  f"printf '[Service]\nEnvironment=KUBECONFIG=/dev/null\n' > {override}/offline.conf",
                  "systemctl daemon-reload",
              )
              machine.wait_until_succeeds("systemctl is-failed flux-health.service", timeout=90)
              machine.succeed(f"rm {override}/offline.conf", "systemctl daemon-reload")
              machine.wait_until_succeeds(
                  "test $(systemctl show flux-health.service -p Result --value) = success && "
                  "test $(systemctl show flux-health.service -p ActiveState --value) = inactive",
                  timeout=90,
              )

          machine.succeed("systemctl restart k3s")
          assert healthy() == uid
          # Persisted Ready conditions alone cannot prove live reconciliation.
          get_uid = flux + "get deployment notification-controller -o jsonpath='{.metadata.uid}'"
          previous = machine.succeed(get_uid)
          machine.succeed(flux + "delete deployment notification-controller")
          machine.succeed(flux + "annotate fluxinstance flux reconcile.fluxcd.io/requestedAt=$(date +%s)")
          assert healthy() == uid
          assert machine.succeed(get_uid) != previous
      finally:
          print(machine.execute("journalctl -u flux-health --no-pager | tail -25; k3s kubectl -n flux-system get fluxreport/flux -o json"))
          print(machine.execute("k3s kubectl get pods -A -o wide; k3s kubectl get events -A | tail -40; k3s crictl images --digests"))
    '';
  }
