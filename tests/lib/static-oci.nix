{pkgs}: let
  static = ../../lib/common/cluster/static-oci;
  layout = import (static + "/bundle.nix") {
    inherit pkgs;
    tree = pkgs.writeTextDir "infra/kustomization.yaml" "resources: []";
  };
  locations = repositories: (import static {inherit pkgs repositories;}).locations;
  rejectsName = repo: !(builtins.tryEval (builtins.attrNames (locations {${repo} = layout;}))).success;
  route = repo: kind: ''~ "^/v2/${repo}/${kind}/(?<digest>sha256:[0-9a-f]{64})$"'';
  source = route "clusters/test[.]v1";
  routes = locations {
    "clusters/test.v1" = extraBlob;
    images = image.layout;
  };
  tree = routes.${source "manifests"}.root;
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
        registry = "localhost:5000";
        repository = "images";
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
  extraBlob = mutate ''
    printf private > "blobs/sha256/${builtins.hashString "sha256" "private"}"
  '';
  invalidLayers = mutate ''
    jq '.layers = {}' "$manifest" >modified
    digest=$(sha256sum modified | cut -d' ' -f1)
    jq --arg digest "sha256:$digest" --argjson size "$(stat -c %s modified)" \
      '.manifests[0] += {$digest, $size}' index.json >index.tmp
    mv index.tmp index.json
    mv modified "blobs/sha256/$digest"
  '';
  rejected = badLayout:
    pkgs.testers.testBuildFailure (locations {"clusters/test.v1" = badLayout;}).${source "manifests"}.root;
in
  assert rejectsName "a;return 200" && rejectsName "../outside";
  assert builtins.length (builtins.attrNames routes) == 6;
  assert tree == routes.${source "blobs"}.root;
  assert tree != routes.${route "images" "manifests"}.root;
    pkgs.runCommand "check-static-oci" {nativeBuildInputs = [pkgs.jq];} ''
      set -euo pipefail
      diff -r ${image.layout} ${(convert {inherit stream;}).layout}
      cd ${image.layout}
      digest=$(jq -er '.manifests | select(length == 1) | .[0].digest' index.json)
      echo "localhost:5000/images@$digest" | cmp - ${image.reference}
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
      jq -e '.annotations | has("org.opencontainers.image.revision") | not' "$manifest"
      repo=${tree}/v2/clusters/test.v1
      test "$(readlink "$repo/manifests/$digest")" = "${extraBlob}/$manifest"
      jq -r '.config.digest,.layers[].digest' "$manifest" | while read -r blob; do
        test "$(readlink "$repo/blobs/$blob")" = "${extraBlob}/blobs/sha256/''${blob#*:}"
      done
      test "$(find ${tree} ! -type d | wc -l)" = 3
      test ! -e "$repo/blobs/sha256:${builtins.hashString "sha256" "private"}"

      grep -F FileNotFoundError ${rejected (mutate ''rm "$layer"'')}/testBuildFailure.log
      grep -F 'corrupt blob' ${rejected (mutate ''echo corrupt > "$manifest"'')}/testBuildFailure.log
      grep -F 'corrupt blob' ${rejected (mutate ''printf x | dd of="$layer" conv=notrunc'')}/testBuildFailure.log
      grep -F 'expected regular blob' ${rejected (mutate ''mv "$layer" backup; ln -s ../../backup "$layer"'')}/testBuildFailure.log
      grep -F 'unsupported manifest' ${rejected (mutate ''sed -i s/vnd.oci.image.manifest/invalid/ index.json'')}/testBuildFailure.log
      grep -F 'unsupported manifest' ${rejected invalidLayers}/testBuildFailure.log
      touch "$out"
    ''
