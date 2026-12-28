{
  config,
  pkgs,
  self ? {},
  ...
}: let
  inherit (pkgs) lib;
  inherit (import ../../../lib/common/cluster/flux-images.nix {inherit pkgs;}) archives;
  bootstrap = ../../../kubernetes/bootstrap/erebonia;
  git = config.services.flux.git;
in {
  imports = [(import ../../../lib/common/cluster/flux-bootstrap.nix {inherit pkgs;}).bootstrapModule];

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
  };

  services.k3s.manifests = lib.mkIf git.enable {
    flux-root.source = git.source;
    flux-infrastructure.source = bootstrap + "/infrastructure.yaml";
  };

  assertions = [
    {
      assertion = !git.enable || builtins.elem "kustomize-controller" config.services.flux.operator.components;
      message = "Erebonia's Git roots require kustomize-controller.";
    }
  ];
}
