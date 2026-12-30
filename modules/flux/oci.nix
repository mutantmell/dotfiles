# Select the exact manifest of a local, single-artifact OCI layout.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.flux.oci;
  inherit (lib) mkOption types;
  operator = config.services.flux.operator;
  template = pkgs.writeText "flux-oci.json" (builtins.toJSON (import ./kubernetes/oci-source.nix {
    inherit (cfg) url certSecretName;
  }));
in {
  options.services.flux.oci = {
    enable = lib.mkEnableOption "a digest-pinned Flux OCI source";
    url = mkOption {
      type = types.strMatching "oci://[a-z0-9.:-]+/[a-z0-9._/-]+";
      description = "OCI source repository without credentials or tag.";
    };
    layout = mkOption {
      type = types.path;
      description = "Built OCI layout exported at the configured URL.";
    };
    certSecretName = mkOption {
      type = types.str;
      description = "TLS Secret provisioned in flux-system outside the store.";
    };
    pruneInfrastructure = lib.mkEnableOption "pruning retired infrastructure entries after protecting durable resources";
    infrastructurePath = mkOption {
      type = types.strMatching "[.]/[a-zA-Z0-9_-]+(/[a-zA-Z0-9_-]+)*";
      description = "Trusted Kustomize entry point in the artifact.";
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = operator.enable && lib.all (name: builtins.elem name operator.components) ["source-controller" "kustomize-controller"];
        message = "Flux OCI requires the source and Kustomize controllers.";
      }
    ];
    services.k3s.manifests = {
      flux-root.source = pkgs.runCommand "flux-oci-root.json" {} ''
        ${pkgs.jq}/bin/jq -e --slurpfile index ${cfg.layout}/index.json '
          ($index[0].manifests | select(length == 1) | .[0].digest | select(test("^sha256:[0-9a-f]{64}$"))) as $digest |
          .spec.ref.digest = $digest
        ' ${template} > "$out"
      '';
      flux-infrastructure.source = pkgs.writeText "flux-infrastructure.json" (builtins.toJSON (import ./kubernetes/infrastructure.nix {
        inherit (cfg) infrastructurePath pruneInfrastructure;
      }));
    };
  };
}
