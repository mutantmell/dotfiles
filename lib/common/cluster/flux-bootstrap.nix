{
  pkgs,
  host,
  controllerDigests,
  preloadHashes,
}: let
  inherit (pkgs.mmell.lib) oci;
  base = pkgs.mmell.lib.data.cluster;
  inherit (base) charts operator;
  flux =
    base.flux
    // {
      inherit preloadHashes;
      controllers =
        pkgs.lib.mapAttrs (name: digest: {
          inherit (base.flux.namespace) registry;
          repository = "${base.flux.namespace.repository}/${name}";
          inherit digest;
        })
        controllerDigests;
    };
  imageSet = import ./flux-images.nix {inherit pkgs flux operator;};
  moduleFor = chart: {
    imports = [../../../modules/flux];
    services.flux.operator = {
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
  renderOperator = chart:
    (import (pkgs.path + "/nixos") {
      system = "x86_64-linux";
      configuration = {
        imports = [(moduleFor chart)];
        system.stateVersion = "26.05";
        services.k3s.enable = true;
        services.k3s.package = pkgs.mmell.k3s;
      };
    }).config.services.k3s.autoDeployCharts.flux-operator;
  op = renderOperator charts.flux-operator;
  bootstrapPath = "${host}/flux-bootstrap.yaml";
in
  imageSet
  // {
    registry = base // {inherit flux;};
    inherit bootstrapModule renderOperator op bootstrapPath;
    manifests = pkgs.runCommand "cluster-manifests" {} ''
      install -Dm444 ${op.source} "$out/${bootstrapPath}"
    '';
  }
