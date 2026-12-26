{
  pkgs,
  self ? {},
  ...
}: let
  inherit (pkgs) lib;
  inherit (import ../../../kubernetes/flux-images.nix {inherit pkgs;}) archives;
in {
  imports = [
    (import ../../../kubernetes {inherit pkgs;}).bootstrapModule
    ../../../modules/flux-git
  ];

  # Keep core recovery independent of Git and the image registry.
  services.k3s.images = [pkgs.mmell.k3s.airgap-images] ++ archives;

  # Leave the root disabled until #366 provisions credentials and qualifies
  # a workload namespace and a published cluster directory under #207.
  services.flux-git = lib.mapAttrs (_: lib.mkOptionDefault) {
    revision =
      if self ? dirtyRev
      then null
      else self.rev or null;
    url = "https://forgejo.internal/mutantmell-net/dotfiles.git";
    path = "./kubernetes/clusters/erebonia";
    caFile = pkgs.mmell.lib.data.pki.root;
    credentialsFile = "/run/secrets/flux-git";
  };
}
