{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.flux.git;
  bootstrap = config.services.flux.operator;
  inherit (lib) mkOption types;
in {
  options.services.flux.git = {
    enable = lib.mkEnableOption "a commit-pinned Flux Git source";
    revision = mkOption {
      type = types.nullOr types.str;
      description = "Full Git commit of this generation. Null rejects an unversioned build.";
    };
    url = mkOption {
      type = types.strMatching "https://[^@[:space:]]+";
      description = "Read-only HTTPS Git remote without credentials.";
    };
    source = mkOption {
      type = types.path;
      readOnly = true;
      description = "Kubernetes List containing the public CA Secret and pinned GitRepository for host delivery.";
    };
    caFile = mkOption {
      type = types.path;
      description = "Public CA certificate for the Git server.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = bootstrap.enable && builtins.elem "source-controller" bootstrap.components;
        message = "Flux Git requires the Flux Operator bootstrap with source-controller.";
      }
      {
        assertion = cfg.revision != null && cfg.revision != "0000000000000000000000000000000000000000" && builtins.match "[0-9a-f]{40}" cfg.revision != null;
        message = "Flux Git requires a full, clean Git revision.";
      }
    ];

    services.flux.git.source = pkgs.writeText "flux-git.json" (builtins.toJSON (import ./kubernetes/git-source.nix {
      inherit (cfg) url revision;
      caCertificate = builtins.readFile cfg.caFile;
    }));
  };
}
