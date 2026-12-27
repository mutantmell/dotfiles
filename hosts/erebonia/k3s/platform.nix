# Import only after retiring the previous writer. See docs/cert-manager-handoff.md.
{
  config,
  lib,
  ...
}: {
  assertions = [
    {
      assertion = config.services.flux-git.enable && !(config.services.k3s.autoDeployCharts ? cert-manager);
      message = "Platform adoption requires the pinned Flux source and retirement of the k3s cert-manager chart.";
    }
  ];
  services.k3s.manifests.flux-platform.content = import ../../../kubernetes/platform.nix {
    inherit lib;
    inherit (config.services.flux-git) path;
    name = "platform";
    installers.cert-manager = import ./cert-manager-flux.nix {inherit lib;};
  };
}
