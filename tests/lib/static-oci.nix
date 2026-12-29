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
