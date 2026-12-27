{
  config,
  pkgs,
  inputs,
  lib,
  ...
}: let
  images = import ./woodpecker-images.nix {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };
  local = import ../../../lib/common/cluster/local-images {inherit pkgs images;};
  # Scope build admission to Woodpecker. Platform pods must be able to
  # bootstrap without these runtime and image constraints.
  buildsNamespace = "woodpecker-builds";

  # Exact image references allowed in CI build pods. These are preloaded through
  # services.k3s.images in woodpecker-ci.nix, so this is an allowlist of the
  # node-local CI platform images, not a broad registry trust policy.
  allowedBuildImages = with pkgs.mmell.lib.data.cluster.refs; [agent pluginGit "@pluginGitInternalCa@" "@workspaceInit@" "@dotfilesCiNix@"];

  mkBuildsMatch = {
    any = [
      {
        resources = {
          kinds = ["Pod"];
          namespaces = [buildsNamespace];
        };
      }
    ];
  };
in {
  # Kyverno Helm chart, pinned. Lean single-node install: keep only the
  # admission controller (the webhook that enforces validate policies). The
  # background, reports, and cleanup controllers are for policy-report
  # generation, mutate-existing, and CleanupPolicy — none of which the
  # admission-time Enforce policies below need — so they are disabled to save
  # memory on erebonia.
  services.k3s.autoDeployCharts.kyverno = {
    targetNamespace = "kyverno";
    createNamespace = true;
    values = {
      admissionController.replicas = 1;
      backgroundController.enabled = false;
      reportsController.enabled = false;
      cleanupController.enabled = false;
    };
  };

  # ClusterPolicies scoped to woodpecker-builds. `background: false` since the
  # background controller is disabled; enforcement is at admission only. Uses
  # rule-level `validate.failureAction` (Kyverno 1.12+; the spec-level
  # `validationFailureAction` is deprecated).
  services.k3s.manifests.kyverno-builds-policies.source = local.manifest ["workspaceInit" "pluginGitInternalCa" "dotfilesCiNix"] [
    {
      apiVersion = "kyverno.io/v1";
      kind = "ClusterPolicy";
      metadata.name = "require-runsc-in-builds";
      spec = {
        background = false;
        rules = [
          {
            name = "require-runsc";
            match = mkBuildsMatch;
            validate = {
              failureAction = "Enforce";
              message = "Pods in ${buildsNamespace} must set runtimeClassName: runsc (gVisor sandbox).";
              pattern.spec.runtimeClassName = "runsc";
            };
          }
          {
            name = "require-build-identity";
            match = mkBuildsMatch;
            validate = {
              failureAction = "Enforce";
              message = "Build pods must use the unprivileged build account without Kubernetes tokens.";
              pattern.spec = {
                serviceAccountName = "woodpecker-build-step";
                "=(automountServiceAccountToken)" = false;
                "=(volumes)" = [
                  {
                    "=(projected)".sources = [
                      {"X(serviceAccountToken)" = "null";}
                    ];
                  }
                ];
              };
            };
          }
        ];
      };
    }
    # Woodpecker 3.15 hardcodes this tag and Always for non-root workspace
    # setup. Resolve it before validation without allowing tags in build steps.
    {
      apiVersion = "kyverno.io/v1";
      kind = "ClusterPolicy";
      metadata = {
        name = "pin-woodpecker-workspace-init";
        annotations."pod-policies.kyverno.io/autogen-controllers" = "none";
      };
      spec = {
        background = false;
        rules = [
          {
            name = "pin-busybox-init";
            match = mkBuildsMatch;
            mutate.foreach = [
              {
                list = "request.object.spec.initContainers || `[]`";
                preconditions.all = [
                  {
                    key = "{{ element.name }}";
                    operator = "Equals";
                    value = "init-*";
                  }
                  {
                    key = "{{ element.image }}";
                    operator = "Equals";
                    value = "busybox:stable-musl";
                  }
                  {
                    key = "{{ element.imagePullPolicy || '' }}";
                    operator = "Equals";
                    value = "Always";
                  }
                ];
                patchStrategicMerge.spec.initContainers = [
                  {
                    name = "{{ element.name }}";
                    image = "@workspaceInit@";
                    imagePullPolicy = "Never";
                  }
                ];
              }
            ];
          }
        ];
      };
    }
    {
      apiVersion = "kyverno.io/v1";
      kind = "ClusterPolicy";
      metadata.name = "restrict-image-registry-in-builds";
      spec = {
        background = false;
        rules = [
          {
            name = "validate-registry";
            match = mkBuildsMatch;
            validate = {
              failureAction = "Enforce";
              message = "Images in ${buildsNamespace} must be one of the approved preloaded Woodpecker CI images.";
              foreach = [
                {
                  list = "request.object.spec.[ephemeralContainers, initContainers, containers][]";
                  deny.conditions.all = [
                    {
                      key = "{{ element.image }}";
                      operator = "NotIn";
                      value = allowedBuildImages;
                    }
                  ];
                }
              ];
            };
          }
        ];
      };
    }
  ];
}
