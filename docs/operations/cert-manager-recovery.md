# Recover a cert-manager handoff

Stop the rollout, freeze writes and identify the running closure, default
boot entry, active writers, Helm history and failed resource. **Do not
delete the release or boot a generation that recreates the k3s writers.**

- **Before Flux publishes** inspect legacy manifests, AddOns, Jobs and the
  temporary guard. Keep the roots skip marker in place until both old
  writers are gone. If retirement was interrupted, verify the exact state
  before resuming the [retirement procedure](cert-manager-retirement.md).
  Do not replay destructive steps.
- **Under Flux** fix the cause in Git, review the diff, publish a compatible
  generation and verify convergence. Keep the shared Flux source active.
  Use the first accepted Flux generation as the oldest routine rollback
  target. Check CRDs, grants, history, retained artifacts and data first.
- **Uncertain ownership or damaged state** isolate the cluster and assess
  [independent restore](#independent-restore). Losing subsequent writes
  affects the whole cluster.

## Pause a failed adoption

If the release is unhealthy or identity changes, suspend the dependent
issuer first, then the publisher. Check that both roots exist.

```sh
k3s kubectl -n flux-system patch kustomization issuers --type=merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-system patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-platform get helmrelease/cert-manager
```

If present, suspend Helm immediately. Use the [Flux field manager](https://fluxcd.io/flux/components/kustomize/kustomizations/)
and keep `spec.suspend` out of Git so publication cannot undo this pause.

```sh
k3s kubectl -n flux-platform patch helmrelease cert-manager \
  --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":true}}'
```

Suspension allows in-flight operations to finish. Recheck the release
afterward and pause it if it appeared. Stop on pending operations,
authorization errors or unexpected disappearance. Only an explicit
`NotFound` during first publication with namespace and CRD present
qualifies for the missing-release case below.

## Resume in dependency order

After correcting the cause, verify the reviewed recovery closure, live
admission, issuer permissions, inventory, chart and image pins. Confirm
all pauses after each host or AddOn change. Require `OCIRepository/nixos`
to select and fetch the reviewed configuration digest, with a current Ready condition.
Both roots must still be suspended.

```sh
k3s kubectl -n flux-system get ocirepository/nixos kustomization/cert-manager kustomization/issuers -o yaml
```

**1. Publisher.** For a missing release verify unchanged legacy history,
storage and identities (or a clean installation), no old writer, active
Job or pending Helm action. Verify admission and absence again. Resuming
may immediately start installation or upgrade. For an existing release,
first verify its live `spec.suspend` is true. With approval resume publication.

```sh
k3s kubectl -n flux-system patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":false}}'
k3s kubectl -n flux-system get kustomization/cert-manager -o yaml
k3s kubectl -n flux-platform get helmrelease,ocirepository -o yaml
```

**2. Helm.** Require a fresh publication attempt at the recovery configuration digest,
the intended live release spec and the expected Ready OCI digest. If
publication created a new release, wait for health. For a previously
suspended release confirm suspension persisted, inspect conditions,
events and history and resume only after approval.

```sh
k3s kubectl -n flux-platform patch helmrelease cert-manager \
  --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":false}}'
```

Retries are zero. Only for an unchanged, safe and approved action still
at `RetriesExceeded`, [reset failure counts](https://fluxcd.io/flux/components/helm/helmreleases/#resetting-remediation-retries)
once. Never force an upgrade or reinstall.

```sh
token=$(cat /proc/sys/kernel/random/uuid)
k3s kubectl -n flux-platform annotate --overwrite helmrelease/cert-manager \
  --field-manager=flux-client-side-apply \
  "reconcile.fluxcd.io/requestedAt=$token" "reconcile.fluxcd.io/resetAt=$token"
```

Require both `status.lastHandledResetAt` and `status.lastHandledReconcileAt`
to match the token after a reset. Stop on another failure. Once Helm is
Ready for the current generation, refresh stale publisher health if needed.

```sh
k3s kubectl -n flux-system annotate --overwrite kustomization/cert-manager \
  "reconcile.fluxcd.io/requestedAt=$(cat /proc/sys/kernel/random/uuid)"
```

**3. Issuer.** Require the cert-manager root Ready at the recovery configuration digest.
Check history, image IDs, issuer declaration and original account identity
before resuming the dependent root.

```sh
k3s kubectl -n flux-system patch kustomization issuers --type=merge -p '{"spec":{"suspend":false}}'
```

Repeat [acceptance](cert-manager-checks.md#acceptance) at the recovery configuration digest.

## Independent restore

Agree on the recovery point and lost writes before restoration. Fence both
writers and obtain operator approval.

1. Boot matching offline media with `systemd.mask=k3s.service`. Verify
   k3s is masked and stopped. Restore host identity, server token,
   datastore, complete `/persist/k3s` and independent volumes together.
2. Verify `/var/lib/rancher/k3s` resolves to `/persist/k3s`. Match the
   recovery closure, manifests and archive links to the backup. A legacy
   checkpoint needs the old chart and issuer without platform roots.
   An adopted checkpoint needs the Flux inputs without either legacy
   writer. Stop on missing or mixed state.
3. Boot the matching generation without the mask. Verify ownership and
   history. Require a live webhook response (`cmctl check api --wait=3m`)
   before renewal. Restored Ready conditions can predate this boot.
   Verify identity, issuance, renewal and consumers before reopening access.
