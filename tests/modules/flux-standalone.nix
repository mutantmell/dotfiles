# Exercise the Operator without registering a production source.
{pkgs, ...}: let
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
in {
  imports = [bootstrapModule];
  services.k3s.images = archives;
}
