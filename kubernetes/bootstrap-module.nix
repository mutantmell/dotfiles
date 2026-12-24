{
  pkgs,
  op,
  refs,
  fetchOCI,
}: {
  lib,
  config,
  ...
}: let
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
in {
  assertions = [
    {
      assertion = !(config.services.k3s.autoDeployCharts ? flux2);
      message = "Remove the community flux2 chart before enabling the Flux Operator bootstrap.";
    }
  ];
  services.k3s = {
    images = lib.mapAttrsToList archive refs;
    charts."flux-operator.tgz" = op.package;
    manifests.flux-bootstrap.source = op.source;
  };
}
