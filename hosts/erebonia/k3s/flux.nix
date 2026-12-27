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
    # Stage platform.yaml before roots.yaml. See docs/cert-manager-handoff.md.
  };

  assertions = [
    {
      assertion = !git.enable || builtins.elem "kustomize-controller" config.services.flux.operator.components;
      message = "Erebonia's Git roots require kustomize-controller.";
    }
    {
      assertion =
        !(k3s.manifests ? flux-platform-roots)
        || (git.enable && (k3s.manifests.flux-platform.enable or false) && !(k3s.autoDeployCharts ? cert-manager) && !(k3s.manifests ? stepca-clusterissuer));
      message = "Platform adoption requires the pinned Flux source, platform boundary and retirement of the k3s cert-manager chart and issuer.";
    }
  ];
}
