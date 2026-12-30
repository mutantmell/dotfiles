{
  pkgs,
  bundle,
  repositories,
}: let
  inherit (import ./flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
in {
  imports = [bootstrapModule (import ./registry.nix {inherit pkgs bundle repositories;})];

  services.k3s.images = archives;
}
