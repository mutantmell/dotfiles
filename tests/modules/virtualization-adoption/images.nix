{
  pkgs,
  networkOnly,
}: let
  pins = builtins.fromJSON (builtins.readFile ./images.json);
  # Fetch large guest images as individually retryable OCI blobs. Keep the
  # original manifest bytes so containerd can resolve the same image ID.
  guest = name: pin: let
    inherit (pkgs) lib;
    url = "https://quay.io/v2/kubevirt/${name}";
    hex = lib.removePrefix "sha256:";
    fetch = type: digest:
      pkgs.fetchurl {
        url = "${url}/${type}/${digest}";
        name = hex digest;
        sha256 = hex digest;
      };
    manifest = fetch "manifests" pin.digest;
  in
    pkgs.runCommand "virtualization-${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      mkdir -p blobs/sha256
      ln -s ${manifest} blobs/sha256/${hex pin.digest}
      ${lib.concatMapStringsSep "\n" (digest: "ln -s ${fetch "blobs" digest} blobs/sha256/${hex digest}") pin.blobs}
      jq -r '.config.digest, .layers[].digest' ${manifest} | while read -r digest; do
        test -f "blobs/sha256/''${digest#sha256:}"
      done
      echo '{"imageLayoutVersion":"1.0.0"}' >oci-layout
      jq -n --argjson size "$(stat -c %s ${manifest})" '{
        schemaVersion:2, manifests:[{mediaType:"application/vnd.oci.image.manifest.v1+json",
         digest:"${pin.digest}",size:$size,annotations:{"io.containerd.image.name":"${pin.repository}:${pin.tag}"}}]
      }' >index.json
      tar -h --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" index.json oci-layout blobs
    '';
  archive = name: pin: let
    layout =
      pkgs.runCommand "virtualization-${name}" {
        nativeBuildInputs = [pkgs.skopeo pkgs.cacert];
        outputHashMode = "recursive";
        outputHash = pin.hash;
        impureEnvVars = pkgs.lib.fetchers.proxyImpureEnvVars;
      } ''
        skopeo --policy ${pkgs.skopeo}/etc/containers/default-policy.json copy --retry-times 3 \
          --preserve-digests docker://${pin.repository}@${pin.digest} oci:$out:latest
      '';
  in
    pkgs.runCommand "virtualization-${name}.tar" {nativeBuildInputs = [pkgs.jq];} ''
      jq --arg ref "${pin.repository}:${pin.tag}" '.manifests[0].annotations["io.containerd.image.name"] = $ref' ${layout}/index.json >index.json
      tar --sort=name --mtime=@1 --owner=0 --group=0 -cf "$out" index.json -C ${layout} oci-layout blobs
    '';
in
  pkgs.lib.mapAttrsToList (name: pin:
    (
      if pin ? blobs
      then guest
      else archive
    )
    name
    pin)
  (
    if networkOnly
    then pkgs.lib.getAttrs ["hardened-multus-cni" "hardened-cni-plugins" "macvtap-cni"] pins
    else pins
  )
