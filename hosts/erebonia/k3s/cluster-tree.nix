{
  pkgs,
  images,
}: let
  inherit (pkgs) lib;
  source = import ../../../lib/common/cluster/flux-tree.nix {
    inherit lib;
    host = "erebonia";
  };
  # Only reviewed, quoted image slots can be replaced. Keep encrypted Secrets
  # and shared packages byte-for-byte unchanged.
  bindings = {
    "infrastructure/ci/build-admission.yaml" = ["workspaceInit" "agent" "pluginGit" "pluginGitInternalCa" "dotfilesCiNix"];
    "workloads/build-policies/policies.yaml" = ["workspaceInit" "agent" "pluginGit" "pluginGitInternalCa" "dotfilesCiNix"];
    "workloads/woodpecker-agent/agent.yaml" = ["agent"];
    "workloads/woodpecker-worker/worker.yaml" = ["ciWorker"];
  };
in
  pkgs.runCommand "erebonia-cluster" {} ''
    set -euo pipefail
    cp -r ${source} "$out"
    cd "$out/hosts/erebonia/kubernetes"
    ${lib.concatStrings (lib.mapAttrsToList (file: keys: ''
        chmod u+w ${file}
        ${lib.concatMapStrings (key: ''
            substituteInPlace ${file} --replace-fail '"${"$"}{${key}}"' "\"$(cat ${images.${key}.reference})\""
          '')
          keys}
      '')
      bindings)}
    if grep -rFn --include='*.yaml' '${"$"}{' "$out"; then
      echo "Unresolved Kubernetes artifact reference" >&2
      exit 1
    fi
  ''
