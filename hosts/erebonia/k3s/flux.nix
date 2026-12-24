{
  config,
  pkgs,
  lib,
  ...
}: {
  # ── Chunk 2c — Flux (GitOps controllers) ────────────────────────────────────
  # Flux owns the cluster's *dynamic* layer: net-new workloads land as
  # Flux-watched manifests (see k3s-cluster-workloads-plan.md), not as NixOS
  # modules. This flake provides the *platform* (runtimes, cert-manager, Kyverno,
  # Flux itself); Flux reconciles everything above it.
  #
  # At bootstrap we install the **controllers only**. The GitRepository +
  # Kustomization that point Flux at the dynamic-manifest path are still NOT
  # created here — but open decision #4 (monorepo path vs. separate repo) is now
  # **resolved to the monorepo**: Flux's source is *this* repo (dotfiles on
  # creil), manifests under a watched path here, hand-written YAML for now and
  # Nix-generated once CI can render-and-commit them. See
  # `docs/design/cluster-ownership.md`. What remains is the concrete wiring
  # (GitRepository + Kustomization + a read-only creil deploy key), tracked in
  # https://forgejo.internal/mutantmell-net/dotfiles/issues/206.
  #
  # Keep the current chart settings pending the #205 retention test. The chart
  # recognizes imageReflectionController, so imageReflectorController below
  # has no effect. The offline comparison uses the corrected four-controller set.
  services.k3s.autoDeployCharts.flux2 = {
    inherit (pkgs.mmell.lib.data.cluster.charts.flux2) repo name version hash;
    targetNamespace = "flux-system";
    createNamespace = true;
    values = {
      imageAutomationController.create = false;
      imageReflectorController.create = false;
    };
  };
}
