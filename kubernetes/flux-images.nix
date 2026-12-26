{pkgs}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib) oci;
  inherit (pkgs.mmell.lib.data.cluster) flux operator;
  images = flux.controllers // {flux-operator = operator.image;};
  # Keep each original index digest, downloading only the node's architecture.
  defaultPolicy = "${pkgs.skopeo}/etc/containers/default-policy.json";
  fetchPreload = image:
    assert builtins.match "sha256:[0-9a-f]{64}" image.digest != null; ''
      skopeo "''${policy[@]}" copy --retry-times 3 --multi-arch linux/amd64 --preserve-digests \
        ${lib.escapeShellArg "docker://${oci.imageRef image}"} "oci:$out:latest"
    '';
  preload = name: image:
    pkgs.runCommand "vm-${name}-${builtins.hashString "sha256" (oci.imageRef image)}" {
      outputHashMode = "recursive";
      outputHash = flux.preloadHashes.${name};
      nativeBuildInputs = [pkgs.skopeo pkgs.cacert];
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
    } ''
      policy=(--policy ${defaultPolicy})
      ${fetchPreload image}
    '';
  preloads = lib.mapAttrs preload images;
  # Skopeo provides the entire OCI layout. Add the containerd import name
  # to its outer index so k3s registers the original repository and digest.
  archive = name: layout:
    pkgs.runCommand "${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      jq --arg ref "${oci.imageName images.${name}}:preloaded" \
        '.manifests[0].annotations["io.containerd.image.name"] = $ref' ${layout}/index.json > index.json
      tar --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" index.json -C ${layout} oci-layout blobs
    '';
in {
  archives = lib.mapAttrsToList archive preloads;
  inherit images preloads preload fetchPreload defaultPolicy;
}
