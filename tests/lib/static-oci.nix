{pkgs}: let
  static = ../../lib/common/cluster/static-oci;
  revision = builtins.hashString "sha1" "fixture";
  layout = import (static + "/bundle.nix") {
    inherit pkgs revision;
    tree = pkgs.writeTextDir "infra/kustomization.yaml" "resources: []";
  };
  routes = import static {
    inherit pkgs;
    repositories."clusters/test" = layout;
  };
  # Use the same input through both transports so a full layout diff
  # catches nondeterminism as well as stream-specific differences.
  name = "localhost/static-oci-test";
  stream = pkgs.dockerTools.streamLayeredImage {
    inherit name;
    tag = "test";
    contents = [(pkgs.writeTextDir "test" "OCI layer")];
  };
  archive = pkgs.runCommand "static-oci-test.tar" {} ''
    ${stream} >"$out"
  '';
  convert = input:
    import (static + "/image.nix") (input
      // {
        inherit pkgs;
        sourceTag = "${name}:test";
      });
  image = convert {inherit archive;};
  mutate = script:
    pkgs.runCommand "broken-layout" {nativeBuildInputs = [pkgs.jq];} ''
      cp -r ${layout} "$out"
      chmod -R u+w "$out"
      cd "$out"
      manifest=blobs/sha256/$(jq -r '.manifests[0].digest | split(":")[1]' index.json)
      layer=blobs/sha256/$(jq -r '.layers[0].digest | split(":")[1]' "$manifest")
      ${script}
    '';
in
  pkgs.runCommand "check-static-oci" {nativeBuildInputs = [pkgs.jq pkgs.python3];} ''
    set -euo pipefail
    diff -r ${image} ${convert {inherit stream;}}
    cd ${image}
    digest=$(jq -er '.manifests | select(length == 1) | .[0].digest' index.json)
    manifest=blobs/sha256/''${digest#*:}
    config=$(jq -er '.config.digest' "$manifest")
    jq -e '.mediaType == "application/vnd.oci.image.manifest.v1+json"
           and (.layers | length > 0)
           and all(.layers[]; .mediaType == "application/vnd.oci.image.layer.v1.tar+gzip")' "$manifest"
    jq -r '.layers[].digest' "$manifest" | while read -r layer; do
      gzip -dc "blobs/sha256/''${layer#*:}" | sha256sum | cut -d' ' -f1
    done >"$TMPDIR/hashes"
    jq -r '.rootfs.diff_ids[] | split(":")[1]' "blobs/sha256/''${config#*:}" >"$TMPDIR/expected"
    diff "$TMPDIR/expected" "$TMPDIR/hashes"

    diff -r ${layout} ${layout.overrideAttrs {name = "repeat-layout";}}
    cd ${layout}
    digest=$(jq -r '.manifests[0].digest' index.json)
    manifest=blobs/sha256/''${digest#*:}
    jq -e '.annotations["org.opencontainers.image.revision"] == "${revision}"' "$manifest"
    grep -F "location = /v2/clusters/test/manifests/$digest {" ${routes}
    test "$(grep -c '^  alias ' ${routes})" = 3
    cd "$TMPDIR"
    reject() {
      if python ${static}/render.py "$(jq -cn --arg name "$1" --arg layout "$2" '{($name): $layout}')" >/dev/null 2>error; then
        echo "unexpectedly accepted $1 $2" >&2
        exit 1
      fi
      grep -F "$3" error
    }
    reject 'a;return 200' ${layout} 'unsupported repository'
    reject '../outside' ${layout} 'unsupported repository'
    reject test ${mutate ''rm "$layer"''} FileNotFoundError
    reject test ${mutate ''echo corrupt > "$manifest"''} 'corrupt blob'
    reject test ${mutate ''printf x | dd of="$layer" conv=notrunc''} 'corrupt blob'
    reject test ${mutate ''mv "$layer" backup; ln -s ../../backup "$layer"''} 'expected regular blob'
    touch "$out"
  ''
