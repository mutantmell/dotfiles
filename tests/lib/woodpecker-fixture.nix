# Resolve the same OCI image references as the host for the admission checks.
{
  pkgs,
  images,
}: let
  inherit (pkgs) lib;
  inherit (import ../../hosts/erebonia/artifacts {inherit pkgs images;}) refs;
  tree = import ../../lib/common/cluster/flux-tree.nix {
    inherit (pkgs) lib;
    host = "erebonia";
  };
  host = "${tree}/hosts/erebonia/kubernetes";
  bindings = lib.importJSON ../../hosts/erebonia/artifacts/ci-bindings.json;
  # Reuse production substitutions without pulling in the worker disk.
  policies = pkgs.runCommand "woodpecker-policy-package" {} ''
    cp -r ${host}/workloads/build-policies build-policies
    ${import ../../lib/common/cluster/bind-images.nix {
      inherit lib refs;
      bindings = lib.filterAttrs (file: _: lib.hasPrefix "build-policies/" file) bindings;
    }}
    cp -r build-policies "$out"
  '';
  render = name: package: filter:
    pkgs.runCommand "woodpecker-${name}.json" {nativeBuildInputs = [pkgs.kustomize pkgs.yq-go];} ''
      kustomize build ${package} > resources.yaml
      yq eval-all -o=json '[select(${filter})] | {"apiVersion":"v1","kind":"List","items":.}' \
        ${host}/infrastructure/ci/woodpecker-agent-root.yaml resources.yaml > "$out"
    '';
in {
  policies = render "build-policies" policies "fileIndex == 1";
  builds = render "woodpecker-agent" "${host}/workloads/woodpecker-agent" ".kind == \"Namespace\" or (fileIndex == 1 and .kind != \"Deployment\" and .kind != \"Secret\")";
}
