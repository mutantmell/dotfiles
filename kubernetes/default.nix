{pkgs}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib) oci;
  registry = pkgs.mmell.lib.data.cluster;
  inherit (registry) charts operator flux identity;
  chartConfig = chart: values: extraDeploy:
    chart
    // {
      targetNamespace = "flux-system";
      createNamespace = true;
      inherit extraDeploy;
      extraFieldDefinitions.spec.failurePolicy = "abort";
      values = values // {nixBootstrap = identity chart;};
    };
  # Evaluate native NixOS output only for offline validation and inspection.
  render = chart:
    (import (pkgs.path + "/nixos") {
      system = "x86_64-linux";
      configuration = {
        system.stateVersion = "26.05";
        services.k3s.enable = true;
        services.k3s.autoDeployCharts.${chart.name} = chart;
      };
    }).config.services.k3s.autoDeployCharts.${
      chart.name
    };
  pilot = chart:
    chartConfig chart {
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
  candidate = pilot charts.flux-operator;
  op = render candidate;
  previous = render (pilot (charts.flux-operator // flux.comparisonChart));
  baseline = render (chartConfig charts.flux2 {
    imageAutomationController.create = false;
    imageReflectionController.create = false;
    cli.tag = flux.cli.digest;
    sourceController.tag = flux.controllers.source-controller.digest;
    helmController.tag = flux.controllers.helm-controller.digest;
    kustomizeController.tag = flux.controllers.kustomize-controller.digest;
    notificationController.tag = flux.controllers.notification-controller.digest;
  } []);
  bootstrapPath = "erebonia/flux-bootstrap.yaml";
  manifests = pkgs.runCommand "cluster-manifests" {} ''
    install -Dm444 ${op.source} "$out/${bootstrapPath}"
  '';
  images = flux.controllers // {flux-operator = operator.image;};
  bootstrapModule = import ./bootstrap-module.nix candidate;
  # Keep each original index digest, downloading only the VM's architecture.
  # The sandbox has no containers/policy.json. Skip signature policy only.
  # TLS, the pinned source digest and the Nix output hash are still checked.
  fetchPreload = image:
    assert builtins.match "sha256:[0-9a-f]{64}" image.digest != null; ''
      skopeo --insecure-policy copy --retry-times 3 --multi-arch linux/amd64 --preserve-digests \
        ${lib.escapeShellArg "docker://${oci.imageRef image}"} "oci:$out:latest"
    '';
  preload = name: image:
    pkgs.runCommand "vm-${name}-${builtins.hashString "sha256" (oci.imageRef image)}" {
      outputHashMode = "recursive";
      outputHash = flux.preloadHashes.${name};
      nativeBuildInputs = [pkgs.skopeo pkgs.cacert];
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
    } (fetchPreload image);
  preloads = lib.mapAttrs preload images;
  operatorBlob = digest:
    assert builtins.match "sha256:[0-9a-f]{64}" digest != null; "${preloads.flux-operator}/blobs/sha256/${lib.removePrefix "sha256:" digest}";
in {
  inherit manifests bootstrapModule images preloads fetchPreload;
  bootstrapTest = import ./bootstrap-test.nix {inherit pkgs images preloads bootstrapModule;};
  check = assert import ./test-pins.nix {inherit pkgs registry preload images;};
    pkgs.runCommand "cluster-dependencies" {
      nativeBuildInputs = [pkgs.kubernetes-helm (pkgs.python3.withPackages (p: [p.pyyaml p.jsonschema]))];
    } ''
      export HOME=$TMPDIR
      sha256sum -c <<EOF
      ${lib.removePrefix "sha256:" operator.image.digest}  ${operatorBlob operator.image.digest}
      ${lib.removePrefix "sha256:" operator.layer}  ${operatorBlob operator.layer}
      EOF
      tar -xOf ${operatorBlob operator.layer} data/flux-images/v${flux.version}/upstream-alpine.yaml >embedded.yaml
      python ${./validate.py} ${pkgs.writeText "registry.json" (builtins.toJSON (removeAttrs registry ["identity"]))} ${operatorBlob operator.image.digest} ${manifests}/${bootstrapPath} ${op.package} ${baseline.source} ${baseline.package} ${previous.source} ${previous.package}
      touch $out
    '';
}
