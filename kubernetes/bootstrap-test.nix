{
  pkgs,
  op,
  registry,
}: let
  inherit (pkgs) lib;
  inherit (registry) operator flux;
  # To refresh an OCI archive after a pin change, set its hash to lib.fakeHash
  # and record the hash reported by the fixed-output build.
  hashes = {
    flux-operator = "sha256-fb9yp1EfZ6iAFP/0+3IW6NTzjJ2Snuj5qb5HbvHsiN4=";
    helm-controller = "sha256-cXhReHawSr+PkkASx24bHmyKcuNcTJQuyrFq3rPsLjI=";
    source-controller = "sha256-csLftM00u87jvoak64TVsWPSMb3GL5zaUwGXIelJlxg=";
    notification-controller = "sha256-ePeCcFTrblB2zK/AQyhXrxfNGw1uSa/nKHzquUjVY+g=";
    kustomize-controller = "sha256-a6W1PWOpGLmLdlyZ4U5h1u8ozCJf083Y0IwSw6JxTO0=";
  };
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
    # Preserve the upstream index even though the VM needs only its amd64 child.
    image =
      pkgs.runCommand "flux-${name}-${lib.removePrefix "sha256:" digest}" {
        outputHashMode = "recursive";
        outputHash = hashes.${name};
        nativeBuildInputs = [pkgs.skopeo pkgs.cacert];
        impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      } ''
        mkdir -p "$out"
        skopeo inspect --raw docker://${ref} > "$out/manifest"
        skopeo --insecure-policy copy --preserve-digests docker://${ref} oci:"$out/oci":latest
      '';
    digest = lib.last (lib.splitString "@" ref);
  in
    pkgs.runCommand "${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      cp -r ${image}/oci .
      chmod -R u+w oci
      cd oci
      manifest=${image}/manifest
      echo "${lib.removePrefix "sha256:" digest}  $manifest" | sha256sum -c -
      cp -f "$manifest" blobs/sha256/${lib.removePrefix "sha256:" digest}
      jq --argjson size "$(stat -c%s "$manifest")" '{
        schemaVersion: 2,
        manifests: [{mediaType, digest: "${digest}", size: $size,
          annotations: {"io.containerd.image.name": "${lib.head (lib.splitString "@" ref)}:preloaded"}}]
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
