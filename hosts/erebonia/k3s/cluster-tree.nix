{
  pkgs,
  refs,
}: let
  inherit (pkgs) lib;
  source = import ../../../lib/common/cluster/flux-tree.nix {
    inherit lib;
    host = "erebonia";
  };
  bindings = lib.importJSON ../artifacts/ci-bindings.json;
in
  pkgs.runCommand "erebonia-cluster" {} ''
    set -euo pipefail
    cp -r ${source} "$out"
    cd "$out/hosts/erebonia/kubernetes/workloads"
    ${import ../../../lib/common/cluster/bind-images.nix {inherit lib bindings refs;}}
    if grep -rFn --include='*.yaml' '${"$"}{' "$out"; then
      echo "Unresolved Kubernetes artifact reference" >&2
      exit 1
    fi
  ''
