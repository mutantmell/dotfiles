# Deployment from a NixOS generation

The operator selected this model for single-host Kubernetes clusters on 2026-12-26.
Erebonia runs the [NixOS-managed Flux Operator bootstrap](cluster-ownership.md).
Generation-based workload delivery and the independent Calvard cluster still
require implementation and live acceptance. Existing deployment and recovery
procedures remain in effect.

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

## What a generation must select

For each cluster, retain a coherent set of inputs reachable from the NixOS
system closure. Include the k3s runtime, bootstrap chart and Flux distribution,
the precise workload source identity, verified chart and image references and
the local artifacts needed to repeat activation. Keep recovery generations
rooted and size retention for their image archives. Build-time references alone
do not guarantee retention. Keep private keys and decrypted secrets out of the
store, workload bundles and CI.

NixOS owns the bootstrap, root source, root Kustomization and any host-supplied
image map. Keep them outside the inventory they enable. Flux owns only resources
that have completed a [single-owner handoff](cluster-ownership.md#three-tiers-of-ownership).
Keep host deployment and repair usable when Flux or k3s is unavailable.

The [source trial](https://forgejo.internal/mutantmell-net/dotfiles/issues/365)
compares an exact Git commit with locally delivered immutable manifests.
A Git source needs a reachable revision matching the actual build inputs,
a cluster-specific path and read-only access. Reject an ambiguous or dirty
selection. Never silently substitute the tip of a branch. A local bundle needs
a verified digest, retention and a recovery path for its serving mechanism.
Document which inputs still require network access on a cold start.

## Disposable single-host source trial

Run `nix build -L --no-link .#flux-generation` on x86_64 Linux with KVM.
The [VM](../../tests/modules/flux-generation.nix) uses the pinned Erebonia bootstrap,
the k3s airgap archive and the [controller fixtures](../../tests/lib/flux-images.nix).
This is an opt-in experiment with a real GRUB disk. The
[test driver](../../tests/modules/flux-generation.py) plays the host operator
during activation. Production hosts do not run this code.

| Candidate                                     | Integrity and checkout behavior                                                                                                                                                                 | Outages, retention and repair                                                                                                                                                                   |
| --------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Per-cluster GitRepository                     | Require a clean, reachable commit matching the build and a cluster path. Grant read access only. Rendering local image digests requires an additional binding to that commit.                   | Small host footprint. Preserve old commits and read credentials. A cold controller needs the Git server, DNS and trust chain or a mirror.                                                       |
| Locally served OCIRepository (exercised here) | Hash the rendered manifest containing the runtime image digest. A dirty build produces its own bytes and cannot silently select a branch tip. A digest identifies bytes, not who reviewed them. | Keep both archives in the closure and expose the manifest blobs read-only. Rebuild the serving directory from retained store paths after loss. A fresh source fetch requires the local service. |
| Local GitRepository                           | A read-only local Git server can expose a synthetic commit over a supported Git transport. Retain the generated tree and commit identity, independent of the checkout's branch.                 | Also needs a serving process, repository initialization and retention. It buys little here over serving immutable blobs directly.                                                               |

The OCI experiment uses a [minimal HTTP responder](../../tests/modules/flux-registry.py)
inside the disposable network. It accepts only reads by digest. Do not deploy
this server or generalize its cleartext transport and fixed CNI address to hosts.
There is no Git branch, CI publisher, registry push permission or mutable image
substitution in this path. The source choice for live use still needs operator
review. None of these options removes the need to verify and retain image bytes.

A and B are NixOS toplevels sharing the bootstrap. B is built as a specialisation
and installed as a separate system profile generation. Each
[selection](../../tests/modules/flux-selection.nix) supplies its own image archive,
reference, manifest and OCI digest. The pod checks an image-specific marker
against a literal in the corresponding manifest before writing to a test PVC.
The host verifies the import, stages a digest-specific source and waits for a
fresh reconciliation before repointing the root Kustomization. Only the
Deployment belongs to its inventory. This single-object change does not make
multi-object rollouts transactional.

The driver stops QEMU after syncing the disk, then boots through GRUB.
An API server can report persisted Ready conditions before kubelet reconnects.
Require the current node boot ID, successful pod execution and an acknowledged
fresh Flux reconciliation before accepting a restart. The driver manually
activates the generation after a rollback boot. The previous workload can
continue before that activation.

The two uncompressed test image archives each take 40,601,600 bytes with the
current inputs. The compressed workload layers are under 1 KiB each. Budget
for the full retained image history and containerd storage independently. The
driver keeps A running during a registry outage, then later removes A's image
references, verifies that CRI cannot resolve A and reimports it on rollback.
Image layers and snapshots may still be cached. The static hostPath PVC checks
data continuity on one disk only. It does not qualify CSI, off-host recovery
or cluster-state rollback.

## Activation and recovery contract

1. Build the selected manifests and derive local image digests from the bytes
   to be imported. Pin upstream artifacts explicitly. Verify the artifacts
   available to the runtime before exposing new references.
2. Coordinate the source and image references as one selection. Independent
   updates to a source and a mutable ConfigMap can race. Reject missing values
   and prevent mixed revisions from reaching workloads. Retain the last usable
   selection if staging fails.
3. Observe the actual source revision, applied resources, running digests and
   workload health. Host activation can finish while Flux is still reconciling.
   Record failures and support suspension, safe retries and independent repair.
4. Prove switch, staged boot, restart and rollback across two distinct
   generations in a disposable VM. Exercise interrupted imports, unavailable
   sources, cache loss and persistent volume survival. Verify reimport from
   retained inputs and document any manual recovery before
   [live adoption](https://forgejo.internal/mutantmell-net/dotfiles/issues/366).

**Rolling back a generation restores the selected desired state only.**
The persisted k3s database, CRD storage versions, application data, VM disks and
guest OS generations have independent lifecycles. Check compatibility before
reactivating an older generation. Suspend reconciliation during incompatible
transitions and follow the [cluster recovery procedure](cluster-ownership.md#bootstrap-and-recovery).
Keep a fresh consistent SQLite checkpoint, matching server token and identity
material, off-host copies and an isolated restore rehearsal before risky changes.
Back up persistent data separately. Follow supported sequential k3s upgrades and
verify API, node, core pods, networking and KubeVirt health.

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
