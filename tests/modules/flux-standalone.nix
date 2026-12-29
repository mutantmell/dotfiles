# The isolated Git fixtures exercise the reusable bootstrap independently
# of Erebonia's production OCI delivery.
{pkgs, ...}: let
  inherit (import ../../hosts/erebonia/k3s/flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
in {
  imports = [bootstrapModule];
  services.k3s.images = archives;
  services.flux.git = {
    enable = pkgs.lib.mkDefault true;
    caFile = pkgs.mmell.lib.data.pki.root;
    infrastructurePath = "./hosts/erebonia/kubernetes/infrastructure";
  };
}
