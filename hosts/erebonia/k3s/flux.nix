{
  pkgs,
  self ? {},
  ...
}: let
  inherit (pkgs) lib;
  inherit (import ./flux-bootstrap.nix {inherit pkgs;}) bootstrapModule archives;
in {
  imports = [bootstrapModule];

  services.k3s.images = archives;
  services.flux.git = {
    enable = lib.mkDefault true;
    revision = lib.mkOptionDefault (
      if self ? dirtyRev
      then null
      else self.rev or null
    );
    url = lib.mkDefault "https://forgejo.internal/mutantmell-net/dotfiles.git";
    caFile = lib.mkDefault pkgs.mmell.lib.data.pki.root;
    infrastructurePath = "./hosts/erebonia/kubernetes/infrastructure";
  };
}
