# Nix enrolls release identities. Only the selected Git tree supplies artifacts.
{
  lib,
  path,
  enableIssuers ? false,
}: let
  # Read the same local resources as Kustomize. No YAML parser or build during evaluation.
  cluster = ../. + "/${path}";
  resources = dir: (lib.importJSON (dir + "/Kustomization")).resources;
  targets = builtins.listToAttrs (map (base: let
      release = lib.importJSON (cluster + "/platform/${base}/release.json");
    in
      lib.nameValuePair release.metadata.name release.spec.targetNamespace)
    (resources (cluster + "/platform")));
  issuerDir = cluster + "/issuers";
  issuerNames = map (file: (lib.importJSON (issuerDir + "/${file}")).metadata.name) (resources issuerDir);

  namespace = "flux-platform";
  rbac = "rbac.authorization.k8s.io";
  account = namespace: name: {
    apiVersion = "v1";
    kind = "ServiceAccount";
    metadata = {inherit namespace name;};
    automountServiceAccountToken = false;
  };
  installer = account namespace "install-platform";
  publisher = account "flux-system" "publish-platform";
  issuers = account "flux-system" "publish-issuers";
  binding = sa: scope: role: let
    kind =
      if scope == null
      then "ClusterRole"
      else "Role";
  in {
    apiVersion = "${rbac}/v1";
    kind = "${kind}Binding";
    metadata = {inherit (sa.metadata) name;} // lib.optionalAttrs (scope != null) {namespace = scope;};
    subjects = [(sa.metadata // {kind = "ServiceAccount";})];
    roleRef = {
      apiGroup = rbac;
      inherit kind;
      name = role;
    };
  };
  publish = group: resource: {
    apiGroups = [group];
    resources = [resource];
    verbs = ["get" "list" "watch" "create" "patch"];
  };
  policy = name: group: resources: expression: message: let
    base = {
      apiVersion = "admissionregistration.k8s.io/v1";
      metadata = {inherit name;};
    };
  in [
    (base
      // {
        kind = "ValidatingAdmissionPolicy";
        spec = {
          failurePolicy = "Fail";
          matchConstraints.resourceRules = [
            {
              apiGroups = [group];
              apiVersions = ["*"];
              operations = ["CREATE" "UPDATE" "DELETE"];
              inherit resources;
            }
          ];
          matchConditions = [
            {
              name = "delivery";
              expression = "request.namespace == '${namespace}'";
            }
          ];
          validations = [{inherit expression message;}];
        };
      })
    (base
      // {
        kind = "ValidatingAdmissionPolicyBinding";
        spec = {
          policyName = name;
          validationActions = ["Deny"];
        };
      })
  ];
  root = name: sa: extra: {
    apiVersion = "kustomize.toolkit.fluxcd.io/v1";
    kind = "Kustomization";
    metadata = {
      namespace = "flux-system";
      inherit name;
    };
    spec =
      {
        sourceRef = {
          kind = "GitRepository";
          name = "nixos";
        };
        path = "${path}/${name}";
        serviceAccountName = sa.metadata.name;
        interval = "5m";
        prune = false;
        wait = true;
        timeout = "10m";
      }
      // extra;
  };
in
  [
    {
      apiVersion = "v1";
      kind = "Namespace";
      metadata = {
        name = namespace;
        labels."pod-security.kubernetes.io/enforce" = "restricted";
      };
    }
  ]
  ++ policy "isolate-platform" "" ["pods"] "request.operation == 'DELETE'" "No workloads in the privileged delivery namespace."
  ++ policy publisher.metadata.name "helm.toolkit.fluxcd.io" ["helmreleases"] ''
    request.operation != 'DELETE' &&
    object.spec.serviceAccountName == '${installer.metadata.name}' &&
    object.spec.releaseName == object.metadata.name &&
    object.spec.storageNamespace == object.spec.targetNamespace &&
    ${builtins.toJSON targets}[object.metadata.name] == object.spec.targetNamespace &&
    (request.operation == 'CREATE' || object.spec.targetNamespace == oldObject.spec.targetNamespace) &&
    !has(object.spec.kubeConfig) &&
    object.spec.chartRef.kind == 'OCIRepository' &&
    !has(object.spec.chartRef.namespace)
  '' "Use an enrolled local platform release and target. Decommission separately."
  ++ [
    installer
    (binding installer null "cluster-admin")
    publisher
    {
      apiVersion = "${rbac}/v1";
      kind = "Role";
      metadata = {
        inherit namespace;
        inherit (publisher.metadata) name;
      };
      rules = [
        (publish "helm.toolkit.fluxcd.io" "helmreleases")
        (publish "source.toolkit.fluxcd.io" "ocirepositories")
      ];
    }
    (binding publisher namespace publisher.metadata.name)
    (root "platform" publisher {targetNamespace = namespace;})
  ]
  ++ lib.optionals enableIssuers [
    issuers
    {
      apiVersion = "${rbac}/v1";
      kind = "ClusterRole";
      metadata.name = issuers.metadata.name;
      rules = [
        {
          apiGroups = ["cert-manager.io"];
          resources = ["clusterissuers"];
          # Server-side apply authorizes create at the named PATCH URL on first install.
          # An empty list would grant access to all issuers.
          resourceNames = assert issuerNames != []; issuerNames;
          verbs = ["get" "create" "patch"];
        }
      ];
    }
    (binding issuers null issuers.metadata.name)
    (root "issuers" issuers {
      inherit (lib.importJSON (issuerDir + "/reconciliation.json")) dependsOn healthCheckExprs;
    })
  ]
