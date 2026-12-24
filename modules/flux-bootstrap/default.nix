# Import on a k3s server and supply the selected chart and Flux distribution.
{
  config,
  lib,
  ...
}: let
  cfg = config.services.flux-bootstrap;
  inherit (lib) mkOption types;
in {
  options.services.flux-bootstrap = {
    enable = lib.mkEnableOption "Flux Operator bootstrap via k3s";
    chart = mkOption {
      type = types.attrsOf types.str;
      description = "Pinned flux-operator autoDeployCharts source (name, repo, version and hash).";
    };
    operatorImage = mkOption {
      type = types.attrsOf types.str;
      description = "Helm image values for the Operator, including its digest in tag.";
    };
    distribution = mkOption {
      type = types.attrsOf types.str;
      description = "FluxInstance distribution version and registry.";
    };
    components = mkOption {
      type = types.listOf types.str;
      description = "Flux controllers to install.";
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.services.k3s.enable && config.services.k3s.role == "server";
        message = "Flux bootstrap requires an enabled k3s server.";
      }
      {
        assertion = !(config.services.k3s.autoDeployCharts ? flux2);
        message = "Remove the community flux2 chart before enabling the Flux Operator bootstrap.";
      }
    ];
    services.k3s.autoDeployCharts.flux-operator =
      cfg.chart
      // {
        targetNamespace = "flux-system";
        createNamespace = true;
        extraFieldDefinitions.spec.failurePolicy = "abort";
        values = {
          web.enabled = false;
          image = cfg.operatorImage;
          # Make chart-only updates visible even when the local chart URL is stable.
          nixBootstrap = {inherit (cfg.chart) version hash;};
        };
        extraDeploy = [
          {
            apiVersion = "fluxcd.controlplane.io/v1";
            kind = "FluxInstance";
            metadata = {
              name = "flux";
              namespace = "flux-system";
            };
            spec = {
              inherit (cfg) distribution components;
              # The bundled binding also names optional controllers that are absent.
              kustomize.patches = [
                {
                  target = {
                    group = "rbac.authorization.k8s.io";
                    kind = "ClusterRoleBinding";
                    name = "crd-controller(-flux-system)?";
                  };
                  patch = builtins.toJSON [
                    {
                      op = "replace";
                      path = "/subjects";
                      value =
                        map (name: {
                          kind = "ServiceAccount";
                          namespace = "flux-system";
                          inherit name;
                        })
                        cfg.components;
                    }
                  ];
                }
              ];
            };
          }
        ];
      };
  };
}
