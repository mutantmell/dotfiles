# Render the Git inputs for standalone admission and legacy k3s fixtures.
{
  pkgs,
  images,
}: let
  inherit (import ../../lib/common/cluster/local-images {inherit pkgs images;}) refs;
  tree = import ./flux-tree.nix {
    inherit (pkgs) lib;
    host = "erebonia";
  };
  host = "${tree}/hosts/erebonia/kubernetes";
  render = name: filter: keys:
    pkgs.runCommand "woodpecker-${name}.json" {nativeBuildInputs = [pkgs.kustomize pkgs.yq-go];} ''
      kustomize build ${host}/workloads/${name} > resources.yaml
      yq eval-all -o=json '[select(${filter})] | {"apiVersion":"v1","kind":"List","items":.}' \
        ${host}/infrastructure/ci/woodpecker-agent-root.yaml resources.yaml > "$out"
      ${pkgs.lib.concatMapStrings (key: ''
          substituteInPlace "$out" --replace-fail '${"$"}{${key}}' "$(cat ${refs.${key}})"
        '')
        keys}
    '';
in {
  policies = render "build-policies" "fileIndex == 1" ["agent" "pluginGit" "workspaceInit" "pluginGitInternalCa" "dotfilesCiNix"];
  builds = render "woodpecker-agent" ".kind == \"Namespace\" or (fileIndex == 1 and .kind != \"Deployment\" and .kind != \"Secret\")" [];
}
