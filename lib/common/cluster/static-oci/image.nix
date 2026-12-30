# Convert one explicitly tagged dockerTools image into a pullable OCI layout.
# Skopeo stages streamed archives on disk. Keep temporary files in the build
# sandbox and allow only locally supplied docker-archive inputs.
{
  pkgs,
  registry,
  repository,
  archive ? null,
  stream ? null,
  sourceTag,
}:
assert (archive == null) != (stream == null);
assert builtins.match "[^[:space:]]+:[a-zA-Z0-9_][a-zA-Z0-9_.-]*" sourceTag != null;
let
  layout =
    pkgs.runCommand "static-oci-image" {
      nativeBuildInputs = [pkgs.skopeo];
      inherit sourceTag;
    } ''
      set -euo pipefail
      export HOME="$TMPDIR"
      # Use default gzip compression. Skopeo 1.25 can label raw tar layers as
      # gzip when --dest-oci-accept-uncompressed-layers is set.
      convert() {
        skopeo --tmpdir "$TMPDIR" --insecure-policy copy --format oci \
          "docker-archive:$1:$sourceTag" "oci:$out:release"
      }
      ${
        if stream == null
        then "convert ${pkgs.lib.escapeShellArg archive}"
        else "${pkgs.lib.escapeShellArg stream} | convert /dev/stdin"
      }
    '';
in {
  inherit repository layout;
  # Skopeo can change the manifest digest. Read the final index at build time.
  reference =
    pkgs.runCommand "oci-image-reference" {
      imagePrefix = "${registry}/${repository}@";
    } ''
      ${pkgs.jq}/bin/jq -er --arg prefix "$imagePrefix" '
        .manifests | select(length == 1) | .[0].digest |
        select(test("^sha256:[0-9a-f]{64}$")) | $prefix + .
      ' ${layout}/index.json > "$out"
    '';
}
