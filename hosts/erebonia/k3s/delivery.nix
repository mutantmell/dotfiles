{
  pkgs,
  catalog,
}: let
  inherit (import ./flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
  inherit (catalog) repositories refs;
  tree = import ./cluster-tree.nix {inherit pkgs refs;};
  bundle = import ../../../lib/common/cluster/static-oci/bundle.nix {inherit pkgs tree;};
in {
  imports = [bootstrapModule (import ./registry.nix {inherit pkgs bundle repositories;})];

  services.k3s.images = archives;
}
