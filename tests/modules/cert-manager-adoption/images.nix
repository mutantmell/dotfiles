{
  pkgs,
  pins,
  version,
}: let
  inherit (pkgs) lib;
  archive = name: pin: let
    repo = "quay.io/jetstack/cert-manager-${name}";
    layout =
      pkgs.runCommand "vm-cert-manager-${name}" {
        nativeBuildInputs = [pkgs.skopeo pkgs.cacert];
        outputHashMode = "recursive";
        outputHash = pin.hash;
        impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      } ''
        skopeo --policy ${pkgs.skopeo}/etc/containers/default-policy.json copy --retry-times 3 \
          --preserve-digests docker://${repo}@${pin.digest} oci:$out:latest
      '';
  in
    pkgs.runCommand "cert-manager-${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      # Match the original chart's tag and retain the digest for adoption.
      jq --arg ref "${repo}:${version}" '.manifests[0].annotations["io.containerd.image.name"] = $ref' ${layout}/index.json >index.json
      tar --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" index.json -C ${layout} oci-layout blobs
    '';
in
  lib.mapAttrsToList archive pins
