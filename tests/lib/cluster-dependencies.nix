{pkgs}: let
  inherit (pkgs) lib;
  registry = pkgs.mmell.lib.data.cluster;
  inherit (registry) charts operator flux identity;
  inherit (import ../../kubernetes {inherit pkgs;}) bootstrapModule moduleFor render op manifests bootstrapPath;
  inherit (import ./flux-images.nix {inherit pkgs;}) images preload preloads;
  comparisonModule = moduleFor (charts.flux-operator // flux.comparisonChart);
  previous = (render comparisonModule).flux-operator;
  baseline =
    (render {
      services.k3s.autoDeployCharts.flux2 =
        charts.flux2
        // {
          targetNamespace = "flux-system";
          createNamespace = true;
          extraFieldDefinitions.spec.failurePolicy = "abort";
          values = {
            nixBootstrap = identity charts.flux2;
            imageAutomationController.create = false;
            imageReflectionController.create = false;
            cli.tag = flux.cli.digest;
            sourceController.tag = flux.controllers.source-controller.digest;
            helmController.tag = flux.controllers.helm-controller.digest;
            kustomizeController.tag = flux.controllers.kustomize-controller.digest;
            notificationController.tag = flux.controllers.notification-controller.digest;
          };
        };
    }).flux2;
  operatorBlob = digest:
    assert builtins.match "sha256:[0-9a-f]{64}" digest != null; "${preloads.flux-operator}/blobs/sha256/${lib.removePrefix "sha256:" digest}";
in {
  bootstrapTest = import ../modules/flux-bootstrap.nix {inherit pkgs images preloads bootstrapModule;};
  chartUpgradeTest = import ../modules/flux-bootstrap.nix {
    inherit pkgs images preloads;
    bootstrapModule = comparisonModule;
    upgrade = {
      inherit op;
      from = flux.comparisonChart.version;
      to = charts.flux-operator.version;
      # Reach a real failed Helm revision via Kubernetes Deployment validation.
      broken =
        (render {
          imports = [bootstrapModule];
          services.k3s.autoDeployCharts.flux-operator.values.strategy.type = "InvalidStrategy";
        }).flux-operator;
    };
  };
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
      python ${./validate-cluster.py} ${pkgs.writeText "registry.json" (builtins.toJSON (removeAttrs registry ["identity"]))} ${operatorBlob operator.image.digest} ${manifests}/${bootstrapPath} ${op.package} ${baseline.source} ${baseline.package} ${previous.source} ${previous.package}
      touch $out
    '';
}
