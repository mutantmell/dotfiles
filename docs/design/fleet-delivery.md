# Deployment from a NixOS generation

Erebonia runs the [NixOS-managed Flux Operator bootstrap](cluster-ownership.md).
Erebonia enables the [Git root](../../kubernetes/bootstrap/erebonia/pilot-root.yaml) for one
stateless pilot. [Erebonia integration](https://forgejo.internal/mutantmell-net/dotfiles/issues/366),
[Calvard bootstrap](https://forgejo.internal/mutantmell-net/dotfiles/issues/256)
and individual [workload transfers](https://forgejo.internal/mutantmell-net/dotfiles/issues/207)
still need separate qualification. Existing host owners stay in place.

Follow the [ownership rule](cluster-ownership.md#ownership-rule) when adding a
platform dependency. The generation selects one Git commit. Flux installs and
upgrades adopted add-ons from pins in that commit. Keep privileged platform
delivery separate from the pilot and review changes to both inventories
before activating a shared source update. See the [cert-manager procedure](../cert-manager-handoff.md)
for the first handoff, its recovery floor and artifact checks.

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
supplies a k3s manifest with a GitRepository and Kustomization, both
named `nixos` in `flux-system`. The source selects only `spec.ref.commit`.
The root points to `./kubernetes/clusters/erebonia` at that commit. Use a
distinct path on Calvard. Leave FluxInstance sync unset.
Keep the roots, bootstrap, CA certificate and authorization outside the
pruning inventory they enable. k3s installs the manifest as Flux CRDs become
available. Flux polls independently of host activation.

The [shared Git module](../../modules/flux/git.nix) produces a List with
the GitRepository and public CA Secret. The host [bundles](../../hosts/erebonia/k3s/flux-root.nix)
these with the [pilot root and permissions](../../kubernetes/bootstrap/erebonia/pilot-root.yaml)
under the existing `flux-root.yaml` AddOn. The [pilot namespace and isolation
policy](../../kubernetes/bootstrap/erebonia/pilot.yaml) stay in `flux-pilot.yaml`.
Preserve these names and inventories to avoid competing k3s owners.
The cert-manager and issuer roots share a separate `flux-platform-roots` AddOn
and use the pilot’s source after adoption. Check every consumer before suspending or retiring
the source.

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

For development, run the quick checks from a working tree. Commit changes
on the topic branch before running full preflight. The Erebonia system
and `host-eval-erebonia` require a clean Git checkout with a revision.
A local commit suffices for evaluation. Publish it before deployment.

Keep the commit reachable for every supported rollback generation, even
after a history rewrite or repository restore. A Nix GC root retains the
SHA and bootstrap artifacts. Forgejo must retain Git history. A missing
commit must leave the source degraded. Never substitute a branch tip.
Unrelated dotfiles changes can advance the selected SHA on the next host rebuild.

## Prerequisites for enabling a root

- Confirm anonymous HTTPS reads of the public dotfiles repository from
  the cluster network. NixOS supplies only the public internal CA certificate
  in the `nixos-git-ca` Secret referenced by the GitRepository. Flux receives
  no Forgejo account or token. Keep certificate verification enabled. If
  access fails, check repository visibility, DNS and CA trust before rollout.
- Prepare an isolated workload namespace with appropriate admission and
  runtime restrictions. Review the root's target namespace, inventory and
  role bindings before enabling `services.flux.git.enable` on the host. The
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

## Erebonia pilot

**Before the first activation**, review the [pilot directory](../../kubernetes/clusters/erebonia)
at the published SHA. The same generation creates the restricted
`flux-pilot` namespace, ingress and egress default-deny policy, scoped
permissions and Git root. Reconciliation can start as soon as the
dependencies are ready. Check for collisions on Erebonia before switching.
Both commands must succeed and print nothing. Investigate any existing
objects before proceeding.

```sh
k3s kubectl get namespace flux-pilot --ignore-not-found -o name
k3s kubectl -n flux-system get serviceaccount/nixos secret/nixos-git-ca \
  gitrepository/nixos kustomization/nixos --ignore-not-found -o name
```

With operator approval, run this temporary probe from the reviewed clean
checkout on Erebonia after the publication checks above. It asks the actual
source controller to fetch the selected commit. No Kustomization consumes
the probe. Use a fresh name and clean up only objects created by this run.

```sh
(
  set -eu
  probe="git-probe-$$"
  pilot_kubectl() { k3s kubectl -n flux-system "$@"; }
  pilot_kubectl create secret generic "$probe" --from-file=ca.crt=lib/common/data/pki/root_ca.crt
  trap 'pilot_kubectl delete secret "$probe"' EXIT
  pilot_kubectl create -f - <<EOF
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: $probe
spec:
  interval: 1m
  url: https://forgejo.internal/mutantmell-net/dotfiles.git
  ref:
    commit: ${rev:?run the publication checks first}
  secretRef:
    name: $probe
EOF
  trap 'pilot_kubectl delete gitrepository "$probe" && pilot_kubectl delete secret "$probe"' EXIT
  pilot_kubectl wait --for=condition=Ready "gitrepository/$probe" --timeout=3m
  pilot_kubectl get "gitrepository/$probe" -o json | jq -e --arg rev "$rev" \
    '.status.artifact.revision | endswith($rev)'
)
```

Verify the runtime image from the same checkout. The pilot uses the
Linux amd64 manifest of `registry.k8s.io/pause` 3.10.1. This is a public
registry dependency. Confirm the operator accepts its provenance and
availability for each retained generation. A digest alone checks identity.
Use HTTPS to check fresh bytes independently of the runtime cache.
Check the node runtime and approved image policy separately. A successful
CRI pull may reuse cached bytes. Never evict shared sandbox images on a
live node.

```sh
image=$(awk '$1 == "image:" {print $2}' kubernetes/clusters/erebonia/pilot.yaml)
(
  set -eu
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cd "$tmp"
  fetch_pilot_object() {
    curl -qfsSL --proto '=https' "https://registry.k8s.io/v2/pause/$1/$2" -o "$1"
    echo "${2#sha256:}  $1" | sha256sum -c -
  }
  fetch_pilot_object manifests "${image##*@}"
  jq -er '.config.digest, .layers[].digest' manifests >digests
  while read -r digest; do fetch_pilot_object blobs "$digest"; done <digests
)
k3s crictl pull "$image"
```

**Activate only after operator approval and successful checks.** Switch
to the exact reviewed generation. Verify the source and root as described
below. Check the restricted namespace label, network policy, grants and
workload after reconciliation. The root inventory should contain only
`flux-pilot_git-pilot_apps_Deployment`. Compare the running image ID with
the reviewed digest. Investigate unexpected resources or grants before
continuing.

```sh
k3s kubectl get namespace flux-pilot --show-labels
k3s kubectl -n flux-pilot get networkpolicy/default-deny -o yaml
k3s kubectl -n flux-pilot get all,secret,serviceaccount,rolebinding,pvc
k3s kubectl -n flux-pilot rollout status deployment/git-pilot --timeout=3m
k3s kubectl -n flux-pilot get pods -l app=git-pilot \
  -o 'custom-columns=NAME:.metadata.name,IMAGE:.status.containerStatuses[0].imageID'
```

Keep the first enabled generation for a rollback rehearsal from another
enabled generation. Returning to a generation that predates Git
requires the root retirement procedure below. Existing add-ons retain their owners.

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

1. While still on the enabled generation, suspend the pilot Kustomization.
   Suspend the source only if all its consumers are being retired. Record
   the inventory, running image IDs and resource UIDs. Agree on the next
   owner of each workload and preserve its data.
2. To retain workloads, set [`spec.deletionPolicy: Orphan`](https://fluxcd.io/flux/components/kustomize/kustomizations/#deletion-policy)
   on the pilot Kustomization **before changing the AddOn inventory**.
   Verify both suspension and orphaning on the live root. Keep the
   `flux-pilot` namespace and isolation policy in place while it has users.
3. If other consumers use the source, keep Git enabled and deliver
   `config.services.flux.git.source` alone under the same `flux-root` AddOn.
   Verify that the shared GitRepository and CA Secret remain available.
   Otherwise switch to the generation without the root. Check for a stale
   `/var/lib/rancher/k3s/server/manifests/flux-root.yaml` link and remove it
   only after confirming that NixOS no longer supplies it.
   Disabling Git also stops supplying `flux-pilot.yaml`. Transfer the namespace
   and NetworkPolicy to their next owner first if workloads remain. Check that
   link separately for stale inputs. Never delete a namespace to retire a root.
4. Verify k3s no longer reapplies the pilot root. If it still exists, recheck
   suspension and the intended deletion policy before removing it. Confirm
   retained workload UIDs and health before handing over reconciliation.
   Remove unused scoped RBAC, GitRepository and CA Secret only after checking
   for remaining consumers. Recheck ownership after reboot.

## Disposable Git proof

Run `nix build -L --no-link .#flux-generation` on x86_64 Linux with KVM.
The [VM](../../tests/modules/flux-generation.nix) boots a GRUB disk and
uses the [shared bootstrap archives](../../lib/common/cluster/flux-images.nix).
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
