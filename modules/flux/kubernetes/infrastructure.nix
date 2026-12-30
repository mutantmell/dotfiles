{
  infrastructurePath,
  pruneInfrastructure ? false,
}: {
  apiVersion = "kustomize.toolkit.fluxcd.io/v1";
  kind = "Kustomization";
  metadata = {
    name = "infrastructure";
    namespace = "flux-system";
  };
  spec = {
    sourceRef = {
      kind = "OCIRepository";
      name = "nixos";
    };
    path = infrastructurePath;
    serviceAccountName = "kustomize-controller";
    interval = "5m";
    retryInterval = "30s";
    # Children depend on this apply. Waiting for them here would deadlock.
    wait = false;
    # Retire omitted entries independently of deleting the root itself.
    prune = pruneInfrastructure;
    deletionPolicy = "Orphan";
  };
}
