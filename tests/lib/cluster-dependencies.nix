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
  migrationTest = let
    pins = {
      source-controller = { digest = "sha256:16f21ac1795528df80ddef51ccbb14a57b78ea26e66dc8551636ef9a3cec71b3"; hash = "sha256-H2Nqes+LQ2R+Bd5o4HaFEo12pA7Xq96Avz8CvOis83s="; };
      kustomize-controller = { digest = "sha256:e8ca82d66dafdd8ef77e0917f4adec53478075130ac61264dc0f91eb0f8cb6ce"; hash = "sha256-wwLHteCT5Bt7Vpi6/e6p5VZT5QTXlDnqgbhgUHGZ4JI="; };
      helm-controller = { digest = "sha256:d8d8fc2fb46c554e28071f1e4879be33491e71fdd3e0e41f61bb494a72c6dffc"; hash = "sha256-JipHAvVl4qRgYOe5CWwmZe01TnVS2O7mxIOdwiwWeiU="; };
      notification-controller = { digest = "sha256:ba723a55f7c7c7feedd50bb5db0ff2dd9a3b0ae85b50f61a0457184025b38c54"; hash = "sha256-tIlRiwoqFO7n/gxuFp9K6U30D0zPQW0f5aRgPg67ppc="; };

    };
    inherit (import ./flux-images.nix {inherit pkgs;}) fixture download;
    older = lib.mapAttrs (name: pin: images.${name} // {inherit (pin) digest;}) pins;
  in import ../modules/flux-bootstrap.nix {
    inherit pkgs;
    images = images // older;
    preloads = preloads // lib.mapAttrs (name: image: download name image pins.${name}.hash) older;
    bootstrapModule = {
      imports = [bootstrapModule];
      services.flux-bootstrap.distribution.version = lib.mkForce "2.7.5";
    };
    migration = {
      inherit op;
      refs = lib.mapAttrs (_: pkgs.mmell.lib.oci.imageRef) images;
      extras = lib.mapAttrsToList (name: image: fixture image "candidate" name preloads.${name}) flux.controllers;
    };
  };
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
