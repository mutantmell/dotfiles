# Resolve the same OCI image references as the host for the admission checks.
{
  pkgs,
  images,
}: let
  publications = import ../../hosts/erebonia/k3s/registry-images.nix {
    inherit pkgs;
    archives = images;
  };
  tree = import ../../lib/common/cluster/flux-tree.nix {
    inherit (pkgs) lib;
    host = "erebonia";
  };
  host = "${tree}/hosts/erebonia/kubernetes";
  render = name: path: filter: keys:
    pkgs.runCommand "woodpecker-${name}.json" {nativeBuildInputs = [pkgs.kustomize pkgs.yq-go];} ''
      kustomize build ${host}/${path} > resources.yaml
      yq eval-all -o=json '[select(${filter})] | {"apiVersion":"v1","kind":"List","items":.}' \
        ${host}/infrastructure/ci/woodpecker-agent-root.yaml resources.yaml > "$out"
      ${pkgs.lib.concatMapStrings (key: ''
          substituteInPlace "$out" --replace-fail '${"$"}{${key}}' "$(cat ${publications.images.${key}.reference})"
        '')
        keys}
    '';
in {
  imageEnv = import ../../hosts/erebonia/k3s/woodpecker-environment.nix {
    inherit pkgs;
    inherit (publications) images;
  };
  policies = render "build-admission" "infrastructure/ci" ''(.apiVersion == "admissionregistration.k8s.io/v1")'' ["agent" "pluginGit" "workspaceInit" "pluginGitInternalCa" "dotfilesCiNix"];
  builds = render "woodpecker-agent" "workloads/woodpecker-agent" ".kind == \"Namespace\" or (fileIndex == 1 and .kind != \"Deployment\" and .kind != \"Secret\")" [];
}
