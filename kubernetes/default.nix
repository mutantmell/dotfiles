{pkgs}: let
  inherit (pkgs.mmell.lib) oci;
  inherit (pkgs.mmell.lib.data.cluster) charts operator flux;
  moduleFor = chart: {
    imports = [../modules/flux-bootstrap];
    services.flux-bootstrap = {
      enable = true;
      inherit chart;
      operatorImage = {
        repository = oci.imageName operator.image;
        tag = oci.tagWithDigest operator.image "v${operator.version}";
      };
      distribution = {
        inherit (flux) version;
        registry = oci.imageName flux.namespace;
      };
      components = builtins.attrNames flux.controllers;
    };
  };
  bootstrapModule = moduleFor charts.flux-operator;
  # Inspect the same autoDeployCharts output as the VM, without booting it.
  render = module:
    (import (pkgs.path + "/nixos") {
      system = "x86_64-linux";
      configuration = {
        imports = [module];
        system.stateVersion = "26.05";
        services.k3s.enable = true;
        services.k3s.package = pkgs.mmell.k3s;
      };
    }).config.services.k3s.autoDeployCharts;
  op = (render bootstrapModule).flux-operator;
  bootstrapPath = "erebonia/flux-bootstrap.yaml";
in {
  inherit bootstrapModule moduleFor render op bootstrapPath;
  manifests = pkgs.runCommand "cluster-manifests" {} ''
    install -Dm444 ${op.source} "$out/${bootstrapPath}"
  '';
}
