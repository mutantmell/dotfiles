# Install the boundary first. See docs/cert-manager-handoff.md before enabling roots.
{config, ...}: {
  assertions = [
    {
      assertion = config.services.flux-git.enable && !(config.services.k3s.autoDeployCharts ? cert-manager) && !(config.services.k3s.manifests ? stepca-clusterissuer);
      message = "Platform adoption requires the pinned Flux source and retirement of the k3s cert-manager chart and issuer.";
    }
  ];

  services.k3s.manifests.flux-platform.source = ../../../kubernetes/bootstrap/erebonia/platform.yaml;
  services.k3s.manifests.flux-platform-roots.source = ../../../kubernetes/bootstrap/erebonia/roots.yaml;
}
