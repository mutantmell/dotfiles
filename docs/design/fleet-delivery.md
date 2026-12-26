# Deployment from a NixOS generation

Erebonia runs the [NixOS-managed Flux Operator bootstrap](cluster-ownership.md).
The [Git root](../../modules/flux-git/default.nix) is opt-in. Only the
disposable VM enables it. [Erebonia integration](https://forgejo.internal/mutantmell-net/dotfiles/issues/366),
[Calvard bootstrap](https://forgejo.internal/mutantmell-net/dotfiles/issues/256)
and individual [workload transfers](https://forgejo.internal/mutantmell-net/dotfiles/issues/207)
still need separate qualification. Existing host owners stay in place.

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
full dotfiles `self.rev` from the flake that builds the system. Once enabled,
NixOS supplies a k3s manifest with a GitRepository and Kustomization, both
named `nixos` in `flux-system`. The source selects only `spec.ref.commit`.
The root points to `./kubernetes/clusters/erebonia` at that commit. Use a
distinct path on Calvard. Leave FluxInstance sync unset.
Keep the roots, bootstrap, CA certificate and authorization outside the
pruning inventory they enable. k3s installs the manifest as Flux CRDs become
available. Flux polls independently of host activation.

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
git cat-file -e "$rev:kubernetes/clusters/erebonia"
```

The path check applies once a workload directory exists. Keep the commit
reachable for every supported rollback generation, even after a history
rewrite or repository restore. A Nix GC root retains the SHA and bootstrap
artifacts. Forgejo must retain Git history. A missing commit must leave the source
degraded. Never substitute a branch tip. Unrelated dotfiles changes can
advance the selected SHA on the next host rebuild.

## Prerequisites for enabling a root

- Confirm anonymous HTTPS reads of the public dotfiles repository from
  the cluster network. NixOS supplies only the public internal CA certificate
  in the `nixos-git-ca` Secret referenced by the GitRepository. Flux receives
  no Forgejo account or token. Keep certificate verification enabled. If
  access fails, check repository visibility, DNS and CA trust before rollout.
- Prepare an isolated workload namespace with appropriate admission and
  runtime restrictions. Set `services.flux-git.targetNamespace` and enable
  `services.flux-git.enable` only after reviewing its inventory. The
  `flux-system:nixos` service account can manage Deployments and inspect
  ReplicaSets and Pods for health in that namespace. Deployments allow
  running code and mounting namespace resources.
  Keep sensitive Secrets and privileged accounts out of reach. Future
  resource types need a separate least-privilege ownership review.
- Pin every workload image by approved digest. Verify image availability
  before selecting a commit. Keep host-built images and their consumers
  under the current owner until their exact runtime references and recovery
  are qualified. Pin charts and any future child sources independently.
  Reject unresolved substitutions. A Git pin alone cannot constrain mutable
  dependencies or guarantee image availability.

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
k3s kubectl -n flux-system get kustomization/nixos -o yaml
```

Compare the selected SHA with `spec.ref.commit`, `status.artifact.revision`
and `status.lastAppliedRevision`. Check current Ready conditions, inventory,
rollout and Pod image IDs. If stale, inspect the k3s AddOn, namespace, CRDs,
CA chain, anonymous read access and commit retention. Repair the
failed dependency and observe the next retry. Keep private values out of logs.

For maintenance, suspend the Kustomization before changing desired state.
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

1. While still on the enabled generation, suspend the Kustomization and
   then the source. Record the inventory, running image IDs and resource
   UIDs. Agree on the next owner of each workload and preserve its data.
2. Switch to the generation without the root. Check for a stale
   `/var/lib/rancher/k3s/server/manifests/flux-root.yaml` link and remove it
   only after confirming that NixOS no longer supplies it. Verify that
   the live root remains suspended and k3s no longer reapplies it.
3. To retain workloads, explicitly set `spec.deletionPolicy: Orphan` on
   the live Kustomization and verify the setting before removing the root.
   Confirm workload UIDs and health before handing over reconciliation.
   Remove the unused GitRepository, CA Secret and scoped RBAC after
   checking for remaining consumers. Recheck ownership after reboot.

## Disposable Git proof

Run `nix build -L --no-link .#flux-generation` on x86_64 Linux with KVM.
The [VM](../../tests/modules/flux-generation.nix) boots a GRUB disk and
uses the [shared bootstrap archives](../../kubernetes/flux-images.nix).
It serves A, B and a deliberately broken commit over anonymous HTTPS. Their manifests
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
