# Cluster ownership and dependency delivery

Erebonia runs Flux Operator. [Live acceptance and historical tests](https://forgejo.internal/mutantmell-net/dotfiles/issues/205) cover the 2026-12-25 deployment of Operator 0.65.0 and Flux 2.8.8.

## Ownership rule

NixOS owns the minimum bootstrap needed to recover independently. Keep k3s, host storage and networking, core PKI, Forgejo and everything required to bring it back available when Git reconciliation and CI are down. Include the Flux Operator bootstrap, its pinned local inputs, the digest-pinned source, and reconciliation trust boundaries in that foundation. Prove the recovery path before moving any dependency across it.

Flux owns the complete declared lifecycle of everything that can safely wait for reconciliation. This includes platform software, its configuration and custom resources, workloads and their policies. Put reviewed artifact pins, Helm values, installation, upgrades, dependencies and health checks together in Git. Use the same declarations for fresh installation and adoption. Plan retirement explicitly, with safeguards for persistent resources. Keep migration procedures out of steady-state permissions and manifests.

For single-host Kubernetes clusters the operator selects both sets of inputs by activating a NixOS generation. The pin selects an artifact digest. Verify its review, publication and artifact provenance separately. Keep each cluster independent.

## Dependencies between NixOS and Kubernetes

**Build the complete generation.** Erebonia deliberately includes the CI
worker image and the Flux source in its NixOS closure. A broken image build
blocks the generation before activation. If a workload breaks on an input
upgrade, pin that input to a working revision while updating the host.
Verify reconciliation and workload health separately after activation.

**Keep recovery independent.** The host must be able to build from its
declared inputs and bring up k3s without reading live workload state,
retrieving a cluster-generated Secret or running a CI job on that cluster.
After the API starts, bootstrap services can publish and verify the trust
material Flux needs. Keep application readiness checks in the rollout
procedure so a failed workload cannot block recovery of the foundation.

**Hand off immutable artifacts.** Produce self-contained store outputs and
give consumers standard references such as OCI digests. Workloads should
never need to follow the host's current generation, mount its Nix store or
read activation scripts' output to locate an image. A digest identifies
bytes independently of how long the registry serves them. For Erebonia CI,
follow the [cache and retry policy](../operations/erebonia-oci.md#ci-availability-during-generation-switches)
when switching generations.

**Separate bootstrap trust from application credentials.** Keep private
keys outside the Nix store. NixOS supplies the Flux registry identity and
[SOPS decryption identity](../../modules/flux/sops.nix). Flux decrypts
declared workload Secrets inside the cluster. For example, the NixOS CI
guest receives a read-only credential disk from KubeVirt at runtime.
Neither its image build nor the host needs the contents of that disk.
Coordinate rotations with Saint-Arkh, which manages its own server
credentials independently.

**Define host interfaces explicitly.** NixOS supplies devices, network
interfaces, storage and runtime handlers. Ordinary workloads use Kubernetes
interfaces for these capabilities. For node plugins such as
[macvtap](../../hosts/erebonia/kubernetes/workloads/macvtap/macvtap.yaml),
document each writable host path, who installs files there and how to
remove them. Pruning the DaemonSet can leave a copied CNI binary behind.

## Three-layer repository layout

Use this convention for every Flux cluster. The layers describe where declarations
live. The [ownership tiers](#three-tiers-of-ownership) describe who reconciles them.

1. **Generic bootstrap** lives in [modules/flux](../../modules/flux). The NixOS
   module registers the Operator chart and renders its [bootstrap objects](../../modules/flux/kubernetes/) from explicit Nix inputs. It owns the FluxInstance, authenticated server
   trust for the pinned source and the single trusted infrastructure root.
   Erebonia selects the root with `services.flux.oci.infrastructurePath`.
   Keep host names, project URLs, workload names and fleet policy out of this module.
2. **Cluster composition** lives under `hosts/<host>/`. Select the bootstrap inputs
   in `k3s/`. Use [kubernetes/infrastructure](../../hosts/erebonia/kubernetes/infrastructure)
   for administrative declarations, including child roots, dependencies, grants,
   admission controls and the CI parent. Point each ordinary
   child at its own [kubernetes/workloads](../../hosts/erebonia/kubernetes/workloads)
   package. Keep publisher and installer privileges separate. Never reconcile the
   whole host tree or let an ordinary publisher edit its own permissions.
3. **Reusable Kubernetes packages** live in [kubernetes/](../../kubernetes).
   Share native Kustomize bases and vendored resources here. Host packages may
   reference them by relative path. Keep references one-way and review all
   consuming hosts when changing a shared base. Render both native trees with
   Kustomize alone, from a checkout that preserves their relative positions.

Keep Kubernetes trees native. A host that publishes images should supply
the OCI layout and its immutable pull reference together. Each consumer
decides which references to deploy or trust. See [Woodpecker images](#woodpecker-images).

Project Nix policy and tools stay in [lib/common/cluster](../../lib/common/cluster)
and the [dependency registry](../../lib/common/data/cluster.nix). They connect
host selections to the renderer, local images and offline archives. A change to
source selection or bootstrap mechanics can be reviewed independently of the
workload graph. Keep offline recovery inputs independently available.

Classify privileges separately from recovery needs. Use scoped reconciliation identities for workloads and explicitly authorize administrative platform delivery. Deliver roots and their baseline permissions outside the inventories they control. Creating child Flux reconciliations delegates authority over source and identity selection and requires separate review and authorization tests.

### Checking ownership

Run `./scripts/run-checks.sh kubernetes-ownership flux-bootstrap-guards`.
The first check renders [shared bases](../../kubernetes/) in isolation and
discovers hosts with a `kubernetes/` directory. Each host supplies
`k3s/flux.nix` and [its own composition](../../hosts/erebonia/kubernetes/).
The check follows rendered roots from the module through administrative
packages to every workload. Use local Kustomize inputs without symlinks.
Review new input mechanisms and resource scopes in
[the checker](../../tests/lib/kubernetes_ownership.py) before using them.

Within a host, the Operator HelmChart, FluxInstance, source, trusted root
and directly rendered Git inventories must each have unique resource identities.
Compare API group, kind, effective namespace and name across API versions.
The checker applies Flux `targetNamespace` to namespaced resources. Put
components, patches, name prefixes and suffixes, image overrides and common
metadata in the native package. The checker rejects those fields on Flux
Kustomizations because a local build cannot see their effects. It compares
objects before build-time image substitutions and rejects placeholders in
resource identities. Review substituted values such as CI image pins separately.
Also review Helm-generated objects, runtime children, host services and live residue.
The bootstrap guard evaluates the module in isolation and exercises
[Erebonia's acceptance tests](../../hosts/erebonia/tests/) and handoff bundles.

### Current deployment

`hosts/erebonia/k3s/flux.nix` imports the shared bootstrap. NixOS supplies the pinned Operator HelmChart and FluxInstance. The Operator reconciles the four selected controllers and Flux CRDs. The [trusted infrastructure root](../../modules/flux/kubernetes/infrastructure.nix) publishes child roots, namespaces, grants and admission boundaries from [Git](../../hosts/erebonia/kubernetes/infrastructure/). Follow the [existing-cluster transfer](fleet-delivery.md#transfer-the-existing-erebonia-cluster) before switching from direct AddOns.

NixOS retains direct delivery of the Operator, FluxInstance, trusted source,
client identity and infrastructure root. The four custom k3s AddOns are
`flux-operator`, `flux-root`, `flux-infrastructure` and `oidc-admin-rbac`.
Keep OIDC administration available during Flux recovery. NixOS installs the
containerd handlers and bootstrap images. The scoped `runtimeclasses` child
publishes `runsc` and `runc-kvm` before build policies and CI agents.
Follow the [handoff and pruning procedure](fleet-delivery.md#enabling-pruning-on-an-existing-cluster)
when upgrading from the k3s RuntimeClass writer. Flux reconciles
the native packages from [the local OCI artifact](fleet-delivery.md) and
decrypts workload credentials. Adding a workload to the inventory requires
no new k3s AddOn.

Migrate add-ons one at a time, with exactly one reconciler owning each resource. Transfer ownership without deleting persistent data. Define CRD ordering, dependency/health checks, Helm remediation, suspension, and pruning policy before migration.

## Three tiers of ownership

For cluster workloads, classify each resource by who maintains it. A single service can span several tiers. Git describes the rules for running a build or replacing a game server. Starting a build or replacing a crashed pod requires no Git change.

| Tier                               | Lifecycle owner                                  | What changes here                                                                                           |
| ---------------------------------- | ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------- |
| 1. Foundations                     | NixOS and host services                          | Independent recovery, core PKI, k3s, Forgejo dependencies, Flux bootstrap, source and trust boundaries      |
| 2. Declared platform and workloads | Flux after adoption                              | Add-ons, configuration, custom resources, workload definitions, capacity, access rules and network policies |
| 3. Runtime resources               | An agent, operator tool or Kubernetes controller | Generated credentials, job processes, build pods, VM instances and other controller or on-demand resources  |

The tiers describe responsibility. Review trust boundaries and deployment order separately. A controller can create durable resources, and an always-running service can replace its pods frequently. Keep controller-generated children and one-off operator requests, including recovery jobs, out of the Flux inventory.

### Workload review

For each new workload or [ownership transfer](https://forgejo.internal/mutantmell-net/dotfiles/issues/207), record answers to four questions.

1. **Desired state.** Which reconciler owns each declaration? Identify the handoff from the current owner and the prerequisites for switching.
2. **Runtime lifecycle.** Who creates each child, and who cleans it up after completion, cancellation or a controller failure?
3. **Persistence.** What survives a job, replacement or pruning? Specify retention, backup and restore expectations for each durable resource.
4. **Independent recovery.** If Git, Flux or CI is down, how can an operator suspend reconciliation, recover the service and safely resume? Test that path without relying on the failed component.

For a departure from the model, record the constraint, its consequences and what would justify changing the arrangement.

### KubeVirt as a shared platform

KubeVirt runs VM instances for both cluster workloads and operator workstations. A service or an authorized operator tool can request a VM on demand. In either case, Flux can reconcile the shared platform and its policies while the requester creates and retires the individual VM definition. KubeVirt manages the running instance.

For a persistent workstation such as [Edith](workstation-lifecycle.md#ownership), Flux would also maintain the VM definition and volume references. The operator fences the VM for offline identity seeding and recovery. Comin inside the guest would update its OS. Keep private decryption identities outside cluster desired state.

### Woodpecker on Erebonia

| Decision                                          | Owner                                                                                                                                                                                                                                                             |
| ------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Which runners exist and what they can run         | Flux reconciles the [agent](../../hosts/erebonia/kubernetes/workloads/woodpecker-agent/), [worker VM](../../hosts/erebonia/kubernetes/workloads/woodpecker-worker/) and [build policies](../../hosts/erebonia/kubernetes/infrastructure/ci/build-admission.yaml). |
| Which runner gets a job                           | The workflow requests labels. The [server on Saint-Arkh](../../hosts/erebonia/microvm/guests/saint-arkh/modules/woodpecker.nix) queues work for matching registered agents.                                                                                       |
| Which Git plugin can receive checkout credentials | Saint-Arkh sets the [server clone policy](#woodpecker-images). The agent executes the clone step.                                                                                                                                                                 |
| Which image references are available              | [Erebonia’s OCI publications](../../hosts/erebonia/k3s/registry-images.nix) pair each image with its pull reference. Nginx serves the OCI layouts and k3s containerd pulls the selected images on Erebonia.                                                       |

Flux decrypts the [agent and worker Secrets](../secrets.md#transfer-woodpecker-credentials-to-flux).
Rotate both agents during a drain. KubeVirt presents the worker credential
as a read-only ISO disk. The guest pins the disk by virtio serial and systemd
reads its root-only environment file. Replace the VMI to pick up changes.

- **Kubernetes builds.** Flux declares the [agent Deployment, service accounts, RBAC and network policies](../../hosts/erebonia/kubernetes/workloads/woodpecker-agent/). The agent creates temporary build pods and manages their cleanup. Admission policies constrain the pods even though they never appear in Git.
- **Nested virtualization.** The [full checks](../../.woodpecker/full-checks.yml) need KVM inside the worker for NixOS VM tests. Today KubeVirt keeps a [worker VM](../../hosts/erebonia/kubernetes/workloads/woodpecker-worker/worker.yaml) running with `runStrategy: Always`. Its local agent starts job processes inside the guest. Those processes end, but worker state can cross job boundaries. Moving the VM definition to Flux leaves that risk unchanged. Test both backends separately.

The always-on worker is a compromise. In the proposed design, Flux would declare the worker coordinator. For each workflow requiring nested virtualization, the coordinator would provision a disposable VM, collect results and remove the VM even on cancellation. Keep the current VM until a replacement demonstrates [nested KVM and UID-range systemd-nspawn tests in the Nix sandbox](https://forgejo.internal/mutantmell-net/dotfiles/issues/308#issuecomment-1309), scoped registration, reliable cleanup and acceptable startup cost.

### Woodpecker build limits

The Kubernetes agent runs one workflow at a time. The [build namespace](../../hosts/erebonia/kubernetes/workloads/woodpecker-agent/) has room for two active step pods and one 10G workspace claim. Its LimitRange fills missing container requests and limits. The same maximum applies to the whole pod.

| Resource          | Default request | Container and pod maximum | Namespace total limits |
| ----------------- | --------------: | ------------------------: | ---------------------: |
| CPU               |             50m |                      250m |                   500m |
| Memory            |            64Mi |                     256Mi |                  512Mi |
| Ephemeral storage |            16Mi |                     256Mi |                  512Mi |

This budget targets the [tested lightweight checkout and workspace probe](https://forgejo.internal/mutantmell-net/dotfiles/pulls/351/files). Keep larger scratch files under the mounted workspace. The ephemeral storage allowance covers writable layers, logs and disk-backed emptyDir. The PVC quota bounds requested capacity. Verify actual filesystem usage and eviction behavior separately before relying on disk isolation.

Use the `woodpecker-build-step` service account with `runsc` for every step including clone. Leave token automount disabled and omit service account token projections. Restricted Pod Security and the approved image policy still apply.

Drain the Kubernetes lane before rolling out the scheduler, policies, images or limits. The Deployment uses `Recreate` to wait for the old agent to terminate during upgrades. This does not wait for active workflows to finish.

Keep normal scheduling paused through these checks on Erebonia.

1. Verify Nginx is active and the CI roots have applied the selected OCI digest. From the deployed checkout as root with `jq` installed, run [`./scripts/check-woodpecker-admission.sh`](../../scripts/check-woodpecker-admission.sh). Stop on any failure.
2. Require both native policies and their bindings. Check the validating policy has observed its current generation without type warnings. Verify server dry runs as the scheduler rewrite the expected init image and deny wrong identities, runtimes, projected tokens and unapproved digests. Check token automount is disabled on the build account, defaults and quotas match the table, usage is zero and the scheduler has rolled out with the expected account, backend options and workflow limit.
3. Admit only a controlled Kubernetes checkout and workspace write using the [OCI images](#woodpecker-images). During execution inspect the actual build pod, including the init image, runtime class, service account, requests and limits. Verify the helper ran with `IfNotPresent`, the step used `runsc` and `woodpecker-build-step`, and UID 1000 could write the workspace. Verify pod and claim cleanup and rerun the script before resuming normal scheduling. An abandoned claim can block the next workflow. Check its owner and active mounts before cleanup.

```bash
k3s kubectl -n woodpecker-builds describe limitrange/build-step resourcequota/builds
k3s kubectl -n woodpecker-builds get pods,pvc
k3s kubectl -n woodpecker-builds get pods -o json | jq '.items[].spec |
  {runtimeClassName,serviceAccountName,init:[.initContainers[]? | {image,imagePullPolicy,resources}],steps:[.containers[].resources]}'
k3s kubectl -n woodpecker-builds top pods --containers
k3s kubectl -n woodpecker-ci-workers top pods --containers
```

Sample both lanes while busy. Short steps may finish between metrics scrapes. Compare worker scratch usage inside the guest before and after full checks, including the Nix store and builds. The local worker's single workflow can run four checks concurrently on eight virtual cores with a 16Gi memory request and a 100Gi scratch disk. The Kubernetes build namespace quota does not cover that VM or its Nix daemon.

### Game worlds and other durable state

In the [proposed game service](https://forgejo.internal/mutantmell-net/dotfiles/issues/273), host infrastructure supplies storage and networking. Flux would declare the server workload, resource limits, Service, NetworkPolicy and persistent volume claim. [Friend access](deferred-decisions.md) also requires independent firewall rules on the NixOS subnet router. A standard Kubernetes workload controller can replace a failed server pod without a dedicated game coordinator. The world stays on durable storage. Quiesce writes before a CSI snapshot, resume play and verify the world by restoring into an isolated instance. Define snapshot retention separately from backups.

### cert-manager and workload TLS

For workload TLS, Basel retains step-ca and its private signing keys under NixOS. k3s keeps its independent control-plane CA. Legacy Erebonia generations supply both cert-manager and its step-ca ClusterIssuer through k3s. The [one-way handoff](../cert-manager-handoff.md) transfers both to Flux. The platform HelmRelease installs the CRDs and waits for the webhook and startup API check. A dependent Kustomization applies the issuer with public CA trust. cert-manager registers the account, issues and renews certificates and maintains account and serving Secrets. Back up that runtime state privately.

Give each independently recoverable component its own native Kustomization
and path under the pinned OCIRepository. Keep an OCI source and its release
together. Use `dependsOn` only where actual readiness constrains the next
component. For example, [the issuer](../../hosts/erebonia/kubernetes/infrastructure/roots.yaml)
waits on cert-manager. An unrelated chart failure must leave the issuer
free to reconcile the selected commit. These boundaries isolate health and
recovery operations. They do not isolate components from a malicious shared
installer, a failed source or an unavailable cluster.

Before adding a path on any cluster, including a new installation:

1. Record the four ownership decisions in the workload review and identify any independent
   recovery requirement. Keep host prerequisites and backups accessible
   without Git, CI or cluster storage. Use a distinct cluster path and
   review the target cluster's grants and pins.
2. Render the new and previous inventories. Check immutable source and image
   identities, release history, CRD ordering, webhook availability, bounded
   remediation, and exact privileged targets. Review all removals. Never
   include generated Secrets, runtime guests, or persistent data in a
   disposable pruning inventory.
3. Deliver roots and baseline permissions outside their own inventories.
   Check authorizations and admission before publication, including denials
   for unauthorized publishers, token requests and impersonation. Review
   delegation separately. Verify both an unavailable dependency and an
   unrelated failure.
4. For adoption, prove that old writers stay retired through reboot and
   compatible rollback. Test recovery and a real consumer. With pruning
   disabled, record every surviving object and retire it explicitly under
   separate approval. HelmRelease deletion can uninstall a release. Verify
   the approved disposition before removing the remaining grants.

Treat the entire platform publisher as cluster administration. It can select arbitrary charts for a shared privileged installer. Admission constrains release shape and prevents retargeting. Only `publish-platform` may delete an installer release bearing its matching Flux inventory labels. New names and initial targets are reviewed in Git. No per-release enrollment happens on the host. The dedicated issuer publisher retains its named grant. Neither publisher gets direct write access to Flux roots or RBAC. A malicious chart can still take over the cluster. Restrict writers, credentials and artifact access accordingly. Keep ordinary workloads and their publishers outside that boundary.

### Bootstrap and recovery

NixOS owns the Operator bootstrap, root OCIRepository and infrastructure
Kustomization outside their pruning inventory. Keep FluxInstance sync unset.
Flux selects the configuration by its OCI manifest digest. Keep the host, Forgejo and the Flux control plane independently
recoverable. Verify cold reconciliation without Forgejo on Erebonia.

The [generation delivery contract](fleet-delivery.md) pairs an immutable workload source with verified runtime artifacts. Test the transition and recovery as a unit. Flux health checks do not order host activation. Edith’s in-guest Comin will independently follow reviewed `main`. Reassess Git and CI promotion before expanding a cluster to multiple hosts.

Use the Nix dependency registry for bootstrap artifacts and add-ons still delivered by NixOS. After handoff, keep active chart and image pins with the Flux declarations in the host package or its shared base. Keep update PRs narrow and regeneration deterministic. Preserve an operator bootstrap/recovery path outside k3s.

Erebonia keeps live k3s SQLite state on a persistent Btrfs subvolume across boots. There is no scheduled datastore snapshot. [Rebuild the platform and restore durable data per service](../operations/erebonia-oci.md#recovery-without-scheduled-datastore-snapshots). CA/token adoption is seed-if-absent (`ca-adoption.nix`); editing sops inputs does not rotate running identities. Persistent workstation migration and CSI storage remain proposed work.

## Registry and offline bootstrap comparison

[Flux release pins](../../lib/common/data/flux-releases.json) and [host bootstrap settings](../../hosts/erebonia/k3s/flux-bootstrap.nix) feed the Erebonia k3s modules and the [bootstrap renderer](../../lib/common/cluster/flux-bootstrap.nix). The production host, renderer and VM use the same [Flux bootstrap module](../../modules/flux/operator.nix). Nix builds the Erebonia Flux Operator manifest in the Nix store. Keep only its Nix definition and pins in Git. It requires the matching Nix-supplied local chart archive.

The Flux Operator and controllers use image records with `registry`, `repository` and `digest` fields. Keep the registry hostname out of the repository path and include the `sha256:` prefix in the digest. The [OCI helpers](../../lib/common/oci.nix) format references for Helm and runtime checks. The Operator uses its embedded distribution. Erebonia’s configuration retains the k3s air-gap archive and five pinned Flux images with the host generation for local import. Verify cold recovery before restricting registry access. Other workloads may still pull images from external registries.

### Updating Flux on Erebonia

Run from the repository root. Set `operator` and `distribution` to the desired
numeric releases without a leading `v`. Omit either flag to retain that version.
With no flags the helper checks whether the upstream artifacts still match.

```sh
nix run .#update-flux -- --operator "$operator" --distribution "$distribution"
nix run .#update-flux -- --operator "$operator" --distribution "$distribution" --write
git diff -- lib/common/data/flux-releases.json
./scripts/run-checks.sh update-flux cluster-dependencies flux-bootstrap-guards flux-bootstrap flux-upgrade
```

The first command previews a diff. The second resolves the releases again,
moves the outgoing `current` record to `previous` and writes the replacement
atomically after all downloads succeed. Matching pins leave both records intact.
Review the final diff against upstream release evidence, especially if an
existing tag changed. Keep the last deployed release as `previous` when
iterating on an undeployed proposal.

The helper pulls the Helm archive, selects the Linux amd64 Operator manifest,
finds the embedded distribution and refreshes only the selected controllers.
It hashes each Skopeo layout for offline import. Pass `--policy PATH` to
enforce a specific Skopeo image signature policy. The default lookup uses
the user and system policies, then the packaged fallback permitting unsigned
images. This policy does not authenticate the Helm archive.

The [upgrade VM](../../tests/modules/flux-upgrade.nix) starts with the previous
release and switches directly to the full new release in one activation.
It repeats activation and restores the prior generation. When the chart
changes, it then tests a separate chart-only switch at the stable URL.
It checks Helm revisions, the applied Flux version, running image
IDs and retained object UIDs. It exercises the standalone bootstrap without
production workloads. Review API changes and checkpoint requirements before
any live switch.

### Monitoring Flux bootstrap and generation convergence

The shared [Flux module](../../modules/flux/README.md#bootstrap-health)
enables `flux-health.timer` automatically. Include `flux-health.service` in
normal failed-unit monitoring. A generation switch can finish while Flux
is still converging. The timer keeps checking independently of activation.

```sh
systemctl --failed
systemctl status flux-health.timer flux-health.service
journalctl -b -u flux-health.service
```

A successful check leaves the oneshot service inactive. The journal
distinguishes convergence during the grace period from a healthy result.
A persistent problem leaves the service failed until a later successful
check. Use the reported resource kind to investigate with `k3s kubectl`.
The monitor performs no repairs. Follow the recovery steps below for a
failed Helm installation and retain workload-specific acceptance tests.

A healthy result covers the Operator, selected Flux distribution and trusted
source and infrastructure revision. There is an accepted monitoring gap for
controller health, child Kustomizations, HelmReleases and workloads until
[native Kubernetes metrics](https://forgejo.internal/mutantmell-net/dotfiles/issues/252)
and [reconciliation alerts](https://forgejo.internal/mutantmell-net/dotfiles/issues/452)
are operational.

### Adding a Flux controller on Erebonia

For an optional controller supported by the pinned distribution, edit only
the current record in [flux-releases.json](../../lib/common/data/flux-releases.json) and the
[independent approval list](../../hosts/erebonia/tests/flux-inventory.yaml).
Add the component name and its embedded distribution digest to
`controllerDigests`, the matching OCI layout hash to `preloadHashes` and the
name to the approved controllers. Review the additional controller's permissions.
The selection drives FluxInstance components, the exact controller binding
subjects, offline archives, hash refresh and the VM's expected image IDs.
Run `cluster-dependencies`, `flux-bootstrap-guards` and `flux-bootstrap`.
For an ordinary application or Helm release, follow
[Adding a workload](fleet-delivery.md#adding-a-workload) instead.

After changing an image digest, run `nix run .#flux-preload-hashes`. It uses the same Skopeo command as the offline checks and prints a replacement `preloadHashes` block for review. The refresh command respects the configured Skopeo signature policy. To require a specific policy, run `nix run .#flux-preload-hashes -- --policy /path/to/policy.json`. A broken policy symlink stops the refresh. If there is no local policy, the packaged default permits unsigned images. Copy the hashes into `current.preloadHashes` in `lib/common/data/flux-releases.json` using JSON syntax. These Nix hashes cover the downloaded OCI layouts for bootstrap. The image digests still select the deployed images. A changed reference gives the download a new store path, so the old cache entry cannot mask a stale hash.

Inspect the generated bootstrap and run the checks.

```sh
out=$(nix build .#cluster-manifests --no-link --print-out-paths)
cat "$out/erebonia/flux-bootstrap.yaml"
./scripts/run-checks.sh cluster-dependencies flux-bootstrap woodpecker-preloads woodpecker-admission
```

The first build needs access to the pinned chart and image artifacts or a populated Nix cache. The validation step runs without a cluster or network. It reads the same bootstrap output shown above, renders the actual Helm archives including hooks, validates FluxInstance against the packaged CRD and compares the four controller digests with the selected Operator image's embedded distribution. It renders each chart against its matching release. A separate comparison holds the Operator image fixed while changing only the chart identity in the generated k3s inputs. The chart hash and version in Helm values make that change visible despite the stable k3s chart URL.

On an existing cluster, follow the [staged migration](../operations/native-build-admission.md) to retire Kyverno. The final configuration requires the stable admissionregistration.k8s.io/v1 validating and mutating policy APIs, including bindings. Check discovery before changing the k3s pin.

### Testing the bootstrap in a VM

Run `./scripts/run-checks.sh flux-bootstrap` on an x86_64 Linux builder with KVM. The [VM test](../../tests/modules/flux-bootstrap.nix) boots an empty k3s node with [Erebonia’s bootstrap pins](../../hosts/erebonia/k3s/flux-bootstrap.nix). Importing `nixosModules.flux` leaves both `services.flux.operator` and `services.flux.oci` disabled. The Operator can run without registering an OCI source. The [configured module](../../lib/common/cluster/flux-bootstrap.nix) enables it with the selected pins. The module declares the chart through `services.k3s.autoDeployCharts` and the FluxInstance through `extraDeploy`. NixOS fetches the pinned Helm chart and supplies the local chart and manifests to k3s. Enabling the bootstrap requires an enabled k3s server. The module rejects agent nodes and configurations that also declare the community `flux2` chart.

[Erebonia’s k3s configuration](../../hosts/erebonia/k3s/default.nix) and the VM each load the upstream air-gap bundle from the selected k3s package. The Flux module adds only the [Operator and four controller images](../../lib/common/cluster/flux-images.nix). Skopeo copies the pinned Linux amd64 content while preserving upstream digests. The archive builder adds the containerd import name and archives the layout for k3s. This exercises the native bootstrap offline. It does not test registry connectivity from a production node.

The upstream Flux 2.10.2 CRD controller binding also names the optional image reflector, image automation and source watcher service accounts. The bootstrap uses a [FluxInstance Kustomize patch](https://fluxoperator.dev/docs/crd/fluxinstance/) to replace the subjects of `crd-controller-flux-system` with the configured controllers' service accounts in `flux-system`. This leaves the role's rules and the separate reconciler binding unchanged. The VM test checks the exact subjects and the reference to the `crd-controller-flux-system` ClusterRole. Keep access to [run workloads in the Flux namespace](https://kubernetes.io/docs/concepts/security/rbac-good-practices/#workload-creation) restricted.

The check compares the running Operator and four controller image IDs with the registry and the Helm installer image ID with the k3s bundle. After restarting k3s, the test deletes the notification controller Deployment and requests reconciliation. It verifies that the Operator recreates the Deployment, the controllers become healthy and the FluxInstance keeps its original UID.

### Checking the deployed bootstrap

On Erebonia, inspect the k3s installer, reconciliation status and running images after boot or recovery.

```sh
k3s kubectl -n kube-system get helmchart.helm.cattle.io/flux-operator
k3s kubectl -n kube-system wait --for=condition=Complete job/helm-install-flux-operator --timeout=5m
k3s kubectl -n flux-system wait --for=condition=Ready fluxinstance/flux --timeout=5m
k3s kubectl -n flux-system rollout status deployment --timeout=5m
k3s kubectl -n flux-system get pods -o json |
  jq -r '.items[].status.containerStatuses[]? | select(.name=="manager") | .imageID' | sort
k3s kubectl get clusterrolebinding crd-controller-flux-system -o yaml
```

Compare the five running image IDs with the Operator and controller pins. Verify the binding references the matching ClusterRole and contains exactly the four configured controller service accounts. For cached images, use `skopeo inspect --raw docker://<repository>@<digest>` on the node to check remote manifest access.

Keep a known-good NixOS generation accessible from the console, along with its matching flake inputs. The generation supplies the chart and manifest independently of Flux or Git synchronization. Booting an earlier generation leaves the persisted k3s database in place. Before a storage migration, follow the checkpoint procedure below.

### Recovering a failed Operator chart upgrade

Keep a copy of the working NixOS inputs and arrange access to Helm and an administrative kubeconfig before changing the chart. Use the same cluster context for Helm and kubectl. Stage the pinned chart archive before the corresponding manifest. The local URL stays fixed. A change in the `nixBootstrap` version or hash triggers k3s reconciliation. Verify the Helm revision and the Operator Deployment's `helm.sh/chart` label. A Ready FluxInstance can survive a failed upgrade.

With [`spec.failurePolicy = "abort"`](https://docs.k3s.io/add-ons/helm), a failed Helm release requires intervention. The [offline rehearsal](https://forgejo.internal/mutantmell-net/dotfiles/issues/205) exercised a rejected Deployment update with the Operator image and Flux version held fixed.

1. Keep the HelmChart in place. Restore the known-good archive and manifest. Inspect `kubectl -n kube-system get helmcharts.helm.cattle.io flux-operator -o jsonpath='{.spec.valuesContent}'` and confirm the restored values match the working inputs.
2. Run `helm -n flux-system history flux-operator`. Identify the last successful revision and run `helm -n flux-system rollback flux-operator <revision>`. Use the revision from this cluster. The last working revision can already contain the new chart.
3. Run `kubectl -n kube-system wait --for=condition=Complete job/helm-install-flux-operator --timeout=180s`. k3s can replace this installer job during recovery. If the job disappears, repeat the wait once its replacement appears. Verify the rollback target in Helm history and confirm that the latest revision is deployed. k3s may have created a further revision. Check the Operator, controller image IDs, RBAC, CRD identities and retained resources. Confirm that the Operator can reconcile again.

### Changing Flux versions across a removed API

For the move from 2.8.8 to 2.10.2, check the [2.9 API removals](https://github.com/fluxcd/flux2/releases/tag/v2.9.0) and [2.10 RBAC changes](https://github.com/fluxcd/flux2/releases/tag/v2.10.0). Check for integrations that request service account tokens for workload identity. Flux 2.10 drops the default token creation grant. Verify the trusted root and scoped publishers reconcile after the switch.

The [offline pilot](https://forgejo.internal/mutantmell-net/dotfiles/issues/205) seeded a legacy GitRepository in a disposable VM. It verified the serialized object directly in SQLite before and after migration. Both tested releases normally write `v1`.

Before switching distributions, compare each installed CRD's `status.storedVersions` with the versions in the target release. Check manifests and clients for APIs the new release stops serving. An API read can return a converted object while the database still contains the old version. See [Kubernetes CRD versioning](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/#upgrade-existing-objects-to-a-new-stored-version).

1. As a precaution, save a **pre-migration checkpoint** before changing storage. Stay on a release that serves both versions and writes the new one. For GitRepository, Flux 2.7.5 serves `v1beta2` and `v1` and writes `v1`. Flux 2.8.8 drops `v1beta2`.
2. Check that [FluxInstance resource migration](https://fluxoperator.dev/docs/crd/fluxinstance/#resources-migration-configuration) is enabled. Request reconciliation with `kubectl -n flux-system annotate fluxinstance flux reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite`. Wait for reconciliation and verify `kubectl get crd gitrepositories.source.toolkit.fluxcd.io -o jsonpath='{.status.storedVersions}'` reports only `v1`. Repeat the storage check for every affected CRD. If an old version remains, stop and investigate migration errors. Never clear the status field to bypass migration.
3. After verifying the migration and before upgrading Flux, stop k3s and save a separate **post-migration checkpoint** of SQLite with the matching token and working bootstrap inputs. Stage the pinned distribution change and restart k3s. Verify the FluxInstance's applied revision, controller image IDs, retained resource UIDs and specifications, and CRD versions. Confirm reconciliation after restart.
4. If a failed distribution upgrade requires a datastore restore, stop k3s, verify the matching server token and restore the post-migration checkpoint and its bootstrap inputs before restarting k3s. The rehearsal restored Flux 2.7.5 this way and retained the GitRepository in `v1` storage. This rewinds all cluster writes since the checkpoint. Rolling back the Helm chart alone cannot undo a storage migration.

### Current pin coverage

- Erebonia and the Flux and Woodpecker VM tests share `pkgs.mmell.k3s`, currently k3s 1.36 from locked Nixpkgs.
- Nix supplies verified archives for Flux bootstrap. After adoption, Flux fetches cert-manager from the Git-selected OCI digest. Staging retires the active Nix chart selection. Erebonia selects the source, Kustomize, Helm and notification controllers from the Operator’s pinned embedded distribution. Other chart-managed images still need qualification during add-on migration.
- The [virtualization handoff](../virtualization-handoff.md) uses a version-pinned Multus chart from Rancher’s HelmRepository and the Git-packaged KubeVirt operator release. The `flux-bootstrap-guards` check verifies release hashes and rendered digest references for both network plugins and the operator, API, controller, handler and launcher.

### Woodpecker images

[Erebonia’s registry](../../hosts/erebonia/k3s/registry-images.nix)
publishes six [Nix-built images](../../hosts/erebonia/k3s/woodpecker-images.nix).
The [OCI helper](../../lib/common/cluster/static-oci/image.nix) returns each
layout for Nginx and a file containing its digest-qualified pull reference.
Update each upstream Woodpecker image once in [cluster.nix](../../lib/common/data/cluster.nix).
Set its release tag, registry digest and Nix archive hash. The tag selects
the agent protocol fixture or names the derived internal-CA plugin.
The archive hash verifies the fetched bytes. The local registry digest is
computed from the published layout. Two consumers use these references.

- [Cluster packaging](../../hosts/erebonia/k3s/cluster-tree.nix) inserts
  the reference into the native admission allowlist that Flux reconciles. The same
  packaging step fills the agent and worker image slots from their own publications.
- [Saint-Arkh](../../hosts/erebonia/microvm/guests/saint-arkh/modules/woodpecker.nix)
  reads the checkout and CI toolchain references. Its [environment file](../../hosts/erebonia/k3s/woodpecker-environment.nix)
  supplies the default and trusted clone plugin and makes both public image
  references available for workflow substitution. This needs no worker disk or live cluster. The address `localhost:5000`
  refers to the node pulling the image on Erebonia.

The [server default](https://woodpecker-ci.org/docs/administration/configuration/server#default_clone_plugin)
supplies a clone image when a workflow omits its clone step and enables
cloning. The [trusted clone list](https://woodpecker-ci.org/docs/administration/configuration/server#plugins_trusted_clone)
allows plugins to receive Git credentials. Woodpecker 3.21 also adds the
default image to this list. Review changes to the plugin build as trusted code.

Both workflows here explicitly choose their clone step. The
[Kubernetes smoke test](../../.woodpecker/k8s-workspace-smoke.yml) requests
`backend: kubernetes` and uses `EREBONIA_CLONE_IMAGE` and `EREBONIA_BUILD_IMAGE`
from the server at compile time. Activate the matching Saint-Arkh configuration
before running this workflow. The
[full checks](../../.woodpecker/full-checks.yml) request `runner: nixos-kvm`
and use the worker’s local `plugin-git` executable. The server learns these
step choices from the workflow files when it compiles a run.

The registry exposes only the active generation. Preserve the matching
closure, including the original QCOW2, and follow the
[drained cutover and rollback procedure](../operations/erebonia-oci.md).

Keep the [manual smoke workflow](../../.woodpecker/k8s-workspace-smoke.yml)
pinned to the internal-CA plugin and the CI toolchain image. The admission check compares
each step to its resolved reference. Update source digest, archive hash and
tag together when changing an external image. The source digest identifies
the upstream image. The final served digest identifies the OCI conversion.

### Native build admission

The trusted `ci-workloads` parent owns [both policy and binding pairs](../../hosts/erebonia/kubernetes/infrastructure/ci/build-admission.yaml).
The Kubernetes API server enforces them in `woodpecker-builds`. The
agent publisher cannot change the rules. The agent accepts the runtime
class and service account requested by each step. Admission enforces
`runsc` and `woodpecker-build-step`, rejects token automount overrides and
token projections, and restricts regular, init and ephemeral containers to
the five published digest references. This covers Pod creation and updates,
including updates through `pods/ephemeralcontainers`. Controller-created
pods face the same checks. A controller template can be accepted even when
the resulting pods will be denied.

For a non-root workspace step, Woodpecker requests an `init-*` container
with `busybox:stable-musl` and pull policy `Always`. On creation, the
mutating policy replaces that combination with the published
`woodpecker-workspace-init` digest and `IfNotPresent`. This preserves
[cached startup](../operations/erebonia-oci.md#ci-availability-during-generation-switches)
and avoids sharing BusyBox pull records. The helper contains only static
`/bin/mkdir` and defaults to UID/GID 1000. The agent supplies
`mkdir -p <working-directory>`. Use the toolchain image for shell steps.

Follow the [drained rollout checks](#woodpecker-build-limits) when updating
either policy or the helper. Run `./scripts/run-checks.sh woodpecker-admission woodpecker-integration`.
The admission check compares smoke workflow substitutions with the server's
published references. The [integration VM](../../tests/modules/woodpecker-integration.nix)
uses the agent's RPC version and a [synthetic coordinator](../../tests/modules/woodpecker-coordinator.py).
It exercises native admission, publisher protection, gVisor, non-root
workspace access, cleanup and server dry-run denials. It bypasses the
real workflow compiler and Git checkout. Run the manual Kubernetes probe
on the drained lane before reopening CI. The KVM worker uses a different
backend.
