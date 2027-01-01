# Switch Erebonia from Git and image preloads to local OCI

For an OCI-based installation still running Kyverno, follow the
[staged admission migration](native-build-admission.md) before selecting
a generation that removes it.

This procedure starts from a cluster already using the Flux infrastructure
root and the separate CI image publisher. Finish any legacy AddOn transfers
with their matching checkout first. A fresh installation skips retirement
of old objects. Review [the qualification evidence](https://forgejo.internal/mutantmell-net/dotfiles/issues/429)
and agree on the availability tradeoff before deploying.

## Prepare

1. Build and retain the complete reviewed Erebonia and Saint-Arkh generations
   and their working predecessors. Preserve the original worker disk and the
   old Forgejo commit for a rollback across the Git boundary. Verify access
   to the [recovery inputs](#recovery-without-scheduled-datastore-snapshots)
   and independent console. Keep CI out of the recovery path. Take a
   separate checkpoint if the change requires in-place datastore rollback.
2. Check free space for both closures, Skopeo staging, compressed layers,
   unpacked snapshots and the replacement worker disk. Verify the new source
   digest and all six image references against the built outputs. Record
   the reviewed commit and digest alongside the generation for audit. Review
   the rendered infrastructure, publisher grants and workload manifests.
   Check that the source contains only intended Kubernetes trees with
   encrypted workload Secrets. Keep private keys outside the store.
3. Pause normal scheduling on **both** agents. Let jobs finish. Record the
   current VM and VMI UIDs, running images, applied revisions and existing
   publisher grants. Keep unrelated changes frozen through verification.
4. Before activating anything, run the following on Erebonia from the
   reviewed checkout with administrative access.

   ```bash
   bash hosts/erebonia/k3s/retire-manifests.sh --check
   ```

   Stop if this fails. Inspect and resolve the unexpected entry with its
   owner before switching. The k3s startup guard refuses to start with a
   regular file or an unknown symlink at either retired path. It accepts
   direct store links ending in `-ci-inputs.json` for the earlier publisher
   or `-runtimeclasses-manifest-runtimeclasses` for the old RuntimeClasses,
   including dangling links after garbage collection. Follow the
   [RuntimeClass handoff](../design/fleet-delivery.md#enabling-pruning-on-an-existing-cluster)
   for that ownership change. Absent paths are safe on reactivation.

## CI availability during generation switches

Only the active generation serves its digests. A cached workload can restart
during a stalled update, but a cold replacement can receive a 404 until
reconciliation catches up or the old generation is restored. Do not evict
old images as part of a switch. A retained Nix generation enables rollback
without keeping both registries online.

Let running jobs finish before a planned switch. Jobs already using cached
images can continue, but a job that starts during the switch may fail if
containerd needs to pull a retired digest. CI tolerates this temporary
failure while Flux and Saint-Arkh catch up.

Once the [rollout checks](#switch-and-check) confirm that the CI roots,
agents, clone plugin and admission policy agree on the active release,
start a fresh run with current image references. It should succeed. If it
still fails to pull an image, compare the requested digest with the served
images and admission allowlist before retrying.

Previously compiled jobs can request retired digests. Start a fresh
[Kubernetes workspace pipeline](../../.woodpecker/k8s-workspace-smoke.yml)
after switching both systems so Woodpecker resolves the checkout and build
references from the active server environment. Older commits with literal
image pins still require their matching registry generation.

## Switch and check

Activate the reviewed host and matching Saint-Arkh configuration under the
drain. Check the coordinator's effective clone plugin against the new
admission allowlist. Confirm the previous image import service is inactive
and the old manifest link is absent before retiring any cluster objects.
The first switch can restart k3s. Allow the API and controllers to recover.

Run on Erebonia with administrative access.

```bash
(
  set -euo pipefail
  systemctl is-active nginx.service
  systemctl is-active k3s.service
  test "$(systemctl show -p ActiveState --value woodpecker-ci-import-images.service)" = inactive
  old=/var/lib/rancher/k3s/server/manifests/flux-ci-inputs.yaml
  test ! -e "$old"
  test ! -L "$old"
  k3s kubectl -n flux-system get ocirepository/nixos -o yaml
  k3s kubectl -n flux-system get kustomizations -o custom-columns='NAME:.metadata.name,SOURCE:.spec.sourceRef.kind,REF:.spec.sourceRef.name,APPLIED:.status.lastAppliedRevision'
  k3s kubectl -n woodpecker-system rollout status deployment/woodpecker-agent
  k3s kubectl -n woodpecker-ci-workers get vm,vmi
  bash scripts/check-woodpecker-admission.sh
)
```

Stop on any failure. The old publisher was a oneshot, so also confirm the
current generation no longer installs or schedules that service.

Compare the selected OCI manifest digest with the source's
`spec.ref.digest`, artifact revision and each managed child's applied
revision. Require current observed generations and Ready conditions.
Check the source reference on every parent and child, including the CI
roots. A Ready parent alone only confirms publication. Check source-controller
logs and the registry TLS service if the source fails. Never print private
keys or the client Secret.

Check the VM template's containerDisk image before replacing the drained
worker. Follow the [VMI replacement procedure](../ci-handoff.md#later-rotations).
Confirm a new VMI UID, the matching disk digest and agent registration.
Run one controlled manual pipeline on the selected commit. Require both
the [Kubernetes workspace checks](../design/cluster-ownership.md#woodpecker-build-limits)
and KVM-backed checks to pass. Check tenant health and a normal external
registry pull. Recheck after a planned boot. Record timings, storage and
observed digests before accepting the deployment.

## Retire the previous writer

Keep the old objects through convergence. Inspect their owners and all
remaining consumers before removal. In particular, deleting the old k3s
AddOn can cascade to its resources. Leave the shared infrastructure root,
publisher ServiceAccounts, workload grants and controller permissions intact.

```bash
k3s kubectl -n kube-system get addon/flux-ci-inputs -o yaml
k3s kubectl -n flux-system get gitrepository,configmap,role,rolebinding
k3s kubectl get kustomizations.kustomize.toolkit.fluxcd.io -A -o yaml
```

After acceptance retire the inactive CI AddOn and review any leftover
GitRepository objects named `nixos` or `ci-<revision>`, the matching
`ci-<revision>` ConfigMaps, `ci-selection` and the `nixos-git-ca` Secret.
Remove only confirmed unused objects. In `flux-system`, retire the obsolete
ConfigMap read Roles and RoleBindings for `publish-build-policies`,
`publish-woodpecker-agent` and `publish-woodpecker-worker` after verifying
their rules and subjects. Preserve the identically named grants in workload
namespaces and cluster-scoped grants. Check for recreation before resuming CI.

## Recovery

Keep both lanes drained on failure. The registry reuses its keys across
live switches. If the CNI gateway changes or the runtime keys and certificates
are incomplete or inconsistent, boot the intended generation to regenerate
the identities together. Check `static-oci-pki.service`, `flux-oci-tls.service`
and controller readiness before continuing. Avoid deleting individual live
keys or copying them into the store.

Repair TLS, routing or the selected closure first. If necessary restore
both matching generations, verify the source and all applied revisions
again, then replace the drained VMI if its disk differs. A rollback to the
former publisher needs Forgejo, the old image import and CI selector.
Verify the old Git source, ConfigMap grants
and references before retiring any new OCI resources. Never run both
publishers against the same roots or delete a pruning root to force recovery.
A host rollback does not restore mutable cluster or application data.

## Recovery without scheduled datastore snapshots

Erebonia keeps the live cluster at `/persist/k3s` across reboots and
switches. If the host is lost, use the [host deployment procedure](../deployment.md)
and [off-site Passage keys](../secrets.md) to recover the host and Flux
identities. Restore the existing cluster decryption key before reconciling
encrypted workloads. Rebuild from the reviewed flake and Git inputs, allow
Flux to reconcile, then verify access, certificate issuance, networking,
KubeVirt and both CI backends. Full reconstruction from an empty datastore
still needs an independent rehearsal.

Reconstruction loses undeclared objects, generated credentials, object
identities and history. Each service with durable data must back it up to
Liberl or other independent storage and test restoration, including any
keys needed to read it. Recreating a volume claim does not recover its
contents. VM scratch disks and build workspaces are disposable.

A NixOS rollback cannot reverse database migrations. Follow the
[CRD migration procedure](../design/cluster-ownership.md#changing-flux-versions-across-a-removed-api) for changes that
need a specific SQLite checkpoint and matching token.

### Preserve node registration on the first switch

Before the first live switch on Erebonia, copy the existing password as
root. The bind mount will hide the original. Leave it in place so the
current generation can still restart k3s before the switch or on rollback.

```bash
src=/etc/rancher/node/password
dest=/persist/etc/rancher/node
mountpoint -q /persist &&
  test -s "$src" &&
  install -d -m 0700 "$dest" &&
  test ! -e "$dest/password" &&
  install -m 0600 "$src" "$dest/password" &&
  cmp -s "$src" "$dest/password" && echo 'Password copy verified'
```

Proceed only after verification. If the destination already exists, check
that it is root-owned, mode 0600, and matches the nonempty original with
`cmp -s`. Investigate any mismatch before switching. Keep the first switch
separate from a root reset. A fresh cluster needs no manual copy.

After the switch, verify the mount and registration without displaying credentials.

```bash
findmnt --mountpoint /etc/rancher/node
test /etc/rancher/node/password -ef /persist/etc/rancher/node/password
k3s kubectl get node erebonia
k3s kubectl get events -A --field-selector reason=NodePasswordValidationFailed
```

Repeat after the next planned boot. Check for a Ready node and investigate
any new password validation failures even if the node is Ready.

### Verify retirement of the old timer

After the normal switch, run on Erebonia as root.

```bash
systemctl show k3s-datastore-snapshot.{timer,service} -p Id -p LoadState -p ActiveState
systemctl is-active k3s.service
readlink -f /var/lib/rancher/k3s
k3s kubectl get kustomizations -A
btrfs subvolume list / | awk '/\.k3s-snapshots\//'
```

Both retired units should be unloaded and inactive. Check that k3s is
active, its data path resolves to `/persist/k3s`, and Flux converges.
The old job also handled expiry. Existing read-only subvolumes under
`/persist/.k3s-snapshots` remain indefinitely and can retain deleted images.
Keep them root-only because they contain cluster secrets. Review their
disposition separately. Switching does not delete them or reclaim their
space. Reactivating an older generation can resume capture and pruning.
