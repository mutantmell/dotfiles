# Existing release only. See docs/cert-manager-handoff.md before changing owner.
{
  config,
  lib,
  ...
}: let
  owner = config.erebonia.certManagerOwner;
  delivery = "flux-cert-manager";
  publisher = "publish-cert-manager";
  installer = "installer";
  rbac = "rbac.authorization.k8s.io";
  account = namespace: name: {
    apiVersion = "v1";
    kind = "ServiceAccount";
    metadata = {inherit namespace name;};
    automountServiceAccountToken = false;
  };
  # The publisher in flux-system reconciles only the isolated delivery path.
  # Helm impersonates a different account, with no access to the pilot.
  grant = namespace: subject: rules: let
    role =
      if namespace == null
      then "ClusterRole"
      else "Role";
    name =
      if subject == publisher
      then publisher
      else "install-cert-manager";
    metadata = {inherit name;} // lib.optionalAttrs (namespace != null) {inherit namespace;};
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
        inherit name;
        kind = role;
      };
      subjects = [
        {
          kind = "ServiceAccount";
          name = subject;
          namespace =
            if subject == publisher
            then "flux-system"
            else delivery;
        }
      ];
    }
  ];
  rule = group: resources: verbs: {
    apiGroups = [group];
    inherit resources verbs;
  };
  # Limit writes to reviewed resources from v1.20.2. Never grant cluster-wide
  # creation/deletion or derive grants automatically from unreviewed upgrades.
  update = group: resources: names: [
    (rule group resources ["list" "watch"])
    ((rule group resources (["get" "patch" "update"] ++ lib.optionals (lib.any (r: builtins.elem r ["roles" "clusterroles"]) resources) ["bind" "escalate"])) // {resourceNames = names;})
  ];
  components = ["cert-manager" "cert-manager-webhook" "cert-manager-cainjector"];
  roles = [
    "cert-manager-cainjector"
    "cert-manager-controller-issuers"
    "cert-manager-controller-clusterissuers"
    "cert-manager-controller-certificates"
    "cert-manager-controller-orders"
    "cert-manager-controller-challenges"
    "cert-manager-controller-ingress-shim"
    "cert-manager-controller-approve:cert-manager-io"
    "cert-manager-controller-certificatesigningrequests"
    "cert-manager-webhook:subjectaccessreviews"
  ];
  localRoles = ["cert-manager-tokenrequest" "cert-manager-webhook:dynamic-serving"];
  leaders = ["cert-manager-cainjector:leaderelection" "cert-manager:leaderelection"];
  permissions =
    grant delivery publisher [
      (rule "helm.toolkit.fluxcd.io" ["helmreleases"] ["get" "list" "watch" "create" "patch"])
      (rule "source.toolkit.fluxcd.io" ["ocirepositories"] ["get" "list" "watch" "create" "patch"])
    ]
    ++ grant "cert-manager" installer (
      [
        # Helm stores the release here. This can read namespace credentials.
        (rule "" ["secrets"] ["get" "list" "create" "update" "patch" "delete"])
        (rule "" ["pods"] ["get" "list" "watch"])
        (rule "apps" ["replicasets"] ["get" "list" "watch"])
      ]
      ++ update "" ["services" "serviceaccounts"] components
      ++ update "apps" ["deployments"] components
      ++ update rbac ["roles"] localRoles
      ++ update rbac ["rolebindings"] localRoles
    )
    ++ grant "kube-system" installer (
      update rbac ["roles"] leaders ++ update rbac ["rolebindings"] leaders
    )
    ++ grant null installer (
      update "apiextensions.k8s.io" ["customresourcedefinitions"] [
        "challenges.acme.cert-manager.io"
        "orders.acme.cert-manager.io"
        "certificaterequests.cert-manager.io"
        "certificates.cert-manager.io"
        "clusterissuers.cert-manager.io"
        "issuers.cert-manager.io"
      ]
      ++ update rbac ["clusterroles"] (roles ++ ["cert-manager-cluster-view" "cert-manager-view" "cert-manager-edit"])
      ++ update rbac ["clusterrolebindings"] roles
      ++ update "admissionregistration.k8s.io" ["mutatingwebhookconfigurations" "validatingwebhookconfigurations"] ["cert-manager-webhook"]
    );
in {
  options.erebonia.certManagerOwner = lib.mkOption {
    type = lib.types.enum ["k3s" "held" "flux"];
    default = "k3s";
    description = "Permanent migration of the existing release via a verified hold. Never revert to k3s after adoption.";
  };
  config = lib.mkIf (owner != "k3s") {
    assertions = [
      {
        assertion = config.services.flux-git.enable && !(config.services.k3s.autoDeployCharts ? cert-manager);
        message = "Adoption requires the existing pinned Flux Git root and removal of k3s chart inputs.";
      }
    ];
    services.k3s.manifests = {
      cert-manager-hold.source = ./cert-manager-hold.yaml;
      cert-manager-delivery = lib.mkIf (owner == "flux") {
        content =
          [
            {
              apiVersion = "v1";
              kind = "Namespace";
              metadata = {
                name = delivery;
                labels."pod-security.kubernetes.io/enforce" = "restricted";
              };
            }
            (account "flux-system" publisher)
            (account delivery installer)
          ]
          ++ permissions
          ++ [
            {
              apiVersion = "kustomize.toolkit.fluxcd.io/v1";
              kind = "Kustomization";
              metadata = {
                namespace = "flux-system";
                name = "cert-manager";
              };
              spec = {
                sourceRef = {
                  kind = "GitRepository";
                  name = "nixos";
                };
                path = "./kubernetes/clusters/erebonia/cert-manager";
                serviceAccountName = publisher;
                targetNamespace = delivery;
                interval = "5m";
                prune = false;
                wait = true;
                timeout = "10m";
              };
            }
          ];
      };
    };
  };
}
