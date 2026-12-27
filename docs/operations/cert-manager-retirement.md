# Retire the k3s cert-manager writers

The [combined command](../cert-manager-handoff.md#apply) already performs this step.
Use the standalone command only during [manual retirement](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/ea0d253704146281d918749e7d59419fa821eb74/docs/cert-manager-handoff.md#3-retire-the-two-k3s-writers-once),
after selecting the staging boot entry. This procedure bypasses the k3s
uninstall finalizer. Require approval for this exact version and operation.
Keep k3s running.

## Standalone retirement only

From the reviewed repository on the workstation, run
`./scripts/retire-cert-manager.sh erebonia` for a read-only cluster check or
append `--apply` for the one-time retirement. A bare hostname uses root
over SSH. You can also pass `root@alias`. The host must already have the
clean staging checkout (`e28feccb`) at `/etc/nixos` or the runbook’s
staging worktree. The command creates no checkout and switches no generation.

Before applying, confirm no other controllers or custom resources depend
on the legacy AddOns. Preflight checks both manifest checksums and the
complete inventory of their declared kinds across the cluster. It cannot
discover arbitrary references from unrelated kinds. The live HelmChart
must match the original spec with only the observed k3s defaults
(`driver: secret` and `failurePolicy: reinstall`). Stop on any override.
The worker verifies the completed installer Job against the HelmChart UID
and rechecks the Job UID immediately before deleting it under the guard.

The [launcher](../../scripts/retire-cert-manager.sh) verifies the remote
host and selected system profile. It cannot verify firmware boot selection,
backups or maintenance approval. It sends the [rehearsed worker](../../scripts/lib/retire-cert-manager.sh)
over SSH, verifies its checksum and runs it with tools from staging’s
locked nixpkgs. It uses the guard and public issuer from staging. Keep
SSH connected. After success go directly to [activate staging](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/ea0d253704146281d918749e7d59419fa821eb74/docs/cert-manager-handoff.md#4-activate-staging-in-place).

## Inspection and interrupted retirement

The remaining sections document the individual operations. **Do not repeat
them after a successful command.** On failure or SSH interruption, check
for an active worker, inspect live resources and [assess recovery](cert-manager-recovery.md).
The command refuses partially retired inputs. If manual continuation is
approved, use Bash in the staging checkout and run only the remaining
operations, stopping on any error except the specified admission denials.

## Retire the issuer manifest

During the freeze, after verifying backups and the staged boot menu,
record the issuer and AddOn UIDs, compare the live ACME specification
with the Git declaration, and verify the account Secret name and UID.
Use a private in-place comparison to confirm the same key bytes throughout.
Stop on pending deletion, foreign ownership, unexpected finalizers or
additional resources in the AddOn. Confirm the link points into the
original closure and the AddOn source matches that path.

```sh
issuer=/var/lib/rancher/k3s/server/manifests/stepca-clusterissuer.yaml
readlink "$issuer"
k3s kubectl -n kube-system get addon/stepca-clusterissuer -o yaml
k3s kubectl get clusterissuer/step-ca -o yaml
k3s kubectl -n cert-manager get secret/step-ca-acme-account-key -o jsonpath='{.metadata.uid}'
```

Unlink only the verified manifest. Retire the matching AddOn with orphan
propagation. Never use k3s `--disable` or delete the issuer or Secret.
Do not reactivate the old generation or run its tmpfiles during the gap.

```sh
test -L "$issuer" && unlink "$issuer"
k3s kubectl -n kube-system delete addon/stepca-clusterissuer --cascade=orphan
```

Require absence of both old inputs and unchanged issuer UID, spec, Ready
condition and account identity now, after each boot and after Flux applies.
Stop if either input returns or if ownership is uncertain.

## Retire the k3s chart writer once

Compare the original objects with the [rehearsed sequence](../../scripts/lib/retire-cert-manager.sh).
Stop on a competing writer, HelmChartConfig, active installer, uninstall
Job or any unexpected inventory. Save the binding and AddOn UIDs.

```sh
ks() { k3s kubectl -n kube-system "$@"; }
hc=helmcharts.helm.cattle.io
manifest=/var/lib/rancher/k3s/server/manifests/cert-manager.yaml
archive=/var/lib/rancher/k3s/server/static/charts/cert-manager.tgz
ks get addon/cert-manager "$hc/cert-manager" -o yaml
ks get job,pod,sa,helmchartconfigs.helm.cattle.io
k3s kubectl get clusterrolebinding helm-kube-system-cert-manager -o yaml
ORIGINAL=$(readlink -e "$manifest")
ORIGINAL_ARCHIVE=$(readlink -e "$archive")
CHART_UID=$(ks get "$hc" cert-manager -o jsonpath='{.metadata.uid}')
printf '%s\n' "$ORIGINAL" "$ORIGINAL_ARCHIVE" "$CHART_UID"
```

Verify both symlinks against the active closure and the recorded UID
against the live chart. Verify the chart has no deletion timestamp
and its only finalizer is `wrangler.cattle.io/on-helm-chart-remove`.
After the backup, unlink only the manifest and quiesce the chart. Leave the archive available
while the old controller could still retry.
Create the [temporary guard](retire-cert-manager.yaml) directly,
outside the manifest directory. Stop on any command failure.

```sh
test -L "$manifest" && test "$manifest" -ef "${ORIGINAL:?}" && unlink "$manifest"
ks patch "$hc" cert-manager --type=merge \
  -p '{"metadata":{"annotations":{"helmcharts.helm.cattle.io/unmanaged":"true"}},"spec":{"failurePolicy":"abort"}}'
k3s kubectl create -f docs/operations/retire-cert-manager.yaml
k3s kubectl get validatingadmissionpolicy hold-cert-manager -o yaml
```

Require observed generation and no type warnings. Verify unchanged UID,
unmanaged annotation, abort policy and no pending deletion. If present,
archive evidence for the completed, successful, inactive installer Job,
then run `ks delete job/helm-install-cert-manager --cascade=foreground`. Require no related
Jobs or Pods. Each server dry run below must fail specifically with
`cert-manager migration guard`.

```sh
ks annotate "$hc" cert-manager helmcharts.helm.cattle.io/unmanaged- --dry-run=server
ks create job helm-install-cert-manager --image=invalid --dry-run=server
ks create job helm-delete-cert-manager --image=invalid --dry-run=server
```

Recheck release health, history and writer inactivity. With the guard in
place, request deletion using `ks delete "$hc" cert-manager --wait=false`.
Require the same unmanaged object to remain terminating with only the
expected finalizer. Stop on any Job, policy failure, unexpected change
or disappearance. Use the original `CHART_UID` from above. Never remove other finalizers, clear the
annotation or retry a failed precondition blindly.

```bash
(
  set -euo pipefail
  patch=$(ks get "$hc" cert-manager -o json | jq -ec --arg uid "${CHART_UID:?}" '
    select(.metadata.uid==$uid and .metadata.deletionTimestamp!=null
      and .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]=="true"
      and .spec.failurePolicy=="abort"
      and .metadata.finalizers==["wrangler.cattle.io/on-helm-chart-remove"]) |
    [{op:"test",path:"/metadata/uid",value:$uid},
     {op:"test",path:"/metadata/resourceVersion",value:.metadata.resourceVersion},
     {op:"test",path:"/metadata/finalizers/0",value:.metadata.finalizers[0]},
     {op:"remove",path:"/metadata/finalizers/0"}]')
  ks patch "$hc" cert-manager --type=json -p "$patch"
)
```

Wait for garbage collection. Verify the chart, Jobs, `helm-cert-manager`
account and generated configuration have gone. Require
`ks create -f "$ORIGINAL" --dry-run=server` to fail with the guard message.
Audit and remove the two residual objects only after comparing their UIDs
and ownership against the original inventory. The binding must grant
cluster-admin solely to `kube-system:helm-cert-manager` with
`objectset.rio.cattle.io/owner-name=cert-manager`. Verify the AddOn
points to the retired manifest and has no other dependents.

```sh
k3s kubectl delete clusterrolebinding helm-kube-system-cert-manager
ks delete addons.k3s.cattle.io cert-manager
helm history cert-manager -n cert-manager
```

Only after confirming both residual objects are gone and the original
release remains deployed, remove the unchanged archive link. Stop if its
target has changed.

```sh
test -L "$archive" && test "$(readlink -f "$archive")" = "${ORIGINAL_ARCHIVE:?}" && unlink "$archive"
```

Leave the guard installed. Return to [activate staging](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/ea0d253704146281d918749e7d59419fa821eb74/docs/cert-manager-handoff.md#4-activate-staging-in-place).
