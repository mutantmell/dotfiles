# Cluster ownership and dependency delivery

Status: current bootstrap and agreed target, reviewed against this checkout. Live reconciliation is not established by configuration alone.

NixOS owns hosts, the k3s runtime, and the minimum Flux bootstrap. Flux is the intended owner of Kubernetes add-ons and workloads. Nix owns dependency selection, pinning, rendering, and validation. Commit generated YAML only for resources Flux reads from Git. CI must reproduce those files from their Nix definitions. The source is this monorepo on `mutantmell-net/dotfiles`, with separate paths for each cluster.

See the [production handoff and recovery procedure](../flux-adoption.md) **before booting or switching** an existing Erebonia installation.

`hosts/erebonia/k3s/flux.nix` imports the shared bootstrap. NixOS supplies the pinned Operator HelmChart and FluxInstance. The Operator reconciles the four selected controllers and Flux CRDs. The bootstrap does not declare a GitRepository, Kustomization, watched path, or source credential. Several platform add-ons are still NixOS-managed. Installing controllers does not mean GitOps delivery is operational.

Migrate add-ons one at a time, with exactly one reconciler owning each resource. Transfer ownership without deleting persistent data. Define CRD ordering, dependency/health checks, Helm remediation, suspension, and pruning policy before migration.

Flux and Comin will consume protected `release`; resource health does not order NixOS host activation. See [fleet delivery](fleet-delivery.md) for exact-commit publication, verification, offline rejoin, and recovery requirements. Runtime dependencies must constrain deployed bytes through digests or verified immutable chart artifacts; CI fetch hashes alone do not pin what a cluster downloads.

Use a Nix dependency registry for charts, raw manifests, bootstrap releases, and selected controller images. Keep update PRs narrow and regeneration deterministic. Preserve an operator bootstrap/recovery path outside k3s.

The existing k3s state is local SQLite on a persisted btrfs subvolume with scheduled snapshots (`hosts/erebonia/k3s/default.nix`). This is not an off-host recovery proof. CA/token adoption is seed-if-absent (`ca-adoption.nix`); editing sops inputs does not rotate running identities. Persistent workstation migration and CSI storage remain proposed work.

## Registry and offline bootstrap comparison

[Cluster dependency pins](../../lib/common/data/cluster.nix) feed the Erebonia k3s modules and the [bootstrap renderer](../../kubernetes/default.nix). The production host, renderer and VM use the same [Flux bootstrap module](../../modules/flux-bootstrap/default.nix). Nix builds the Erebonia Flux Operator manifest in the Nix store. Keep only its Nix definition and pins in Git. It requires the matching Nix-supplied local chart archive and must not be applied alongside the active community release.

The Flux Operator, controllers and CLI use image records with `registry`, `repository` and `digest` fields. Keep the registry hostname out of the repository path and include the `sha256:` prefix in the digest. The [OCI helpers](../../lib/common/oci.nix) format references for Helm and runtime checks. The Operator uses its embedded distribution and the node pulls images from the registry during a normal installation.

When updating the Operator chart, move the outgoing version and hash to `flux.comparisonChart` and update `charts.flux-operator`. This keeps the chart-only upgrade check on the most recent pair.

After changing an image digest, run `nix run .#flux-preload-hashes`. It uses the same Skopeo command as the offline checks and prints a replacement `flux.preloadHashes` block for review. The refresh command respects the configured Skopeo signature policy. To require a specific policy, run `nix run .#flux-preload-hashes -- --policy /path/to/policy.json`. A broken policy symlink stops the refresh. If there is no local policy, the packaged default permits unsigned images. Apply the changed hashes in the registry. These Nix hashes cover the downloaded OCI layouts for testing. The image digests still select the deployed images. A changed reference gives the download a new store path, so the old cache entry cannot mask a stale hash.

Inspect the generated bootstrap and run the checks.

```sh
out=$(nix build .#cluster-manifests --no-link --print-out-paths)
cat "$out/erebonia/flux-bootstrap.yaml"
./scripts/run-checks.sh cluster-dependencies flux-bootstrap woodpecker-preloads woodpecker-admission
```

The first build needs access to the pinned chart and image artifacts or a populated Nix cache. The validation step runs without a cluster or network. It reads the same bootstrap output shown above, renders the actual Helm archives including hooks, validates FluxInstance against the packaged CRD and compares the four controller digests with the selected Operator image's embedded distribution. For an Operator update, record its Linux amd64 manifest digest, the digest of the layer containing `data/flux-images/v<version>/upstream-alpine.yaml` and the selected controller digests. Verify running workloads separately during the lifecycle test. A chart-only comparison holds the Operator image fixed while changing the chart archive. The chart hash and version in Helm values make that change visible despite the stable k3s chart URL.

Cert-manager, Kyverno and Multus use [a separate URL compatibility rule](../../hosts/erebonia/k3s/active-charts.nix). Keep the original fingerprints fixed when updating pins. The original records retain their existing static URLs to avoid an unintended Helm upgrade. A changed record gets a unique local chart URL pointing to the verified archive, so even a same-version repack changes the HelmChart specification. Check that the release reconciles after activation.

### Testing the bootstrap in a VM

Run `./scripts/run-checks.sh flux-bootstrap` on an x86_64 Linux builder with KVM. The [VM test](../../tests/modules/flux-bootstrap.nix) boots an empty k3s node with [Erebonia’s Flux module](../../hosts/erebonia/k3s/flux.nix). Importing `nixosModules.flux-bootstrap` alone leaves it disabled. The [configured module](../../kubernetes/default.nix) enables it with the selected pins. The module declares the chart through `services.k3s.autoDeployCharts` and the FluxInstance through `extraDeploy`. NixOS fetches the pinned Helm chart and supplies the local chart and manifests to k3s. Enabling the bootstrap requires an enabled k3s server. The module rejects agent nodes and configurations that also declare Erebonia's community `flux2` chart.

The VM supplies the selected k3s package’s air-gap bundle and five [test images](../../tests/lib/flux-images.nix). Skopeo copies the pinned Linux amd64 content while preserving upstream digests. The VM fixture adds the containerd import name and archives the layout for k3s. This exercises the native bootstrap offline. It does not test registry connectivity from a production node.

The upstream Flux 2.8.8 CRD controller binding also names the optional image reflector, image automation and source watcher service accounts. The bootstrap uses a [FluxInstance Kustomize patch](https://fluxoperator.dev/docs/crd/fluxinstance/) to replace the subjects of `crd-controller-flux-system` with the configured controllers' service accounts in `flux-system`. This leaves the role's rules and the separate reconciler binding unchanged. Both VM tests check the exact subjects and the reference to the `crd-controller-flux-system` ClusterRole. Keep access to [run workloads in the Flux namespace](https://kubernetes.io/docs/concepts/security/rbac-good-practices/#workload-creation) restricted.

The check compares the running Operator and four controller image IDs with the registry and the Helm installer image ID with the k3s bundle. After restarting k3s, the test deletes the notification controller Deployment and requests reconciliation. It verifies that the Operator recreates the Deployment, the controllers become healthy and the FluxInstance keeps its original UID.

A passing cold boot establishes that the candidate can install on an empty cluster. For Erebonia’s verified empty inventory, follow the [one-time uninstall and reboot procedure](../flux-adoption.md). The retention rehearsal below covers a populated installation separately.

### Rehearsing adoption from the community chart

Run `nix build --no-link -L .#flux-adoption-rehearsal` on an x86_64 Linux KVM builder. Add `--rebuild` to repeat an already cached run. This opt-in exercise uses a disposable VM with no live kubeconfig or production data. It deliberately interrupts Flux reconciliation. The permanent `flux-bootstrap` check covers clean installation separately.

The starting point is Erebonia's community chart 2.18.4 with its historical values. The chart recognizes `imageReflectionController`, so the existing `imageReflectorController` setting leaves the reflector running. Expect five controller Deployments and 13 CRDs. The four-controller Operator configuration omits the reflector. Preserving the image CRDs does not preserve a running controller for image policies or repositories. Inventory consumers before retiring that controller.

The [rehearsal](../../tests/modules/flux-adoption.nix) loads the exact tags requested by the community chart from pinned images. The `flux.rehearsal` records in the registry are specific to this comparison. Before boot, Nix verifies the raw registry manifests for the five controller tags and the CLI tag against their pinned digests. These checks are cached by tagged reference and digest. If the candidate diverges from the community release, supply separate baseline images before repeating the rehearsal. The pre-install Flux CLI hook uses a Docker archive and the reflector uses a Skopeo layout. To refresh either fixture after a pin change, set its fixture hash to `lib.fakeHash`, build the rehearsal, review the reported hash and update the registry. The normal five-image refresh command covers the Operator and its four controllers.

The VM creates suspended GitRepository, ImageRepository and ImagePolicy objects. It compares their UIDs and specifications and all 13 CRD UIDs at each transition. It uses the NixOS-generated chart and manifest files directly to stage the transition inside the VM. This tests k3s and Helm behavior without switching a live NixOS generation.

1. **Preserve the existing installation.** Stop k3s and save the SQLite database before changing ownership. Keep the original chart, manifests and matching server token available. Start k3s and upgrade the same community release with `crds.annotations."helm.sh/resource-policy" = "keep"`. Check that the upgrade has completed before uninstalling. A live-object annotation alone does not demonstrate that the release manifest contains the retention policy.
2. **Transfer ownership.** Withdraw the old auto-deploy manifest, then remove the old HelmChart. [Removing a manifest file](https://docs.k3s.io/installation/packaged-components#auto-deploying-manifests-addons) alone leaves existing resources in place. Wait for uninstall and check retained objects before staging the Operator chart and FluxInstance. Expect a period with no Flux controllers. Verify the new controller image IDs and compare retained object identities with the baseline.
3. **Rehearse fallback.** Stop k3s, withdraw the candidate inputs, restore the original chart inputs and database, then reboot and restart the reflector Deployment. Check that the original release, running image IDs and probe inventory recover. The [k3s SQLite restore procedure](https://docs.k3s.io/datastore/backup-restore#backup-and-restore-with-sqlite) requires the matching server token. Restoring the database rewinds the whole cluster, including unrelated writes since the checkpoint. A NixOS generation rollback alone leaves the changed database in place.

This rehearsal does not authorize deployment. A live transition needs a separate decision, a coordinated maintenance window and a recoverable checkpoint for Erebonia. The VM does not establish off-host recovery, production registry access or safe migration of every workload.

### Recovering a failed Operator chart upgrade

Keep a copy of the working NixOS inputs and arrange access to Helm and an administrative kubeconfig before changing the chart. Use the same cluster context for Helm and kubectl. Stage the pinned chart archive before the corresponding manifest. The local URL stays fixed. A change in the `nixBootstrap` version or hash triggers k3s reconciliation. Verify the Helm revision and the Operator Deployment's `helm.sh/chart` label. A Ready FluxInstance can survive a failed upgrade.

With [`spec.failurePolicy = "abort"`](https://docs.k3s.io/add-ons/helm), a failed Helm release requires intervention. The [offline rehearsal](https://forgejo.internal/mutantmell-net/dotfiles/issues/205) exercised a rejected Deployment update with the Operator image and Flux version held fixed.

1. Keep the HelmChart in place. Restore the known-good archive and manifest. Inspect `kubectl -n kube-system get helmcharts.helm.cattle.io flux-operator -o jsonpath='{.spec.valuesContent}'` and confirm the restored values match the working inputs.
2. Run `helm -n flux-system history flux-operator`. Identify the last successful revision and run `helm -n flux-system rollback flux-operator <revision>`. Use the revision from this cluster. The last working revision can already contain the new chart.
3. Run `kubectl -n kube-system wait --for=condition=Complete job/helm-install-flux-operator --timeout=180s`. k3s can replace this installer job during recovery. If the job disappears, repeat the wait once its replacement appears. Verify the rollback target in Helm history and confirm that the latest revision is deployed. k3s may have created a further revision. Check the Operator, controller image IDs, RBAC, CRD identities and retained resources. Confirm that the Operator can reconcile again.

### Changing Flux versions across a removed API

The [offline pilot](https://forgejo.internal/mutantmell-net/dotfiles/issues/205) seeded a legacy GitRepository in a disposable VM. It verified the serialized object directly in SQLite before and after migration. Both tested releases normally write `v1`.

Before switching distributions, compare each installed CRD's `status.storedVersions` with the versions in the target release. Check manifests and clients for APIs the new release stops serving. An API read can return a converted object while the database still contains the old version. See [Kubernetes CRD versioning](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/#upgrade-existing-objects-to-a-new-stored-version).

1. As a precaution, save a **pre-migration checkpoint** before changing storage. Stay on a release that serves both versions and writes the new one. For GitRepository, Flux 2.7.5 serves `v1beta2` and `v1` and writes `v1`. Flux 2.8.8 drops `v1beta2`.
2. Check that [FluxInstance resource migration](https://fluxoperator.dev/docs/crd/fluxinstance/#resources-migration-configuration) is enabled. Request reconciliation with `kubectl -n flux-system annotate fluxinstance flux reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite`. Wait for reconciliation and verify `kubectl get crd gitrepositories.source.toolkit.fluxcd.io -o jsonpath='{.status.storedVersions}'` reports only `v1`. Repeat the storage check for every affected CRD. If an old version remains, stop and investigate migration errors. Never clear the status field to bypass migration.
3. After verifying the migration and before upgrading Flux, stop k3s and save a separate **post-migration checkpoint** of SQLite with the matching token and working bootstrap inputs. Stage the pinned distribution change and restart k3s. Verify the FluxInstance's applied revision, controller image IDs, retained resource UIDs and specifications, and CRD versions. Confirm reconciliation after restart.
4. If a failed distribution upgrade requires a datastore restore, stop k3s, verify the matching server token and restore the post-migration checkpoint and its bootstrap inputs before restarting k3s. The rehearsal restored Flux 2.7.5 this way and retained the GitRepository in `v1` storage. This rewinds all cluster writes since the checkpoint. Rolling back the Helm chart alone cannot undo a storage migration.

### Current pin coverage

- Erebonia and the Flux and Woodpecker VM tests share `pkgs.mmell.k3s`, currently k3s 1.36 from locked Nixpkgs.
- Nix supplies verified archives for Flux, cert-manager, Kyverno and Multus. The offline Flux baseline pins controller and CLI hook images. Erebonia selects the source, Kustomize, Helm and notification controllers from the Operator’s pinned embedded distribution. Other chart-managed images still need qualification during add-on migration.
- Nix verifies the KubeVirt operator YAML. Operator-selected images and the macvtap DaemonSet tag remain outside bootstrap validation.

### Woodpecker preloads

The registry records three different identities for each external image. The registry digest selects the upstream image, the Nix hash verifies the Docker archive, and `importedDigests` identifies the Docker schema-2 manifest built from the archive’s original uncompressed layers. The archive store name includes a fingerprint of the source digest and import settings, so changing the source cannot silently reuse an archive cached under the old pin. A plain Docker archive import lets containerd reuse compressed layers already on the node, changing the manifest digest. The import service streams an OCI layout with the explicit manifest and checks the imported digest before registering the local digest reference used by the agent and admission policy. The agent uses `imagePullPolicy: Never` because its local manifest may be unavailable upstream.

Woodpecker agent 3.15.0 creates a workspace init container for some non-root steps. In `woodpecker-builds`, Kyverno rewrites its `init-*` container from `busybox:stable-musl` with pull policy `Always` to the digest of `localhost/woodpecker-workspace-init` with `Never` before validating the pod. The helper contains only a static `/bin/mkdir` and defaults to UID/GID 1000. Woodpecker supplies the arguments `mkdir -p <working-directory>`. Its distinct image ID avoids sharing [kubelet pull records](https://kubernetes.io/docs/concepts/containers/images/#ensure-image-pull-credential-verification) with upstream BusyBox. Build steps still require approved digests. Run `woodpecker-admission` after agent or Kyverno updates and keep the test CLI aligned with the chart.

Pause Kubernetes builds while updating the helper and Kyverno policies. Confirm `woodpecker-ci-import-images` succeeded and both `pin-woodpecker-workspace-init` and `restrict-image-registry-in-builds` are Ready. Run a Kubernetes workflow with a non-root checkout and a write under the mounted workspace. Use an approved build image for the step. The helper has no shell. The dotfiles `nixos-kvm` workflow runs on a different backend and cannot verify workspace admission.

When updating an external image, bump the source digest, archive hash and final tag together. Run `woodpecker-preloads` in the disposable VM. Review the reported imported digest against the selected archive before updating `importedDigests`. Rerun the check to verify all six images resolve through CRI after repeated imports. A digest mismatch stops the import service. Inspect `journalctl -u woodpecker-ci-import-images` and roll back the host generation if needed.

For the locally built workspace initializer, CA plugin, CI image and streamed KubeVirt worker disk, Nix derives digest references from the actual archive bytes at build time. The import service verifies the reconstructed manifest before registering each digest alias. Tags (including the worker archive's `latest`) are only import and cleanup handles. The worker VM uses its digest with pull policy `Never`. Saint-Arkh's clone settings and Erebonia's Kyverno policy must use the same CA plugin digest. Roll out both together with CI paused to avoid admission failures during the transition.

The preload VM uses the real workspace initializer and CA plugin. Small layered and streamed images stand in for the CI toolchain and worker disk. A `runsc` pod runs the helper under Woodpecker’s 5 MiB limit, then writes to the resulting directory as UID 1000. It seeds the containerd cache with compressed agent layers and verifies that repeated imports preserve the expected Docker schema-2 digests. Recheck this on k3s or dockerTools upgrades. Inspect generated manifests through `nixosConfigurations.erebonia.config.services.k3s.manifests` using the `source` attributes of `kyverno-builds-policies` and `woodpecker-ci-worker-vm`.
