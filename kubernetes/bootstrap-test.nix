{
  pkgs,
  images,
  preloads,
  bootstrapModule,
}: let
  refs = pkgs.lib.mapAttrs (_: pkgs.mmell.lib.oci.imageRef) images;
  # Skopeo provides the entire OCI layout. Add the containerd import name
  # to its outer index so k3s registers the original repository and digest.
  fixture = name: layout:
    pkgs.runCommand "${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      jq --arg ref "${pkgs.mmell.lib.oci.imageName images.${name}}:preloaded" \
        '.manifests[0].annotations["io.containerd.image.name"] = $ref' ${layout}/index.json > index.json
      tar --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" index.json -C ${layout} oci-layout blobs
    '';
  # Derive the expected Helm job image ID from the pinned k3s release bundle.
  helmImage = pkgs.runCommand "helm-image" {nativeBuildInputs = [pkgs.zstd pkgs.jq];} ''
    tar --zstd -xOf ${pkgs.k3s_1_36.airgap-images} index.json |
      jq -er '.manifests[] | select(.annotations["io.containerd.image.name"] |
        startswith("docker.io/rancher/klipper-helm:")) | "docker.io/rancher/klipper-helm@" + .digest' > "$out"
  '';
in
  pkgs.testers.runNixOSTest {
    name = "flux-bootstrap";
    nodes.machine = {
      imports = [../tests/lib/test-minimal-base.nix bootstrapModule];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 8192;
      };
      environment.etc."helm-image".source = helmImage;
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      services.k3s = {
        enable = true;
        package = pkgs.k3s_1_36;
        extraFlags = ["--disable=traefik,servicelb,metrics-server,local-storage"];
        images = [pkgs.k3s_1_36.airgap-images] ++ pkgs.lib.mapAttrsToList fixture preloads;
      };
    };
    testScript = ''
      import json
      from datetime import timedelta

      refs = ${builtins.toJSON refs}
      flux = "k3s kubectl -n flux-system "
      timeout = timedelta(minutes=5)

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
          print(machine.execute("k3s kubectl get pods -A -o wide; k3s kubectl get events -A | tail -40; k3s crictl images --digests"))
    '';
  }
