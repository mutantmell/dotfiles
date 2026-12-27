# One-way cert-manager adoption on Erebonia

**Default owner is k3s.** Git's pilot Kustomization lists only the pilot and
cannot apply anything from [the platform directory](../kubernetes/clusters/erebonia/platform).
The handoff is for an existing healthy cert-manager v1.20.2 release. It does
not install onto an empty cluster. Keep the step-ca ClusterIssuer with k3s.
cert-manager continues to own issuance, renewal and generated Secrets.

## Before touching the live chart

Obtain operator approval, complete [the Git recovery gate](https://forgejo.internal/mutantmell-net/dotfiles/issues/366)
and arrange a maintenance window with independent console access. Follow
[the publication checks](design/fleet-delivery.md#selecting-a-commit) for each
reviewed generation. Build from clean published commits. Keep both source
history and verified chart/image bytes available without a new CI build.

- Confirm the namespace, release name and Helm storage are all `cert-manager`.
  Check `helm history cert-manager -n cert-manager`, current values, hooks,
  field managers and all six CRDs. Stop on pending or failed revisions, active
  installer jobs, controller errors, competing writers, unexpected resources
  or consumers needed for boot or recovery. Confirm `flux-platform`,
  the new reconciliation names, RBAC and admission policy names are unused.
- Inventory Certificates, webhooks, consumers and ACME dependencies. Exercise
  issuance and renewal through a reviewed test name and verify the serving
  chain from a client. Record nonsecret baseline UIDs, workload image IDs,
  issuer status, certificate revisions and identities for comparison.
- Verify Quay access from source-controller and the node. The OCI manifest
  in `chart.yaml` selects a Helm content layer of SHA256
  `d2a50bd44a09d838c2576a8f3dfca1524597c7393cf8d82ab3ec8a465b9eeb79`,
  identical to the Jetstack chart in the Nix pin. The first layer is
  provenance. Verify signatures and trust according to deployment policy.
  Compare rendered objects, hooks and values against the installed release.
  Check all five linux/amd64 digests in `release.yaml`, including the solver
  and startup hook. Digest pins verify identity alone. Public registry access
  is required on cache loss until an approved mirror replaces it.
- Freeze writes and unrelated deployments. Verify a consistent off-host backup
  and restore procedure covering the datastore, matching server token, host
  configuration and identity, Helm storage, account and serving keys, independent
  volumes and retained release inputs. Agree on the recovery point and any
  lost writes. Use private backup storage. Neither a Nix generation nor Helm
  history replaces these backups.

## Review the permanent boundary

[The host module](../hosts/erebonia/k3s/platform.nix) is deliberately
absent from Erebonia's imports. When enabled, [the shared publisher](../kubernetes/platform.nix)
reads the same generation-pinned GitRepository as the pilot, applies
HelmRelease and OCIRepository objects in `flux-platform` and waits without
pruning. The pilot retains its Deployment-only grant. Use one publisher per
trust boundary. Add a [Git base](../kubernetes/bases/cert-manager) and
reference it from the cluster's platform directory for each reviewed
release. Use distinct release names across boundaries. The release and
HelmRelease names must match. Set both target and storage to the same
explicit namespace and keep it unchanged across upgrades.

Review [installer grants](../hosts/erebonia/k3s/cert-manager-flux.nix)
separately. Helm impersonates `install-cert-manager`. It can read and
modify credentials in cert-manager, bind and escalate named roles and
change named webhooks and CRDs. These rights can confer cluster control.
Treat every publisher, installer and Git input in the boundary as privileged.
Admission enforces local OCI references, installer naming, release identity
and a deletion block. It does not attest artifacts, constrain values or
prevent misuse of these rights. Review digest and image changes in Git,
run `./scripts/agent-preflight.sh flux-bootstrap-guards` and verify the
rendered chart and supply chain independently. A digest alone cannot
authenticate a publisher. Keep credentials out of this namespace and Git.

## Prepare two reviewed commits

1. In a staging commit, remove only the cert-manager inputs from
   [active charts](../hosts/erebonia/k3s/active-charts.nix) and the
   [chart declaration](../hosts/erebonia/k3s/cert-manager.nix). Keep the
   issuer, Git base, cluster path and historical pin in the registry.
   The [pin check](../tests/lib/test-pins.nix) exercises only active
   charts. Run the `cluster-dependencies` check at both revisions. Leave platform delivery disabled.
2. In the adoption commit import `./platform.nix` from
   [Erebonia k3s](../hosts/erebonia/k3s/default.nix). Change no Git
   delivery inputs. Evaluate both systems, inspect chart sets, generated
   manifests and tmpfiles. Neither may recreate the old YAML or archive.

Set `boot.loader.systemd-boot.configurationLimit = 1;` and disable boot
counting in both commits. Before retirement stage only the first commit
using `nixos-rebuild boot --flake .#erebonia`. **Staging arms the next
reboot immediately.** Keep independent rescue media and offline copies
of old closures. Verify the menu before each reboot.

- Check `systemctl list-timers --all`, `bootctl status`, `bootctl list`
  and `grep -H '^options ' /boot/loader/entries/nixos-*.conf`. Disable
  automatic updates and rollback. Exclude stale one-shot, fallback,
  custom and other profile entries. Require exactly one Erebonia entry
  selected by default with `init=` pointing at the reviewed system's
  `/init`. Check the system profile points at that same closure.
- Stop on any mismatch. Keep console supervision, repair the menu and
  check again. The limit applies per profile and leaves old profile
  links intact. Restrict manual switches and rollback access too.

## Retire the k3s writer once

This procedure deliberately bypasses the k3s uninstall finalizer. It is
version-specific and differs from the retained-chart rehearsal in
[#382](https://forgejo.internal/mutantmell-net/dotfiles/issues/382).
Require live approval for this exact operation and rehearse on an isolated
copy first. Do not let automated deployment run any part of it. During
the freeze inspect the original objects and record their UIDs. Stop if
another writer could act, either Job is active, an uninstall Job exists,
or anything differs from the expected inventory.

```sh
ks() { k3s kubectl -n kube-system "$@"; }
hc=helmcharts.helm.cattle.io
manifest=/var/lib/rancher/k3s/server/manifests/cert-manager.yaml
archive=/var/lib/rancher/k3s/server/static/charts/cert-manager.tgz
ks get addon/cert-manager "$hc/cert-manager" -o yaml
ks get job,pod,sa,helmchartconfigs.helm.cattle.io
k3s kubectl get clusterrolebinding helm-kube-system-cert-manager -o yaml
readlink "$manifest"
readlink "$archive"
```

Verify both symlinks against the active closure. Record the resolved
manifest path as `ORIGINAL`. Verify the chart has no deletion timestamp
and its only finalizer is `wrangler.cattle.io/on-helm-chart-remove`.
Record the resolved archive target as `ORIGINAL_ARCHIVE`. After the backup,
unlink only the manifest and quiesce the chart. Leave the archive available
while the old controller could still retry.
Create the [temporary guard](operations/retire-cert-manager.yaml) directly,
outside the manifest directory. Stop on any command failure.

```sh
unlink "$manifest"
ks patch "$hc" cert-manager --type=merge \
  -p '{"metadata":{"annotations":{"helmcharts.helm.cattle.io/unmanaged":"true"}},"spec":{"failurePolicy":"abort"}}'
k3s kubectl create -f docs/operations/retire-cert-manager.yaml
k3s kubectl get validatingadmissionpolicy hold-cert-manager -o yaml
```

Require observed generation and no type warnings. Verify unchanged UID,
unmanaged annotation, abort policy and no pending deletion. If present,
archive evidence for the completed, successful, inactive installer Job,
then delete just that Job with foreground propagation. Require no related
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
or disappearance. Use the UID recorded **before** quiescing as
`CHART_UID`. Run in Bash. Never remove other finalizers, clear the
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

Boot the staged generation under guard. Verify the reviewed closure,
no cert-manager chart inputs on disk or in tmpfiles, no stale AddOn,
binding, Jobs or chart and unchanged release history, identity and health.

## Gate the first Flux boot

Flux can publish from the previous Git artifact before fetching the new
SHA. In the clean adoption checkout, compare the **entire** Kubernetes
tree against `STAGED_REV`, the clean published staging SHA. Verify the
running closure against its recorded `STAGED_SYSTEM`. Inspect both trees
for only reviewed local resources, no substitutions, remote bases or
symlinks, and unchanged source filters. Freeze the source until adoption.
Require exit zero and `true`.

```bash
(
  set -euo pipefail
  staged=${STAGED_REV:?set the reviewed staged commit}
  test /run/current-system -ef "${STAGED_SYSTEM:?set the reviewed staged closure}"
  dirty=$(git status --porcelain)
  test -z "$dirty"
  child=kubernetes
  test "$(git rev-parse --verify "$staged^{commit}")" = "$staged"
  tree=$(git rev-parse --verify "$staged:$child")
  test "$tree" = "$(git rev-parse --verify "HEAD:$child")"
  git diff --exit-code "$staged" HEAD -- ':(glob)**/.sourceignore' ':(glob)**/.gitattributes'
  k3s kubectl -n flux-system get gitrepository/nixos -o json |
    jq -e --arg rev "$staged" '
      .spec.url == "https://forgejo.internal/mutantmell-net/dotfiles.git" and
      .spec.ref == {commit: $rev} and (.spec.suspend != true) and
      .status.artifact.revision == ("sha1:" + $rev) and
      (.metadata.generation as $g | any(.status.conditions[];
        .type == "Ready" and .status == "True" and .observedGeneration == $g))'
)
```

Stage the adoption commit with the same boot command and repeat the menu
and profile checks above. Reboot only after all checks pass.

## Adopt and verify

Confirm the expected running closure, current Ready conditions, selected
SHA, two inventory entries and an upgrade in the **existing** Helm history.
Check the OCI artifact digest against the chart layer above. Compare
identities and runtime digests, run the consumer and renewal tests, then
force fresh reconciliation and repeat. Check admission status and verify
server dry runs of changing installer, release identity, target or storage
fail specifically under `publish-platform`. A suspend dry run should succeed.

```sh
k3s kubectl -n flux-system get gitrepository/nixos kustomization/platform -o yaml
k3s kubectl -n flux-platform get ocirepository,helmrelease -o yaml
k3s kubectl get validatingadmissionpolicy publish-platform -o yaml
helm history cert-manager -n cert-manager
k3s kubectl -n cert-manager get deployment,pods
k3s kubectl get clusterissuer/step-ca
```

After verifying all stale boot paths and old inputs are excluded, remove
the temporary guard with `k3s kubectl delete -f docs/operations/retire-cert-manager.yaml`.
Reboot into the same chart-free generation. Repeat the absence checks,
Git recovery, reconciliation and identity tests. Require operator acceptance
before lifting the freeze. No policy now prevents an administrator from
reintroducing the old writer.

## Recovery

Treat the first accepted Flux generation as the oldest routine rollback
target. Keep generation 96, staging and all older inputs offline for
disaster recovery only. Never use blind `--rollback`. Raise the boot limit
only as compatible generations accumulate. Check every staged menu, even
after profile cleanup. Retain old OCI names and chart and image bytes.
Review grants, CRD compatibility and data before every update and rollback.
Budget ten history entries including failed attempts. Pruning is disabled.
Audit obsolete sources separately.

Stop on overlap, failed history, unexpected identity drift or failed
probes. Freeze writes. Suspend publishing first, then the HelmRelease
if present. Suspension does not cancel work in progress. Wait for active
operations to finish and verify both suspension flags after every AddOn
or host change.

Use [Flux's field manager](https://fluxcd.io/flux/components/kustomize/kustomizations/)
for the HelmRelease patch. The Git manifest must omit `spec.suspend`.
In rehearsal, reapplying Git removed the default kubectl patch and
started an upgrade before the operator could verify the release.

```sh
k3s kubectl -n flux-system patch kustomization platform --type=merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-platform patch helmrelease cert-manager \
  --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":true}}'
```

Never delete the HelmRelease or re-enable the old chart as rollback.
Select a compatible Flux-owned generation while both resources stay
suspended. Verify the running closure and set `RECOVERY_REV` to the full
SHA of that reviewed generation. Keep the Git source active. Before
resuming the publisher, require the following check to print `true` and
exit zero. Stop on a stale artifact, a failed check or any other change
to the shared platform inventory that has not been reviewed.

```bash
(
  set -euo pipefail
  k3s kubectl -n flux-system get gitrepository/nixos -o json |
    jq -e --arg rev "${RECOVERY_REV:?}" '
      .spec.url == "https://forgejo.internal/mutantmell-net/dotfiles.git" and
      .spec.ref == {commit: $rev} and (.spec.suspend != true) and
      .status.artifact.revision == ("sha1:" + $rev) and
      (.metadata.generation as $g | any(.status.conditions[];
        .type == "Ready" and .status == "True" and .observedGeneration == $g))'
  k3s kubectl -n flux-system get kustomization/platform -o json | jq -e '.spec.suspend == true'
  k3s kubectl -n flux-platform get helmrelease/cert-manager -o json | jq -e '.spec.suspend == true'
)
```

Resume only the publisher. Require a fresh reconciliation attempt at
the recovery SHA. Confirm the HelmRelease still has `spec.suspend: true`,
its live spec matches the intended release and the OCI artifact is Ready
at the reviewed digest. Stop on any mismatch. The publisher waits for
release health, so it may remain unready until Helm resumes.

```sh
k3s kubectl -n flux-system patch kustomization platform --type=merge -p '{"spec":{"suspend":false}}'
k3s kubectl -n flux-system get kustomization/platform -o yaml
k3s kubectl -n flux-platform get helmrelease,ocirepository -o yaml
```

Only after those checks, resume Helm. Verify current Ready conditions,
the publisher's applied SHA, Helm history, resource identities and renewal.

```sh
k3s kubectl -n flux-platform patch helmrelease cert-manager \
  --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":false}}'
```

If ownership is uncertain, isolate the cluster and stop both writers. Use an approved
independent restore. A pre-transfer restore loses subsequent cluster-wide
writes.

1. Boot matching offline media with `systemd.mask=k3s.service` and verify
   k3s is masked and stopped. Restore the host identity, server token,
   datastore, complete `/persist/k3s` and independent volumes together.
2. Check the recovery closure and verify `/var/lib/rancher/k3s` resolves
   to `/persist/k3s`. Match manifest and archive symlinks to the backup.
   A pre-transfer restore needs the original chart without platform inputs.
   A post-transfer restore needs the platform inputs without that chart.
   Stop on missing or mixed inputs.
3. With approval boot the matching generation without the mask. Verify a
   single owner, history, identity, issuance, renewal and consumers before
   reopening access.
