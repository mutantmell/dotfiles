# Deployment from a NixOS generation

Erebonia runs the [NixOS-managed Flux Operator bootstrap](cluster-ownership.md).
The [infrastructure root](../../modules/flux/infrastructure.nix)
enrolls the [privileged inventory](../../hosts/erebonia/kubernetes/infrastructure/)
at the selected commit. The inventory defines child Kustomizations and their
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

The [Erebonia configuration](../../hosts/erebonia/k3s/flux.nix) takes the
full dotfiles `self.rev` from the flake that builds the system. NixOS
supplies the public CA Secret and the commit-pinned GitRepository
`flux-system/nixos` directly from the [Git module](../../modules/flux/git.nix)
under the `flux-root` AddOn. The separate `flux-infrastructure` AddOn
points Flux at `./hosts/erebonia/kubernetes/infrastructure`. Leave FluxInstance
sync unset. k3s retries these manifests as the CRDs become available.

The infrastructure root uses the existing `kustomize-controller` account.
This is administrative access. Treat changes under `modules/flux/`,
`hosts/erebonia/kubernetes/infrastructure/`, and all privileged workload paths and bases
as cluster administration. Require operator review on protected main before
selecting a commit. Check the complete rendered diff, including any referenced
paths, substitutions and grants. Keep ordinary workload publishers unable to
write Kustomizations, impersonate installers or change their own permissions.

The root applies namespaces, publisher accounts, admission controls and
child Kustomizations. Each chain starts after its parent's apply succeeds.
The parents disable pruning and do not wait on their children. A failed or
missing CI image input therefore leaves the other chains free to reconcile.
Check the children individually. Root readiness only confirms publication.

Build releases from a clean published commit reachable on the internal
Forgejo remote. The enabled configuration rejects missing, dirty and malformed
revisions. Pure evaluation cannot establish publication or continued access.
Check both on the release builder. For example, before building Erebonia
from the current reviewed checkout, run these checks.

```sh
set -eu
test -z "$(git status --porcelain)"
rev=$(git rev-parse HEAD)
test "$(nix flake metadata --json | jq -r .revision)" = "$rev"
git fetch https://forgejo.internal/mutantmell-net/dotfiles.git refs/heads/main
git merge-base --is-ancestor "$rev" FETCH_HEAD
git cat-file -e "$rev:hosts/erebonia/kubernetes/infrastructure/kustomization.yaml"
git cat-file -e "$rev:hosts/erebonia/kubernetes/workloads"
```

For development, run the quick checks from a working tree. Commit changes
on the topic branch before running full preflight. The Erebonia system
and `host-eval-erebonia` require a clean Git checkout with a revision.
A local commit suffices for evaluation. Publish it before deployment.

Keep the commit reachable for every supported rollback generation, even
after a history rewrite or repository restore. A Nix GC root retains the
SHA and bootstrap artifacts. Forgejo must retain Git history. A missing
commit must leave the source degraded. Never substitute a branch tip.
Unrelated dotfiles changes can advance the selected SHA on the next host rebuild.

## Switching layouts and rolling back

For a cluster already using the Git infrastructure parent, activate the reviewed
generation normally. Skip the one-time retirement procedure below. Keep the
previous closure and both Git commits reachable. The previous generation points
at `kubernetes/infrastructure/erebonia` and `kubernetes/clusters/erebonia` in
its own revision. The new one uses the [host layout](cluster-ownership.md#three-layer-repository-layout).
Switch or roll back the whole generation, including its trusted path, source
pin and verified CI inputs. Avoid changing only the live GitRepository commit.
Use matching revisions of the handoff tools and manifests for any legacy transfer.

The AddOns, Git artifacts and CI import can converge at different times.
A path missing from the other revision can temporarily fail reconciliation.
Leave the existing objects and their ownership intact. Verify both source
artifacts, the selected CI map and all parent and child paths, Ready conditions
and applied revisions before accepting the switch. If a mismatch persists,
check the Git fetch and CI import, then repair delivery or reactivate the
retained generation. Never delete a root or enable pruning to clear a path error.

## Prerequisites for enabling a root

- Confirm anonymous HTTPS reads of the public dotfiles repository from
  the cluster network. NixOS supplies only the public internal CA certificate
  in the `nixos-git-ca` Secret referenced by the GitRepository. Flux receives
  no Forgejo account or token. Keep certificate verification enabled. If
  access fails, check repository visibility, DNS and CA trust before rollout.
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

Use this only after the three legacy workload handoffs. A new cluster skips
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

During a slow Calvard boot, allow Forgejo to start after Flux. The Git source
can report a fetch failure while the host and controllers are healthy. Cached
workloads can keep running. On a cold start Flux may have no artifact at all.
When Forgejo returns, expect automatic convergence without a host switch,
manual reconcile or service restart. Use the following commands to inspect the enabled root.

```sh
systemctl status k3s
k3s kubectl -n flux-system get fluxinstance,gitrepository,kustomization
k3s kubectl -n flux-system get gitrepository/nixos -o yaml
k3s kubectl -n flux-system get kustomization/infrastructure -o yaml
```

Compare the selected SHA with `spec.ref.commit`, `status.artifact.revision`
and `status.lastAppliedRevision`. Check current Ready conditions, inventory,
rollout and Pod image IDs. If stale, inspect the k3s AddOn, namespace, CRDs,
CA chain, anonymous read access and commit retention. Repair the
failed dependency and observe the next retry. Keep private values out of logs.

For maintenance, suspend the Kustomization before changing desired state.
Use `--field-manager=flux-client-side-apply` when patching `spec.suspend`
or requesting reconciliation on a Git-managed child. Ordinary kubectl
edits may be discarded when the parent next applies its inventory.
If the source must also pause, suspend it second. The host may still update
the selected commit. Before resuming workloads, confirm the intended
generation, source revision, image availability and prune scope. Resume the
source first if needed and wait for its artifact to match. Select a retained
generation to restore the old pin. Persisted workloads may run before Flux
converges.

## Retiring a root

Treat disabling Git delivery or returning to a generation that predates it
as an ownership handoff. Removing the manifest does not remove the live
resources. Deleting a pruning Kustomization can delete its workloads.

1. Review the inventory, consumers, running identities and data. Suspend
   the specific child. Keep shared sources and parent roots available.
2. For retained objects, set and verify `spec.deletionPolicy: Orphan` before
   removing a root. For intentional pruning, confirm the exact inventory
   and keep the delete grant until finalization completes.
3. Remove the desired child from its Git parent. After observing the parent
   at that revision, remove the surviving child explicitly when parent
   pruning is disabled. Check workload disposition and clean up unused
   permissions separately. Keep isolation until the last consumer is gone.

## Disposable Git proof

Run `nix build -L --no-link .#flux-generation` on x86_64 Linux with KVM.
The [VM](../../tests/modules/flux-generation.nix) boots a GRUB disk and
uses the [shared bootstrap archives](../../lib/common/cluster/flux-images.nix).
It enrolls a restricted test workload from Git without any additional
k3s AddOn. It serves A with the earlier paths, B with the host layout and a deliberately broken A-layout commit over anonymous HTTPS. Their manifests
contain build-derived image digests, so the VM substitutes the fixture SHAs
and a disposable public certificate at activation. The TLS private key
stays in the VM. The [evaluation check](../../tests/lib/flux-bootstrap-guards.nix)
separately exercises the production `self.rev` binding.

The [driver](../../tests/modules/flux-generation.py) controls Git and a
separate, read-only subset of the Distribution v2 API on loopback HTTP.
Kubelet pulls the workload by digest. The [fixture renderer](../../tests/modules/flux-render.sh)
requires a complete digest for that repository and rejects missing or
unresolved inputs before emitting the Deployment. This guard covers only
the disposable manifests. Production consumers need their own validation.

The test covers startup without Git, an untrusted certificate, advancing
main, suspension and drift repair, a missing commit, switch, reboot, GRUB
rollback and reactivation. With Git online it distinguishes a healthy
source from a failed rollout. A wrong pin requires selecting a retained
commit. Late publication and a registry outage require only restoring the
selected bytes. The driver checks fresh Flux status, pod image ID, live
output and PVC history. It checks eviction of each fixture's manifest,
config, unique layer and snapshot before reuse and requires fresh registry
GETs. The fixture keeps registry bytes in the test closure. Recovery in
service depends on the remote retaining and serving those exact bytes.
This does not qualify production registry access, Forgejo permissions,
host-local imports, CSI or off-host recovery.

**Rolling back a generation restores the selected desired state only.**
The persisted k3s database, CRD storage versions, application data, VM disks and
guest OS generations have independent lifecycles. Check compatibility before
reactivating an older generation. Suspend reconciliation during incompatible
transitions and follow the [cluster recovery procedure](cluster-ownership.md#bootstrap-and-recovery).
Keep a fresh consistent SQLite checkpoint, matching server token and identity
material, off-host copies and an isolated restore rehearsal before risky changes.
Back up persistent data separately. Follow supported sequential k3s upgrades and
verify API, node, core pods, networking and KubeVirt health.

## Disposable local OCI proof

Run `./scripts/run-checks.sh static-oci` for the build checks. Run
`nix build -L --no-link .#flux-static-oci` on x86_64 Linux with KVM for the
[isolated VM](../../tests/modules/flux-static-oci.nix). Erebonia retains its
Git source and verified CI preloads. The VM uses no Git server and exercises a
small Deployment with a persistent volume and a restricted publisher.

[The builder](../../lib/common/cluster/static-oci/bundle.nix) packages an
already resolved source tree with Flux CLI and ORAS. Its revision annotation
records provenance. The digest of the final OCI manifest selects the exact
bytes. The fixture uses the same synthetic revision for two different image
builds and binds each configuration to its matching image digest.

[The image converter](../../lib/common/cluster/static-oci/image.nix) accepts
one local dockerTools archive or executable stream and its expected source
tag. Skopeo writes an OCI layout with gzip layers. Allow temporary space for
the entire archive when converting a stream. Use the **output** manifest
digest from `index.json` when resolving workload references. Conversion
changes the digest from the existing preload path. Keep the Git pilot and
Erebonia on their existing pins until consumers migrate together.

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

Use a dedicated TLS virtual host restricted to trusted readers. Every
export is readable without authentication by clients that can reach it.
The server supports digest pulls only. It has no tag discovery, uploads,
deletion, independent data store or global containerd mirror. Bootstrap
images are preloaded separately.

[The driver](../../tests/modules/flux-static-oci.py) pauses the child while
the trusted root advances. It checks a warm restart, removes the old image
and layers, and expects the old digest to fail until the child reconciles.
A retained closure supports rollback but does not keep old digests online.
The driver checks the child revision and running image separately from
source readiness, then tests rollback and reboot into the retained generation.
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
