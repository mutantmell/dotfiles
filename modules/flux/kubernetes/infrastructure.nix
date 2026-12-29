{
  infrastructurePath,
  sourceKind ? "GitRepository",
}: {
  apiVersion = "kustomize.toolkit.fluxcd.io/v1";
  kind = "Kustomization";
  metadata = {
    name = "infrastructure";
    namespace = "flux-system";
  };
  spec = {
    sourceRef = {
      kind = sourceKind;
      name = "nixos";
    };
    path = infrastructurePath;
    serviceAccountName = "kustomize-controller";
    interval = "5m";
    retryInterval = "30s";
    # Children depend on this apply. Waiting for them here would deadlock.
    wait = false;
    prune = false;
    deletionPolicy = "Orphan";
  };
}
