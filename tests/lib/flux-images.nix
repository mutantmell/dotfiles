{pkgs}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib) oci;
  inherit (pkgs.mmell.lib.data.cluster) flux operator;
  images = flux.controllers // {flux-operator = operator.image;};
  # Keep each original index digest, downloading only the VM's architecture.
  defaultPolicy = "${pkgs.skopeo}/etc/containers/default-policy.json";
  fetchPreload = image:
    assert builtins.match "sha256:[0-9a-f]{64}" image.digest != null; ''
      skopeo "''${policy[@]}" copy --retry-times 3 --multi-arch linux/amd64 --preserve-digests \
        ${lib.escapeShellArg "docker://${oci.imageRef image}"} "oci:$out:latest"
    '';
  download = name: image: hash:
    pkgs.runCommand "vm-${name}-${builtins.hashString "sha256" (oci.imageRef image)}" {
      outputHashMode = "recursive";
      outputHash = hash;
      nativeBuildInputs = [pkgs.skopeo pkgs.cacert];
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
    } ''
      policy=(--policy ${defaultPolicy})
      ${fetchPreload image}
    '';
  preload = name: image: download name image flux.preloadHashes.${name};
  preloads = lib.mapAttrs preload images;
  # Skopeo provides the entire OCI layout. Add the containerd import name
  # to its outer index so k3s registers the original repository and digest.
  fixture = image: tag: name: layout:
    pkgs.runCommand "${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      jq --arg ref "${pkgs.mmell.lib.oci.imageName image}:${tag}" \
        '.manifests[0].annotations["io.containerd.image.name"] = $ref' ${layout}/index.json > index.json
      tar --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" index.json -C ${layout} oci-layout blobs
    '';
in {
  inherit download fixture images preloads preload fetchPreload defaultPolicy;
}
