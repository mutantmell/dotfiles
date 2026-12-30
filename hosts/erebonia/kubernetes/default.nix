{
  pkgs,
  nixpkgs ? null,
  woodpecker ? import ./workloads/woodpecker/images.nix {inherit pkgs nixpkgs;},
}: let
  inherit (pkgs) lib;
  source = import ../../../lib/common/cluster/flux-tree.nix {
    inherit lib;
    host = "erebonia";
  };
  inherit (woodpecker) bindings refs;
  tree = pkgs.runCommand "erebonia-cluster" {} ''
    set -euo pipefail
    cp -r ${source} "$out"
    cd "$out/hosts/erebonia/kubernetes/workloads"
    ${import ../../../lib/common/cluster/bind-images.nix {inherit lib bindings refs;}}
    if grep -rFn --include='*.yaml' '${"$"}{' "$out"; then
      echo "Unresolved Kubernetes artifact reference" >&2
      exit 1
    fi
  '';
in {
  inherit tree;
  inherit (woodpecker) repositories;
  bundle = import ../../../lib/common/cluster/static-oci/bundle.nix {inherit pkgs tree;};
}
