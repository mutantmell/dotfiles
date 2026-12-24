{
  pkgs,
  op,
  registry,
  fetchOCI,
}: let
  inherit (pkgs) lib;
  inherit (registry) operator flux;
  refs =
    lib.mapAttrs (name: digest: "ghcr.io/fluxcd/${name}@${digest}") flux.controllers
    // {
      flux-operator = "${operator.repository}@${operator.digest}";
    };
  # Derive the expected Helm job image ID from the pinned k3s release bundle.
  helmImage = pkgs.runCommand "helm-image" {nativeBuildInputs = [pkgs.zstd pkgs.jq];} ''
    tar --zstd -xOf ${pkgs.k3s_1_36.airgap-images} index.json |
      jq -er '.manifests[] | select(.annotations["io.containerd.image.name"] |
        startswith("docker.io/rancher/klipper-helm:")) | "docker.io/rancher/klipper-helm@" + .digest' > "$out"
  '';
  archive = name: ref: let
    repository = lib.head (lib.splitString "@" ref);
    digest = lib.last (lib.splitString "@" ref);
    fetch = fetchOCI repository;
    # Only read verified manifests during evaluation. Nix needs their descriptors
    # to declare the individual fixed-output downloads for this VM.
    readManifest = d: builtins.fromJSON (builtins.readFile (fetch "manifests" d));
    root = readManifest digest;
    child =
      if root ? manifests
      then
        (lib.findSingle (m: m.platform.os or null == "linux" && m.platform.architecture or null == "amd64")
          (throw "No linux/amd64 image for ${ref}")
          (throw "Ambiguous linux/amd64 images for ${ref}")
          root.manifests).digest
      else digest;
    image = readManifest child;
    copy = kind: d: "cp ${fetch kind d} blobs/sha256/${lib.removePrefix "sha256:" d}";
  in
    pkgs.runCommand "${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      mkdir -p blobs/sha256
      echo '{"imageLayoutVersion":"1.0.0"}' > oci-layout
      ${copy "manifests" digest}
      ${lib.optionalString (child != digest) (copy "manifests" child)}
      ${lib.concatMapStringsSep "\n" (d: copy "blobs" d.digest) ([image.config] ++ image.layers)}
      manifest=blobs/sha256/${lib.removePrefix "sha256:" digest}
      jq --argjson size "$(stat -c%s "$manifest")" '{
        schemaVersion: 2,
        manifests: [{mediaType, digest: "${digest}", size: $size,
          annotations: {"io.containerd.image.name": "${repository}:preloaded"}}]
      }' "$manifest" > index.json
      tar --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" index.json oci-layout blobs
    '';
in
  pkgs.testers.runNixOSTest {
    name = "flux-bootstrap";
    nodes.machine = {
      imports = [../tests/lib/test-minimal-base.nix];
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
        images = [pkgs.k3s_1_36.airgap-images] ++ lib.mapAttrsToList archive refs;
        charts."flux-operator.tgz" = op.package;
        manifests.flux-bootstrap.source = op.source;
      };
    };
    testScript = ''
      import json
      from datetime import timedelta

      refs = ${builtins.toJSON refs}
      flux = "k3s kubectl -n flux-system "
      timeout = timedelta(minutes=5)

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

          pods = json.loads(machine.succeed(flux + "get pods -o json"))["items"]
          for name, ref in refs.items():
              running = [
                  pod for pod in pods
                  if pod["metadata"]["name"].startswith(name + "-")
                  and not pod["metadata"].get("deletionTimestamp")
              ]
              assert len(running) == 1, running
              container = running[0]["status"]["containerStatuses"][0]
              assert container["ready"] and container["imageID"] == ref, container
          return machine.succeed(flux + "get fluxinstance flux -o jsonpath='{.metadata.uid}'")

      machine.start()
      try:
          uid = healthy()
          machine.succeed("k3s kubectl -n kube-system wait --for=condition=Complete job/helm-install-flux-operator --timeout=30s")
          helm = machine.succeed(
              "k3s kubectl -n kube-system get pods -l job-name=helm-install-flux-operator "
              "-o jsonpath='{.items[0].status.containerStatuses[0].imageID}'"
          )
          assert helm == machine.succeed("cat /etc/helm-image").strip(), helm
          machine.succeed(flux + "delete deployment notification-controller")
          machine.succeed(flux + "annotate fluxinstance flux reconcile.fluxcd.io/requestedAt=$(date +%s)")
          assert healthy() == uid
          machine.succeed("systemctl restart k3s")
          assert healthy() == uid
      finally:
          print(machine.execute("k3s kubectl get pods -A -o wide; k3s kubectl get events -A | tail -40; k3s crictl images --digests"))
    '';
  }
