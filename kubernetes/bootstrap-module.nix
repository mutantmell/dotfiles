chart: {config, ...}: {
  assertions = [
    {
      assertion = !(config.services.k3s.autoDeployCharts ? flux2);
      message = "Remove the community flux2 chart before enabling the Flux Operator bootstrap.";
    }
  ];
  services.k3s.autoDeployCharts.flux-operator = chart;
}
