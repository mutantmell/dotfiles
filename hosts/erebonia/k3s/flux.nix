{
  config,
  lib,
  pkgs,
  ...
}: let
  # TODO(#354): After fallback ends, remove fluxStage and all handoff branches.
  # Import bootstrapModule unconditionally and drop the downstream stage setting.
  stage = config.erebonia.fluxStage;
  inherit (import ../../../kubernetes {inherit pkgs;}) bootstrapModule;
in {
  imports = [../../../modules/flux-bootstrap];
  options.erebonia.fluxStage = lib.mkOption {
    type = lib.types.enum ["community" "retain" "withdraw" "operator"];
    default = "community";
    description = "Manual Flux handoff stage. Follow docs/flux-adoption.md in order.";
  };

  config = lib.mkMerge [
    (lib.mkIf (builtins.elem stage ["community" "retain"]) {
      services.k3s.autoDeployCharts.flux2 = {
        targetNamespace = "flux-system";
        createNamespace = true;
        values =
          {
            imageAutomationController.create = false;
            # Preserve the original unrecognized setting and running reflector.
            imageReflectorController.create = false;
          }
          // lib.optionalAttrs (stage == "retain") {
            crds.annotations."helm.sh/resource-policy" = "keep";
          };
      };
    })
    # Withdrawal only stops publishing the old manifest. Uninstall explicitly.
    (lib.mkIf (stage == "operator") {
      services.flux-bootstrap = bootstrapModule.services.flux-bootstrap;
    })
  ];
}
