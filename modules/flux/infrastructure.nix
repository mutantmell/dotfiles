# The only administrative entry point. Workload publishers belong in Git.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.flux.git;
in {
  options.services.flux.git.infrastructurePath = lib.mkOption {
    type = lib.types.nullOr (lib.types.strMatching "[.]/[a-zA-Z0-9_-]+(/[a-zA-Z0-9_-]+)*");
    default = null;
    description = "Trusted repository-relative Kustomize directory. Null leaves delivery of the Git source and roots to the caller.";
  };

  config = lib.mkIf (cfg.enable && cfg.infrastructurePath != null) {
    assertions = [
      {
        assertion = builtins.elem "kustomize-controller" config.services.flux.operator.components;
        message = "Flux infrastructure requires kustomize-controller.";
      }
    ];
    services.k3s.manifests = {
      flux-root.source = cfg.source;
      flux-infrastructure.source = pkgs.writeText "flux-infrastructure.json" (builtins.toJSON {
        apiVersion = "kustomize.toolkit.fluxcd.io/v1";
        kind = "Kustomization";
        metadata = {
          name = "infrastructure";
          namespace = "flux-system";
        };
        spec = {
          sourceRef = {
            kind = "GitRepository";
            name = "nixos";
          };
          path = cfg.infrastructurePath;
          serviceAccountName = "kustomize-controller";
          interval = "5m";
          retryInterval = "30s";
          # Children depend on this apply. Waiting for them here would deadlock.
          wait = false;
          prune = false;
          deletionPolicy = "Orphan";
        };
      });
    };
  };
}
