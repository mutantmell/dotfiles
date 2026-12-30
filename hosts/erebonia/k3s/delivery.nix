{
  pkgs,
  publications,
}: let
  inherit (import ./flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
  inherit (publications) repositories images;
  tree = import ./cluster-tree.nix {inherit pkgs images;};
  bundle = import ../../../lib/common/cluster/static-oci/bundle.nix {inherit pkgs tree;};
in {
  imports = [bootstrapModule (import ./registry.nix {inherit pkgs bundle repositories;})];

  services.k3s.images = archives;
}
