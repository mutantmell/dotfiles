# One publisher per trust boundary. Only reviewed host code supplies installers
# and their grants. The Git tree supplies sources, releases and values.
{
  lib,
  path,
  name,
  installers,
}: let
  namespace = "flux-${name}";
  publisher = "publish-${name}";
  rbac = "rbac.authorization.k8s.io";
  account = namespace: name: {
    apiVersion = "v1";
    kind = "ServiceAccount";
    metadata = {inherit namespace name;};
    automountServiceAccountToken = false;
  };
  grant = subject: scope: rules: let
    role =
      if scope == null
      then "ClusterRole"
      else "Role";
    metadata = {inherit (subject) name;} // lib.optionalAttrs (scope != null) {namespace = scope;};
    apiVersion = "${rbac}/v1";
  in [
    {
      inherit apiVersion metadata rules;
      kind = role;
    }
    {
      inherit apiVersion metadata;
      kind = "${role}Binding";
      roleRef = {
        apiGroup = rbac;
        inherit (subject) name;
        kind = role;
      };
      subjects = [(subject // {kind = "ServiceAccount";})];
    }
  ];
  publish = group: resource: {
    apiGroups = [group];
    resources = [resource];
    verbs = ["get" "list" "watch" "create" "patch"];
  };
  admission = {
    apiVersion = "admissionregistration.k8s.io/v1";
    metadata.name = publisher;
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
    (account "flux-system" publisher)
    (admission
      // {
        kind = "ValidatingAdmissionPolicy";
        spec = {
          failurePolicy = "Fail";
          matchConstraints.resourceRules = [
            {
              apiGroups = ["helm.toolkit.fluxcd.io"];
              apiVersions = ["*"];
              operations = ["CREATE" "UPDATE" "DELETE"];
              resources = ["helmreleases"];
            }
          ];
          matchConditions = [
            {
              name = "delivery";
              expression = "request.namespace == '${namespace}'";
            }
          ];
          validations = [
            {
              expression = ''
                request.operation != 'DELETE' &&
                object.spec.serviceAccountName == 'install-' + object.metadata.name &&
                object.spec.releaseName == object.metadata.name &&
                object.spec.storageNamespace == object.spec.targetNamespace &&
                size(object.spec.targetNamespace) > 0 &&
                (request.operation == 'CREATE' || object.spec.targetNamespace == oldObject.spec.targetNamespace) &&
                !has(object.spec.kubeConfig) &&
                object.spec.chartRef.kind == 'OCIRepository' &&
                !has(object.spec.chartRef.namespace)
              '';
              message = "Use the local OCI source and release-specific installer. Decommission separately.";
            }
          ];
        };
      })
    (admission
      // {
        kind = "ValidatingAdmissionPolicyBinding";
        spec = {
          policyName = publisher;
          validationActions = ["Deny"];
        };
      })
  ]
  ++ grant {
    name = publisher;
    namespace = "flux-system";
  }
  namespace [
    (publish "helm.toolkit.fluxcd.io" "helmreleases")
    (publish "source.toolkit.fluxcd.io" "ocirepositories")
  ]
  ++ lib.concatLists (lib.mapAttrsToList (release: permissions: let
      installer = account namespace "install-${release}";
    in
      [installer] ++ permissions (grant installer.metadata))
    installers)
  ++ [
    {
      apiVersion = "kustomize.toolkit.fluxcd.io/v1";
      kind = "Kustomization";
      metadata = {
        namespace = "flux-system";
        inherit name;
      };
      spec = {
        sourceRef = {
          kind = "GitRepository";
          name = "nixos";
        };
        path = "${path}/${name}";
        serviceAccountName = publisher;
        targetNamespace = namespace;
        interval = "5m";
        prune = false;
        wait = true;
        timeout = "10m";
      };
    }
  ]
