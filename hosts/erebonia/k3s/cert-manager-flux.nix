# Existing release only. No hook creation or cluster-wide install permissions.
{lib}: grant: let
  rbac = "rbac.authorization.k8s.io";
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
in
  grant "cert-manager" (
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
  ++ grant "kube-system" (
    update rbac ["roles"] leaders ++ update rbac ["rolebindings"] leaders
  )
  ++ grant null (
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
  )
