# Deployment from a NixOS generation

Erebonia runs the [NixOS-managed Flux Operator bootstrap](cluster-ownership.md).
The [infrastructure root](../../modules/flux/oci.nix)
enrolls the [privileged inventory](../../hosts/erebonia/kubernetes/infrastructure/)
at the selected artifact digest. The inventory defines child Kustomizations and their
permissions. Follow the [one-time transfer](#transfer-the-existing-erebonia-cluster)
before the first switch from the earlier AddOn layout. Calvard has its own
[bootstrap qualification](https://forgejo.internal/mutantmell-net/dotfiles/issues/256).

## Deployment authority

| Change                                          | Who selects the revision              | What follows                                                           |
| ----------------------------------------------- | ------------------------------------- | ---------------------------------------------------------------------- |
| Single-host k3s platform and assigned workloads | Operator activates a NixOS generation | Flux reconciles the exact workload inputs selected by that generation  |
| Edith's guest OS after enrollment               | Operator merges to reviewed `main`    | Pinned Comin in the guest can build and activate changes independently |
| Standalone Home Manager                         | Workstation user                      | Existing user workflow                                                 |

Woodpecker provides advisory checks. The operator retains merge authority and
can repair CI even when checks are unavailable. Keep agents restricted to fork
PRs and keep publication, signing and promotion credentials out of PR execution.
A merge alone must leave the active cluster selection unchanged. A change to a
shared module can still affect an enrolled guest at its next poll.

## Selecting a commit

The [Erebonia configuration](../../hosts/erebonia/k3s/delivery.nix)
packages the host and shared Kubernetes trees as a Flux OCI artifact.
It applies the [published image references](cluster-ownership.md#woodpecker-images)
before publishing the bundle. The [OCI module](../../modules/flux/oci.nix)
publishes the resulting manifest digest in OCIRepository `flux-system/nixos`
through the `flux-root` AddOn. The `flux-infrastructure` AddOn points Flux at
`./hosts/erebonia/kubernetes/infrastructure`. Leave FluxInstance sync unset.
k3s retries these manifests as the CRDs become available.

The infrastructure root uses the existing `kustomize-controller` account.
This is administrative access. Treat changes under `modules/flux/`,
`hosts/erebonia/kubernetes/infrastructure/`, and all privileged workload paths and bases
as cluster administration. Require operator review on protected main before
selecting a commit. Check the complete rendered diff, including any referenced
paths, substitutions and grants. Keep ordinary workload publishers unable to
write Kustomizations, impersonate installers or change their own permissions.

The root applies namespaces, publisher accounts, admission controls and
child Kustomizations. Each chain starts after its parent's apply succeeds.
Both administrative parents (`infrastructure` and `ci-workloads`)
prune omitted entries, including child registrations, RBAC and admission
policies. Both protect namespaces with a Kustomize patch, orphan their
inventories if the parent itself is deleted and never wait for children.
Scoped children use pruning and the default `MirrorPrune` deletion policy.
Removing a registration therefore starts cleanup of the child's inventory.
After [onboarding the admission policies](#enabling-pruning-on-an-existing-cluster),
[retire a child and its dedicated grants](#retiring-a-root) in one generation.
An invalid CI image blocks the generation build. After publication,
unrelated chains can reconcile independently of a failed CI workload.
Check the children individually. Root readiness only confirms publication.

The artifact depends on the packaged files and resolved image references.
Local builds work from dirty checkouts and path inputs without a Git
revision. Include new files in the flake source before building. An
unrelated commit alone does not change the manifest digest.

For an operator release, record the reviewed dotfiles commit, the activated
NixOS generation and the resulting OCI digest together in the deployment
record. Verify the checkout and read the built source pin before activation.
When using a wrapper flake, verify its selected dotfiles input and use the
wrapper's host output. For a direct build from this repository, these commands print both identifiers.

```sh
set -eu
test -z "$(git status --porcelain)"
git rev-parse HEAD
root=$(nix build --no-link --print-out-paths .#nixosConfigurations.erebonia.config.services.k3s.manifests.flux-root.source)
jq -er '.spec.ref.digest' "$root"
```

Keep the review history reachable for audit. Retain the complete Nix closure
of each rollback generation. The same Git revision can produce different
worker disks and OCI digests. A commit hash alone cannot recover those bytes.

## Switching layouts and rolling back

Follow the [OCI cutover procedure](../operations/erebonia-oci.md) to migrate
an existing Git-backed cluster. Switch or roll back the entire generation,
including its trusted path, digest, registry trees and matching Saint-Arkh
configuration. Never change only the live source pin. The AddOns, registry
and consumers can converge at different times. Keep the roots intact and
check every applied revision before reopening CI. A cold pull for a superseded
digest can fail even when a retained generation still contains it. Follow
the [CI retry guidance](../operations/erebonia-oci.md#ci-availability-during-generation-switches)
after the switch.

## Prerequisites for enabling a root

- Verify both [registry listeners](../../hosts/erebonia/k3s/registry.nix).
  Flux fetches `oci://10.42.0.1:5001/clusters/erebonia` through the CNI
  gateway. Inside the source-controller pod, `localhost` would refer to the
  pod itself. The [endpoint definitions](../../hosts/erebonia/k3s/registry-endpoints.nix)
  keep the gateway address and certificate in sync. The source listener
  binds before the gateway exists. Keep the port closed
  on external interfaces. Containerd pulls local images from `localhost:5000`.
  Each listener requires its own client identity. Keep external registries
  independent of this host registry.

- Prepare an isolated workload namespace with appropriate admission and
  runtime restrictions. Review the root's target namespace, inventory and
  role bindings. Deployments allow running code and mounting namespace
  resources. Keep sensitive Secrets and privileged accounts out of reach.
- Pin every workload image by approved digest. Verify image availability
  before selecting a commit. Keep host-built images and their consumers
  under the current owner until their exact runtime references and recovery
  are qualified. Pin charts and any future child sources independently.
  Reject unresolved substitutions. A Git pin alone cannot constrain mutable
  dependencies or guarantee image availability.

## Adding a workload

1. Add a Kustomize package under `hosts/erebonia/kubernetes/workloads/<name>`.
   Pin its images and charts and review [workload ownership](cluster-ownership.md#workload-review).
2. Add the namespace boundary and narrowly scoped publisher grants to the
   infrastructure inventory. Add a child Kustomization with that account,
   the pinned `nixos` source and the exact workload path. Depend on
   `infrastructure` or an existing chain that already does. Declare health,
   deletion and pruning behavior explicitly. Include both in the parent
   kustomization. Record the new files and any parent dependency patches
   in [Erebonia’s inventory check](../../hosts/erebonia/tests/flux-inventory.yaml).
   Run `./scripts/run-checks.sh flux-bootstrap-guards` and review the complete
   rendered package and grants.
3. Review and merge. Select the reviewed commit through the normal NixOS
   generation. No component-specific Nix change or k3s AddOn is needed.
   Verify the child's inventory, scoped permissions, health and image IDs.

## Transfer the existing Erebonia cluster

This historical procedure requires the matching Git-based generation and
checkout. Finish it before migrating to OCI. Use it only after the three legacy workload handoffs. A new cluster skips
the retirement command. Keep independent admin access and a current backup.
Deploy the ownership change alone, with the same workload pins and credentials.
No CI drain or VM replacement is planned for this change.

From the reviewed checkout on the operator workstation, before activating the
new generation, run the retirement command.

```bash
./scripts/retire-flux-bootstrap.sh erebonia.internal
```

The command stops publication of the old pilot bundle, checks that only
`Deployment/flux-pilot/git-pilot` is marked for pruning and deletes its
Kustomization while the delete grant is still live. It retires the pilot
account and grants, orphans the other AddOns and removes the old writer
links. It removes the isolated pilot namespace only if no other consumers
remain. Inspect any reported leftovers before removing their isolation.
The shared GitRepository, CA, CI inputs and active workloads remain live.

On Erebonia, select the reviewed revision in the usual wrapper flake and run
`nixos-rebuild switch`. If interrupted before the switch, repair and repeat
the retirement command. Once switched, roll forward. Re-activating an older
generation could restore competing writers.

```bash
k3s kubectl -n flux-system get gitrepository,kustomization
k3s kubectl -n kube-system get addon | grep flux
k3s kubectl -n kubevirt get role/flux-kubevirt-health --show-labels
k3s kubectl -n flux-platform get helmrelease
k3s kubectl get clusterpolicies
k3s kubectl get vmi -A
```

Expect both sources and all children Ready at the selected commit,
including `infrastructure` and `ci-workloads`. The old `nixos`
Kustomization is gone. The KubeVirt health role carries
`kustomize.toolkit.fluxcd.io/name=infrastructure`. Compare running VMI
UIDs with their pre-switch values. Verify a normal pipeline and recheck at
the next planned boot. Among Flux AddOns only the Operator, source,
infrastructure and CI inputs should remain.

## Reconciliation and recovery

NixOS must start the core without Forgejo on every cluster. Retain k3s,
the air-gap archive, Operator chart, Operator and controller images, local
CA trust independently of Git. Keep Forgejo
and its storage, DNS, identity and networking available through core host
services independently of Flux. Keep host repair available without k3s.
These bootstrap measures do not establish WAN independence for other add-ons.

Erebonia can reconcile the retained source without a running Forgejo.
Repository checkout by CI, remote charts and external images still need
their respective services. The host generates fresh TLS material under
`/run/static-oci` on boot. The `flux-oci-tls` service publishes the source
client identity in `flux-system/nixos-oci-tls` and periodically repairs it.
The containerd identity stays on the host. Check the following on Erebonia.

```sh
systemctl status k3s nginx static-oci-pki
journalctl -b -u flux-oci-tls
k3s kubectl -n flux-system get fluxinstance,ocirepository,kustomization
k3s kubectl -n flux-system get ocirepository/nixos -o yaml
k3s kubectl -n flux-system get kustomization/infrastructure -o yaml
```

Compare the built manifest digest with `spec.ref.digest`,
`status.artifact.revision` and `status.lastAppliedRevision`. Check current
Ready conditions, inventory, rollout and Pod image IDs. If stale, inspect
the k3s AddOn, namespace, CRDs, TLS provisioning and Nginx. Repair the
failed dependency and observe the next retry. Keep private values out of logs.

For maintenance, suspend the Kustomization before changing desired state.
Use `--field-manager=flux-client-side-apply` when patching `spec.suspend`
or requesting reconciliation on a Git-managed child. Ordinary kubectl
edits may be discarded when the parent next applies its inventory.
If the source must also pause, suspend it second. The host may still update
the selected digest. Before resuming workloads, confirm the intended
generation, source revision, image availability and prune scope. Resume the
source first if needed and wait for its artifact to match. Select a retained
generation to restore the old pin. Persisted workloads may run before Flux
converges.

## Enabling pruning on an existing cluster

First deploy the pruning and namespace protections without dropping any
objects. Review **both parents** and every child before activation. Verify
all administrative namespaces carry `kustomize.toolkit.fluxcd.io/prune: disabled`
on the live objects after convergence. An annotation in a new artifact cannot
protect an object that is already missing from that artifact. Check for
historical objects absent from the current inventory separately. Flux cannot
garbage-collect an object it has already forgotten.

Confirm all three [retirement policies](../../hosts/erebonia/kubernetes/infrastructure/retirement.yaml)
and bindings are in the infrastructure inventory. On the operator workstation,
check that the API denies server-side dry runs with the named policy before
combining any child and grant removal. Use live consumers for these probes.

```bash
# Expect protect-flux-publishers while runtimeclasses exists.
kubectl -n flux-system delete sa/publish-runtimeclasses --dry-run=server --wait=false
kubectl delete clusterrolebinding/publish-runtimeclasses --dry-run=server --wait=false
# Expect protect-helm-installer while a platform release uses install-platform.
kubectl -n flux-platform delete sa/install-platform --dry-run=server --wait=false
```

Stop on success or an unrelated denial. The first reconciliation that creates
a policy cannot rely on it being active. Recheck after restoring an older
datastore. Never combine first adoption with retirement.

Compare live `status.inventory.entries` against the new
rendered tree, including objects left by earlier writers. Check `managedFields`
and labels before adoption. An omitted object can disappear on the first
successful reconciliation. Back up mutable data and retain both generations.
Drain CI and avoid combining this switch with removal of any platform service.

1. On Erebonia run `bash hosts/erebonia/k3s/retire-manifests.sh --check`
   from the reviewed checkout. Inspect the old `runtimeclasses` AddOn and
   record both RuntimeClass UIDs and handlers. Resolve any unexpected link
   or differing handler before activation.
2. Activate the new generation. Before k3s starts, the host removes only
   recognized legacy manifest links. Confirm `runtimeclasses.yaml` is absent
   under `/var/lib/rancher/k3s/server/manifests` including dangling symlinks.
   Verify that `flux-system/runtimeclasses` is Ready at the selected revision,
   both classes retain their UIDs and the Flux inventory owns both. Verify
   all children, an actual runsc build, and the same state after a restart.
3. Once accepted, inspect the inactive AddOn again and retire its tracking
   record with `k3s kubectl -n kube-system delete addon/runtimeclasses --cascade=orphan --ignore-not-found`.
   Confirm the classes survive and the AddOn stays absent.
4. To roll back across this handoff, first suspend the `runtimeclasses`
   Kustomization and set its deletion policy to `Orphan`. Verify both fields.
   Restore the older generation, confirm the old manifest and handlers and
   wait for the parent to apply the old digest. Delete the orphaning child
   and retire only the unused `publish-runtimeclasses` binding, role and
   ServiceAccount. Check UIDs and CI before resuming traffic.

### Deletion boundaries

Keep namespaces, CRDs, PVs and claims outside disposable inventories. For
the guest namespace, KubeVirt CRD and KubeVirt installation, `kustomize.toolkit.fluxcd.io/prune: disabled`
and withheld delete grants protect the live objects. Uninstalling the KubeVirt
installation can remove VM APIs and guests outside Flux. Keep
`BlockUninstallIfWorkloadsExist` enabled and decommission it separately
with the operator and webhooks still running. Keep chart CRDs via
Helm's `helm.sh/resource-policy: keep`. Verify retention in the installed
release manifest before decommissioning. An annotation on an individual
object cannot protect it from namespace deletion or operator cleanup.

For a Helm uninstall, drain consumers and remove dependent custom resources
first. Keep prerequisite controllers, webhooks and chart sources available
through uninstall. Confirm Helm storage and release resources are gone and
review retained resources before withdrawing a separate chart source. Keep
the former name in any surviving scoped RBAC through cleanup. Reverse
`dependsOn` ordering is not automatic. Rollback can restore declarations
and images but cannot restore deleted volume contents or an in-flight job.
Image caches and old Nix closures follow their own garbage collection policies.

## Retiring a root

Treat disabling source delivery or returning to a generation that predates it
as an ownership handoff. Removing the manifest does not remove the live
resources. Deleting a pruning Kustomization can delete its workloads.

Keep the two administrative parents registered. To retire the CI parent,
first drain its inventory in place. Deleting it directly orphans its children.

### Preview administrative removals

From the proposed checkout on an operator workstation with kubectl,
Kustomize, Python and PyYAML, select the live Erebonia context explicitly.

```bash
python3 scripts/check-flux-retirement.py --context erebonia --probe
```

The preview checks the current source digest, both parents' readiness,
revision and pruning, then lists dropped inventory IDs. It flags unfinished
deletions, missing guards, suspended children and suspended inventoried
HelmReleases. The optional `--probe` expects the publisher and installer
policies to deny server-side dry-run deletes of the two ServiceAccounts
above. Omit it when those example consumers are no longer present.

For publishers that remain, the preview checks proposed bindings and rules
for get and delete access to disposable objects in live child inventories.
Keep chart object names stable when upgrading versions, even for historical
names such as `multus-v4-2-411`. If a rename is necessary, authorize both
names until the old object is gone. Review admission rules, installer
permissions and ownership changes separately. A rebuild neither runs the
preview nor waits for Flux convergence.

### Prune managed resources

1. Drain consumers and review the [deletion boundaries](#deletion-boundaries).
   Confirm the child is Ready, active, pruning and using `MirrorPrune`.
   Record its inventory. Retire dependents before prerequisites.
2. Remove the child registration, package and dedicated publisher grants
   together. Remove references to the retired child. Keep shared publishers
   and the shared installer for any remaining consumers. Update the inventory
   checks alongside the manifests. Activate once via switch or boot.
3. Confirm the parents reach the selected digest, the retired child and
   disposable objects are gone, Helm uninstall completed and dedicated
   permissions were revoked. Verify protected objects separately.

The API checks DELETE requests against live `flux-system` Kustomizations
and `flux-platform` HelmReleases. Terminating consumers count. During cleanup
the parent can report `PruneFailed` while the API refuses to delete an
in-use grant. Flux retains failed deletions in inventory and retries.
Inspect the named consumer, its finalizers, controller events and admission
denial if this persists. Restore missing permissions or controllers and allow
reconciliation to retry. Do not strip finalizers.

A release can finish uninstalling after its chart approval disappears.
For a terminating HelmRelease, `publish-platform` lets the Flux
`helm-controller` service account remove its own finalizer while preserving
the release spec and every other finalizer. This also handles retries after
a successful uninstall. If an old release is stuck on that admission denial,
activate the corrected policy and wait for the controller to retry. Verify
the HelmRelease disappears and check the Helm storage and chart resources.

Resume suspended HelmReleases and child Kustomizations before retirement.
Admission blocks their deletion to avoid skipping cleanup, except for an
explicit Orphan handoff of a child. The read-only KubeVirt health grants can
retire while a shared publisher remains active.

Grant protection covers whole-object deletion for the reviewed names and
labels. It cannot prevent in-place permission reductions, removal of the
ownership labels or namespace deletion. Preserve old grants through an
ownership change. The admission policies and bindings in the two trusted parents are protected
from automatic pruning. The [build admission migration](../operations/native-build-admission.md)
requires separate generations to retire consumers before their dependencies.
Retire those boundaries explicitly after verifying all consumers are gone.
An interrupted rollback cannot cancel an accepted Kubernetes deletion. Wait
for cleanup and recreation before relying on the replacement.

### Retain managed resources

For a deliberate handoff, suspend the child and set `spec.deletionPolicy`
to `Orphan` before withdrawing its registration. Verify both fields live.
The preview flags this exception for review. After the parent prunes the
registration, verify the retained objects and replacement owner before
withdrawing permissions. An earlier generation with parent pruning disabled
can still require explicit deletion of the orphaning registration.

## Disposable local OCI proof

Run `nix build -L --no-link .#flux-oci-migration` on x86_64 Linux with KVM
for the [Git migration test](../../tests/modules/flux-oci-migration.nix).
A disposable Git remote and k3s CI AddOn supply the old revision and
selector. The test switches the running host to the production OCI module,
rolls back to Git and activates OCI again. It checks the same three Flux
roots and a workload ConfigMap throughout. This exercises source selection
and retirement of the old link. Actual Woodpecker image imports, Forgejo
trust and VM replacement still need the [operator checks](../operations/erebonia-oci.md).

Run `./scripts/run-checks.sh static-oci` for the build checks. Run
`nix build -L --no-link .#flux-static-oci` on x86_64 Linux with KVM for the
[isolated VM](../../tests/modules/flux-static-oci.nix). The full x86_64 Linux CI suite runs it as `flux-static-oci`.
The equivalent `flux-generation` target runs the same VM.
It uses the Erebonia registry module
without a Git server and exercises a
small Deployment with a persistent volume and a restricted publisher.

[The builder](../../lib/common/cluster/static-oci/bundle.nix) packages an
already resolved source tree with Flux CLI and ORAS. The fixture binds two
different image builds to their matching configurations. It also exercises
publisher access boundaries and the platform admission policies.

[Erebonia](../../hosts/erebonia/k3s/registry-images.nix) supplies the registry
address, repository, source tag and one dockerTools archive or executable
stream to the [OCI helper](../../lib/common/cluster/static-oci/image.nix).
Skopeo writes a `layout` with gzip layers. Allow temporary space for the
entire archive when converting a stream. The helper reads the final manifest
digest from `layout/index.json` at build time and writes
`registry/repository@sha256:…` to the `reference` file. Conversion can
change the digest. Update all consumers together.

[The Nginx configuration](../../lib/common/cluster/static-oci/default.nix)
maps each declared repository to a whole immutable OCI layout output. Nix
evaluation generates two NixOS locations per repository, one for manifests
and one for blobs. Both accept only SHA-256 digest paths. A separate
[build step](../../lib/common/cluster/static-oci/link.py) per repository
verifies the size and digest of its single OCI image manifest, config and
layers. Only `application/vnd.oci.image.manifest.v1+json` is accepted. Both
ORAS and Skopeo produce that type here. The builder links only verified
files into a dedicated static root. Nginx serves the links directly.
Evaluation never reads a built layout.

Review file exposure and reader access separately. The export tree above
limits which store files Nginx can serve. The [TLS virtual hosts](../../hosts/erebonia/k3s/registry.nix)
use separate client identities to control who can read each export. Treat
digests as public identifiers. Without client authentication, a reachable
client with the source digest could fetch the entire bundle, including
infrastructure policy and encrypted Secrets. Keep this restriction even
when the external firewall blocks the port, since pods use the CNI gateway.

The server certificate lets clients verify the registry. On each boot,
`static-oci-pki` generates the identities before Nginx and k3s start.
Once the API is available, `flux-oci-tls` publishes the server trust anchor
and Flux client credentials. Even with anonymous reads, Flux would still
need the new trust anchor to verify this self-signed server.

The server supports digest pulls only. It has no tag discovery, uploads,
deletion, independent data store or global containerd mirror. Bootstrap
images are preloaded separately.

[The driver](../../tests/modules/flux-static-oci.py) pauses the child while
the trusted root advances. It checks a warm restart, removes the old image
and layers, and expects the old digest to fail until the child reconciles.
A retained closure supports rollback but does not keep old digests online.
The driver checks the child revision and running image separately from
source readiness, then tests rollback and reboot into the retained generation.
The retirement test uses a local ConfigMap-only Helm chart, the Multus
release contract and real publisher permissions. It never installs a CNI. It holds test finalizers
past one minute, interrupts the controller and checks uninstall and grant
revocation. It checks suspended consumers and removal of read-only health
grants with a shared publisher. Separate cases roll back during blocked
retirement and skip a generation, withdraw chart approval alongside the
release, reboot during cleanup and converge on the
new generation after the test hold is released without another activation.
This exercise does not qualify the Woodpecker or KubeVirt workloads for
migration. See [#429](https://forgejo.internal/mutantmell-net/dotfiles/issues/429)
for the remaining gates.

## When to reconsider shared delivery

Erebonia runs a single-host cluster. Calvard’s planned cluster will be
independent. Before adding a second node to **one cluster**, [revisit Git and CI promotion](https://forgejo.internal/mutantmell-net/dotfiles/issues/368).
A single node's store and containerd cache cannot establish artifact availability
on every eligible node. Review distribution, scheduling, version skew, offline
rejoin, rollout order and recovery. Centralized fleet publication would also
require trusted execution isolated from PR state, verified complete closures,
signature trust and protected promotion of the exact validated revision.

Keep an operator-controlled Nix build and repair route outside the cluster.
Physical host enrollment and tighter access restrictions require separate
operator approval and tested independent console recovery. The
[earlier fleet specification](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/6a6f7461/docs/design/fleet-delivery.md)
preserves the detailed requirements for future review.
