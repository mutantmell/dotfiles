{
  config,
  lib,
  ...
}: let
  cfg = config.services.flux-git;
  bootstrap = config.services.flux-bootstrap;
  inherit (lib) mkOption types;
  namespace = "flux-system";
  metadata = {
    name = "nixos";
    inherit namespace;
  };
  rbac = "rbac.authorization.k8s.io";
in {
  imports = [../flux-bootstrap];

  options.services.flux-git = {
    enable = lib.mkEnableOption "a commit-pinned Flux Git source for scoped Deployments";
    revision = mkOption {
      type = types.nullOr types.str;
      description = "Full Git commit of this generation. Null rejects an unversioned build.";
    };
    url = mkOption {
      type = types.strMatching "https://[^@[:space:]]+";
      description = "Read-only HTTPS Git remote without credentials.";
    };
    path = mkOption {
      type = types.strMatching "[.]/[a-zA-Z0-9_/-]+";
      description = "Cluster-specific directory in the repository.";
    };
    targetNamespace = mkOption {
      type = types.nonEmptyStr;
      description = "Existing namespace in which the root can manage Deployments.";
    };
    caFile = mkOption {
      type = types.path;
      description = "Public CA certificate for the Git server.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = bootstrap.enable && lib.all (c: builtins.elem c bootstrap.components) ["source-controller" "kustomize-controller"];
        message = "Flux Git requires the Flux bootstrap with source and kustomize controllers.";
      }
      {
        assertion = cfg.revision != null && cfg.revision != "0000000000000000000000000000000000000000" && builtins.match "[0-9a-f]{40}" cfg.revision != null;
        message = "Flux Git requires a full, clean Git revision.";
      }
      {
        assertion = !builtins.elem cfg.targetNamespace [namespace "kube-system"];
        message = "Use a dedicated workload namespace for Flux Git.";
      }
    ];

    # k3s retries AddOns while the Operator installs the Flux CRDs. Never
    # include the source or the root in the inventory they will prune.
    services.k3s.manifests.flux-root.content = [
      {
        apiVersion = "v1";
        kind = "ServiceAccount";
        inherit metadata;
      }
      {
        apiVersion = "${rbac}/v1";
        kind = "Role";
        metadata = {
          name = "flux-nixos";
          namespace = cfg.targetNamespace;
        };
        rules = [
          {
            apiGroups = ["apps"];
            resources = ["deployments"];
            verbs = ["get" "list" "watch" "create" "patch" "update" "delete"];
          }
          # Flux waits for Deployment health by inspecting child resources.
          {
            apiGroups = ["apps"];
            resources = ["replicasets"];
            verbs = ["get" "list" "watch"];
          }
          {
            apiGroups = [""];
            resources = ["pods"];
            verbs = ["get" "list" "watch"];
          }
        ];
      }
      {
        apiVersion = "${rbac}/v1";
        kind = "RoleBinding";
        metadata = {
          name = "flux-nixos";
          namespace = cfg.targetNamespace;
        };
        subjects = [(metadata // {kind = "ServiceAccount";})];
        roleRef = {
          apiGroup = rbac;
          kind = "Role";
          name = "flux-nixos";
        };
      }
      # Flux reads HTTPS trust from a Secret even for anonymous clones.
      {
        apiVersion = "v1";
        kind = "Secret";
        metadata = {
          inherit namespace;
          name = "nixos-git-ca";
        };
        stringData."ca.crt" = builtins.readFile cfg.caFile;
      }
      {
        apiVersion = "source.toolkit.fluxcd.io/v1";
        kind = "GitRepository";
        inherit metadata;
        spec = {
          interval = "1m";
          inherit (cfg) url;
          ref.commit = cfg.revision;
          secretRef.name = "nixos-git-ca";
        };
      }
      {
        apiVersion = "kustomize.toolkit.fluxcd.io/v1";
        kind = "Kustomization";
        inherit metadata;
        spec = {
          interval = "1m";
          inherit (cfg) path targetNamespace;
          serviceAccountName = metadata.name;
          sourceRef = {
            kind = "GitRepository";
            inherit (metadata) name;
          };
          prune = true;
          wait = true;
        };
      }
    ];
  };
}
