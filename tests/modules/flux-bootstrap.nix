{
  pkgs,
  images,
  preloads,
  bootstrapModule,
  upgrade ? null,
  migration ? null,
}: let
  refs = pkgs.lib.mapAttrs (_: pkgs.mmell.lib.oci.imageRef) images;
  inherit (import ../lib/flux-images.nix {inherit pkgs;}) fixture;
  # Derive the expected Helm job image ID from the pinned k3s release bundle.
  helmImage = pkgs.runCommand "helm-image" {nativeBuildInputs = [pkgs.zstd pkgs.jq];} ''
    tar --zstd -xOf ${pkgs.mmell.k3s.airgap-images} index.json |
      jq -er '.manifests[] | select(.annotations["io.containerd.image.name"] |
        startswith("docker.io/rancher/klipper-helm:")) | "docker.io/rancher/klipper-helm@" + .digest' > "$out"
  '';
in
  pkgs.testers.runNixOSTest {
    name =
      if migration != null then "flux-migration" else if upgrade == null
      then "flux-bootstrap"
      else "flux-chart-upgrade";
    nodes.machine = {
      imports = [../lib/test-minimal-base.nix bootstrapModule];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 8192;
      };
      environment.etc = pkgs.lib.optionalAttrs (migration != null) {"candidate.yaml".source = migration.op.source;} //
        {
          "helm-image".source = helmImage;
        }
        // pkgs.lib.optionalAttrs (upgrade != null) {
          "upgrade/current.tgz".source = upgrade.op.package;
          "upgrade/current.yaml".source = upgrade.op.source;
          "upgrade/broken.yaml".source = upgrade.broken.source;
        };
      environment.systemPackages = pkgs.lib.optional (upgrade != null) pkgs.kubernetes-helm ++ pkgs.lib.optional (migration != null) pkgs.sqlite;

      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
        images = [pkgs.mmell.k3s.airgap-images] ++ pkgs.lib.mapAttrsToList (name: fixture images.${name} "preloaded" name) preloads ++ pkgs.lib.optionals (migration != null) migration.extras;
      };
    };
    testScript = ''
      import json
      from datetime import timedelta

      refs = ${builtins.toJSON refs}
      flux = "k3s kubectl -n flux-system "
      timeout = timedelta(minutes=5)

      ${builtins.readFile ../lib/flux-rbac.py}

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

      ${pkgs.lib.optionalString (upgrade != null) (builtins.readFile ./flux-chart-upgrade.py)}

      ${pkgs.lib.optionalString (migration != null) (builtins.readFile ./flux-migration.py)}

      def restart_and_repair() -> None:
          machine.succeed("systemctl restart k3s")
          assert healthy() == uid
          # Persisted Ready conditions alone cannot prove live reconciliation.
          get_uid = flux + "get deployment notification-controller -o jsonpath='{.metadata.uid}'"
          previous = machine.succeed(get_uid)
          machine.succeed(flux + "delete deployment notification-controller")
          machine.succeed(flux + "annotate fluxinstance flux reconcile.fluxcd.io/requestedAt=$(date +%s)")
          assert healthy() == uid
          assert machine.succeed(get_uid) != previous

      machine.start()
      try:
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

          ${
        if migration != null then ''migrate(machine, refs, ${builtins.toJSON migration.refs}, healthy, restart_and_repair)''
        else if upgrade == null
        then "restart_and_repair()"
        else ''rehearse(machine, healthy, restart_and_repair, "${upgrade.from}", "${upgrade.to}")''
      }
      finally:
          print(machine.execute("k3s kubectl get pods -A -o wide; k3s kubectl get events -A | tail -40; k3s crictl images --digests"))
    '';
  }
