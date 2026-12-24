{pkgs}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib) oci;
  registry = pkgs.mmell.lib.data.cluster;
  inherit (registry) charts operator flux identity;
  # Build the exact autoDeployCharts resources without enabling the pilot on a host.
  bootstrap = chart: values: extraDeploy:
    (import (pkgs.path + "/nixos") {
      system = "x86_64-linux";
      configuration = {
        system.stateVersion = "26.05";
        services.k3s.enable = true;
        services.k3s.autoDeployCharts.${chart.name} =
          chart
          // {
            targetNamespace = "flux-system";
            createNamespace = true;
            inherit extraDeploy;
            extraFieldDefinitions.spec.failurePolicy = "abort";
            values = values // {nixBootstrap = identity chart;};
          };
      };
    }).config.services.k3s.autoDeployCharts.${
      chart.name
    };
  pilot = chart:
    bootstrap chart {
      web.enabled = false;
      image = {
        repository = oci.imageName operator.image;
        tag = oci.tagWithDigest operator.image "v${operator.version}";
      };
    } [
      {
        apiVersion = "fluxcd.controlplane.io/v1";
        kind = "FluxInstance";
        metadata = {
          name = "flux";
          namespace = "flux-system";
        };
        spec = {
          distribution = {
            inherit (flux) version;
            registry = oci.imageName flux.namespace;
          };
          components = builtins.attrNames flux.controllers;
        };
      }
    ];
  op = pilot charts.flux-operator;
  previous = pilot (charts.flux-operator
    // {
      version = "0.64.0";
      hash = "sha256-x0mb72xe/Ouq7u8T3j0jympbTNfIp/RKgg7hboBOKUQ=";
    });
  baseline = bootstrap charts.flux2 {
    imageAutomationController.create = false;
    imageReflectionController.create = false;
    cli.tag = flux.cli.digest;
    sourceController.tag = flux.controllers.source-controller.digest;
    helmController.tag = flux.controllers.helm-controller.digest;
    kustomizeController.tag = flux.controllers.kustomize-controller.digest;
    notificationController.tag = flux.controllers.notification-controller.digest;
  } [];
  bootstrapPath = "erebonia/flux-bootstrap.yaml";
  manifests = pkgs.runCommand "cluster-manifests" {} ''
    install -Dm444 ${op.source} "$out/${bootstrapPath}"
  '';
  # Descriptors come from registry JSON and are used in URLs and file paths.
  fetchOCI = image: kind: digest:
    # The anonymous token exchange below is specific to GHCR.
    assert image.registry == "ghcr.io";
    assert builtins.match "sha256:[0-9a-f]{64}" digest != null;
    let
      repo = image.repository;
    in
      pkgs.runCommand "oci-${kind}" {
        outputHash = lib.removePrefix "sha256:" digest;
        outputHashAlgo = "sha256";
        nativeBuildInputs = [pkgs.curl pkgs.jq pkgs.cacert];
        impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      } ''
        token=$(curl --retry 3 -fsSL "https://ghcr.io/token?service=ghcr.io&scope=repository:${repo}:pull" | jq -er .token)
        curl --retry 3 -fsSL -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' https://ghcr.io/v2/${repo}/${kind}/${digest} -o $out
      '';
  images = flux.controllers // {flux-operator = operator.image;};
  bootstrapModule = import ./bootstrap-module.nix {inherit pkgs op images fetchOCI;};
in {
  inherit manifests bootstrapModule;
  bootstrapTest = import ./bootstrap-test.nix {inherit pkgs images bootstrapModule;};
  check = assert import ./test-pins.nix {inherit pkgs registry;};
    pkgs.runCommand "cluster-dependencies" {
      nativeBuildInputs = [pkgs.kubernetes-helm (pkgs.python3.withPackages (p: [p.pyyaml p.jsonschema]))];
    } ''
      export HOME=$TMPDIR
      tar -xOf ${fetchOCI operator.image "blobs" operator.layer} data/flux-images/v${flux.version}/upstream-alpine.yaml >embedded.yaml
      python ${./validate.py} ${pkgs.writeText "registry.json" (builtins.toJSON (removeAttrs registry ["identity"]))} ${fetchOCI operator.image "manifests" operator.image.digest} ${manifests}/${bootstrapPath} ${op.package} ${baseline.source} ${baseline.package} ${previous.source} ${previous.package}
      touch $out
    '';
}
