# Cluster ownership and dependency delivery

Status: current bootstrap and agreed target, reviewed against this checkout. Live reconciliation is not established by configuration alone.

NixOS owns hosts, the k3s runtime, and the minimum Flux bootstrap. Flux is the intended owner of Kubernetes add-ons and workloads. Nix owns dependency selection, pinning, rendering, and validation. Commit generated YAML so the desired resources remain reviewable. The source is this monorepo on `mutantmell-net/dotfiles`, with separate paths for each cluster.

Today `hosts/erebonia/k3s/flux.nix` installs controllers through `autoDeployCharts.flux2`. It does not declare a GitRepository, Kustomization, watched path, or source credential. Several platform add-ons are still NixOS-managed. Installing controllers does not mean GitOps delivery is operational.

The target bootstrap is pinned Nix-generated Flux manifests applied by NixOS/k3s. Migrate add-ons one at a time, with exactly one reconciler owning each resource. Transfer ownership without deleting persistent data. Define CRD ordering, dependency/health checks, Helm remediation, suspension, and pruning policy before migration.

Flux and Comin will consume protected `release`; resource health does not order NixOS host activation. See [fleet delivery](fleet-delivery.md) for exact-commit publication, verification, offline rejoin, and recovery requirements. Runtime dependencies must constrain deployed bytes through digests or verified immutable chart artifacts; CI fetch hashes alone do not pin what a cluster downloads.

Use a Nix dependency registry for charts, raw manifests, bootstrap releases, and selected controller images. Keep update PRs narrow and regeneration deterministic. Preserve an operator bootstrap/recovery path outside k3s.

The existing k3s state is local SQLite on a persisted btrfs subvolume with scheduled snapshots (`hosts/erebonia/k3s/default.nix`). This is not an off-host recovery proof. CA/token adoption is seed-if-absent (`ca-adoption.nix`); editing sops inputs does not rotate running identities. Persistent workstation migration and CSI storage remain proposed work.

## Registry and offline bootstrap comparison

[Cluster dependency pins](../../lib/common/data/cluster.nix) feed the Erebonia k3s modules and the [bootstrap renderer](../../kubernetes/default.nix). The committed [Erebonia bootstrap](../../bootstrap/erebonia/flux-bootstrap.yaml) is an offline Flux Operator candidate. Keep it outside the future Flux watched tree. It requires the matching Nix-supplied local chart archive and must not be applied alongside the active community release.

To update a dependency, change its pin, regenerate, inspect the diff and run the check.

```sh
out=$(nix build .#cluster-manifests --no-link --print-out-paths)
cp -R "$out"/. bootstrap/
git diff -- bootstrap
./scripts/run-checks.sh cluster-dependencies
```

The first build needs access to the pinned chart and image artifacts or a populated Nix cache. The validation step runs without a cluster or network. It checks the committed output byte-for-byte, renders the actual Helm archives including hooks, validates FluxInstance against the packaged CRD and compares the four controller digests with the selected Operator image's embedded distribution. For an Operator update, record its Linux amd64 manifest digest, the digest of the layer containing `data/flux-images/v<version>/upstream-alpine.yaml` and the selected controller digests. Verify running workloads separately during the lifecycle test. A chart-only comparison holds the Operator image fixed while changing the chart archive. The chart hash and version in Helm values make that change visible despite the stable k3s chart URL.

| Existing dependency                 | Ownership and pin boundary                                                                                                                                                                                                                                                                                                                                                                                                          |
| ----------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| k3s and host runtimes               | Erebonia selects k3s 1.36 from locked Nixpkgs.                                                                                                                                                                                                                                                                                                                                                                                      |
| Flux, cert-manager, Kyverno, Multus | Nix supplies verified chart archives. The offline Flux baseline pins controller and CLI hook images. The existing host retains its controller selection pending adoption checks. Other chart-managed images still need qualification during add-on migration.                                                                                                                                                                       |
| KubeVirt and macvtap                | Nix verifies the operator YAML. Operator-selected images and the macvtap DaemonSet tag remain outside the bootstrap validation.                                                                                                                                                                                                                                                                                                     |
| Woodpecker                          | Nix pins agent, Git plugin and BusyBox source digests and archive hashes. Preload names, admission references, agent and clone settings share registry data. Imported Docker archives use local tags because containerd may lose the source repo digest on import. The CA plugin and CI image are local builds. Keep their tag changes coordinated with preload and pruning. The worker VM still uses the local ci-worker-base tag. |
