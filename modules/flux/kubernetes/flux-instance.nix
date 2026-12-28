{
  distribution,
  components,
}: {
  apiVersion = "fluxcd.controlplane.io/v1";
  kind = "FluxInstance";
  metadata = {
    name = "flux";
    namespace = "flux-system";
  };
  spec = {
    inherit distribution components;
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
              components;
          }
        ];
      }
    ];
  };
}
