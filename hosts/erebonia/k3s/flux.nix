{
  config,
  pkgs,
  self ? {},
  ...
}: let
  inherit (pkgs) lib;
  inherit (import ../../../lib/common/cluster/flux-images.nix {inherit pkgs;}) archives;
  bootstrap = ../../../kubernetes/bootstrap/erebonia;
  inherit (config.services) k3s;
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

  # Preserve both AddOn names and keep isolation outside Flux's pruning inventory.
  services.k3s.manifests = lib.mkIf git.enable {
    flux-pilot.source = bootstrap + "/pilot.yaml";
    flux-root.source = import ./flux-root.nix {
      inherit pkgs;
      inherit (git) source;
    };
  };

  assertions = [
    {
      assertion = !git.enable || builtins.elem "kustomize-controller" config.services.flux.operator.components;
      message = "Erebonia's Git roots require kustomize-controller.";
    }
    {
      assertion =
        !(k3s.manifests.flux-platform-roots.enable or false)
        || (git.enable && (k3s.manifests.flux-platform.enable or false));
      message = "Platform roots require the pinned Flux source and platform boundary.";
    }
  ];
}
