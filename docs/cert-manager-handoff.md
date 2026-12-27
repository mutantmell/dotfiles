# One-way cert-manager adoption on Erebonia

**Do not switch directly from legacy to adoption.** The running legacy cluster keeps its k3s writers until guarded retirement. Git's pilot Kustomization lists only the pilot and
cannot apply anything from [the cert-manager directory](../kubernetes/clusters/erebonia/cert-manager).
After the [ownership transfer](design/cluster-ownership.md#ownership-rule),
Flux owns the Helm release and the step-ca ClusterIssuer. Basel keeps
step-ca and its signing keys. The Git issuer contains public CA certificates.
cert-manager owns registration, renewal and the generated account and TLS
Secrets. Keep keys and backup contents out of Git, logs and the Nix store.

## Disposable rehearsal

On an x86_64 Linux KVM machine, run these [VM tests](../tests/modules/cert-manager-adoption)
one at a time. They run separately from the parallel flake checks. Allow
4.5 GiB of guest RAM and room for boot images and a second virtual disk.

```sh
./scripts/agent-preflight.sh flux-bootstrap-guards cluster-dependencies
nix build --no-link -L .#cert-manager-fresh
nix build --no-link -L .#cert-manager-adoption
nix build --no-link -L .#cert-manager-in-place
```

The fresh VM starts with admission staged and no previous release. The
adoption VM starts with the legacy HelmChart and issuer. It uses the
[temporary guard](operations/retire-cert-manager.yaml) and
[disposable retirement checks](../tests/modules/cert-manager-adoption/retire.sh).
Both use the staged native roots and the same pinned chart and images.
The driver never talks to Erebonia. Do not run the test scripts on a host.

The in-place variant uses the same legacy backup and offline restore
fixture. After the backup it arms each next boot before activating its
closure in place. It checks boot ID, k3s service invocation and process,
and the running pilot Pod UID and container ID through renewal. It then
performs the deferred reboot and recovery checks. This exercises live k3s
and the handoff interlock. KubeVirt, guest scratch, systemd-boot and the
production backup mechanism require separate operator verification.

The VMs use GRUB specialisations, a local HTTPS Git server, the bundled
k3s pause image for the pilot, and a read-only HTTP mirror of the pinned
OCI manifest and original layers on an isolated network. A disposable
step-ca instance replaces Basel. The driver verifies ACME registration,
HTTP-01 through Traefik, issuance, client trust and forced renewal. It
compares the original account and serving keys inside the guest. The test
Certificate explicitly retains its key to make this comparison possible.

The adoption test interrupts the first OCI fetch, exercises Git loss,
checks an independent failing release and a failing cert-manager upgrade,
then recovers using Flux. A second failure exercises offline restore.
With k3s masked, the VM copies the full k3s directory, token, kubeconfig,
machine identity and test volume to a separate unmounted disk before
handoff. It later fences the failed state and verifies the original inputs
and identity before rebooting. A post-backup ConfigMap and volume write
are intentionally lost. This is a single-node SQLite rehearsal. The test
CA, original machine identity and Nix closures remain available.

Production still requires independent media, verified off-host backups,
boot menu checks, registry and signing trust, actual consumer tests and
operator approval. Record results per release. Rehearse again after any
change to the transfer procedure or inputs.

## Install on an empty cluster

Use the same staging and adoption generations described below, with neither
legacy input present. Only use this path on an intentionally empty cluster.
Stop on evidence of an earlier installation or a missing datastore. A new
installation cannot recover prior credentials. Verify bootstrap recovery,
the published revision, clean namespaces, available artifacts and access
to Basel. Verify admission in the staging generation before enabling the roots,
as described under [Gate the first Flux boot](#gate-the-first-flux-boot).

Flux creates the target namespace and installs revision 1, including CRDs.
Require the Helm startup API check to pass and the cert-manager root to become
Ready before the issuer reconciles. Verify both roots at the selected SHA,
the expected image IDs, issuer registration, account Secret, issuance,
renewal and client trust as below. Skip legacy retirement and baseline
identity comparisons. On failure use the suspension procedure and investigate
history before retrying. Never remove the release to force adoption.

## Before touching the live chart and issuer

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
  Check all five linux/amd64 digests in [release.yaml](../kubernetes/bases/cert-manager/release.yaml), including the solver
  and startup hook. Digest pins verify identity alone. Public registry access
  is required on cache loss until an approved mirror replaces it.
- Freeze writes and unrelated deployments. Verify a consistent off-host backup
  and restore procedure covering the datastore, matching server token, host
  configuration and identity, Helm storage, account and serving keys, independent
  volumes and retained release inputs. Agree on the recovery point and any
  lost writes. Use private backup storage. Neither a Nix generation nor Helm
  history replaces these backups.

## Review the permanent boundary

[Erebonia's Flux configuration](../hosts/erebonia/k3s/flux.nix) initially
selects only the pilot. The [host configuration](../hosts/erebonia/k3s/default.nix) delivers [native permissions and admission
policies](../kubernetes/bootstrap/erebonia/platform.yaml) and [two Flux
roots](../kubernetes/bootstrap/erebonia/roots.yaml) as separate AddOns.
Keep them outside all Flux inventories. Both roots use the pilot's pinned
GitRepository and wait for health with pruning disabled. The pilot retains
its Deployment-only grant.

Review the full rendered inventory with Kustomize and compare it to the
previous revision. Check every new release, target, chart digest and image
pin. Plan explicit retirement for protected resources. Dropping a manifest
leaves a live object behind. The automated inventory check for this first
platform and issuer pair lives in [flux-platform.py](../tests/lib/flux-platform.py).
Update it with any intentional inventory change.

```sh
kustomize build kubernetes/clusters/erebonia/cert-manager
kustomize build kubernetes/clusters/erebonia/issuers
```

The platform publisher applies HelmReleases and OCIRepositories in
`flux-platform`. New releases and initial destinations require administrative
review in Git. Helm impersonates `flux-platform:install-platform`, a shared
**cluster-admin** account for trusted platform software. Admission blocks
Pods in this namespace. HelmReleases must use the shared installer, a local
OCI reference, matching metadata and release names and one explicit target
and storage namespace. Admission denies retargeting and deletion. The
publisher can still choose an arbitrary chart. Treat anyone controlling
the publisher, Git inputs or chart contents as a cluster administrator.

Audit effective permissions before activation. Keep ordinary users and
workloads from creating workloads, minting tokens, impersonating accounts
or writing objects in `flux-platform`, `flux-system` and trusted targets.
Restrict cluster-wide Flux object creation and controller impersonation.
Review chart values, hooks and pins in Git and verify provenance separately.
Run `./scripts/agent-preflight.sh flux-bootstrap-guards`.

Neither publisher may create subordinate reconciliations or change roots.
The issuer root depends on `cert-manager` at the shared revision. The publisher waits for Helm health,
including the webhook. The separate issuer publisher can apply only
`ClusterIssuer/step-ca`. Check that CRDs are established, the webhook
serves requests and the issuer is Ready before releasing consumers.
The issuer root requires a Ready condition for the current generation.
Generic health can pass in the gap before the first status update.
For Basel rotations, set `spec.acme.caBundle` in [step-ca.yaml](../kubernetes/clusters/erebonia/issuers/step-ca.yaml)
to the base64 encoding of the public root PEM followed by the intermediate
PEM. Commit this with the public PKI inputs.

## Prepare two reviewed commits

Use the **final** staging and adoption pair identified in PR #396.
Earlier revisions in the branch lack the boot confirmation check.

Use two **published** commits in this order. Preserve both in the history
of upstream main. Do not squash them. Follow the [publication checks](design/fleet-delivery.md#selecting-a-commit)
and build each with a separate GC root from a clean checkout. Keep the
full SHAs as `STAGED_REV` and `ADOPTION_REV` and the matching resolved
system paths as `STAGED_SYSTEM` and `ADOPTION_SYSTEM`. Keep the staging
checkout available throughout the operation.

1. **Stage** removes both legacy inputs and the active chart pin, retains
   the pilot and delivers only the native platform boundary. The historical
   chart pin and frozen values remain available for the disposable fixture.
2. **Adopt** adds the `flux-platform-roots` AddOn. Its Kubernetes tree
   must match staging exactly. Do not use this generation to install a
   blank host or to upgrade directly from a pilot generation.

For each checkout run the dependency and bootstrap checks above, evaluate
`services.k3s.autoDeployCharts`, `services.k3s.manifests` and inspect the
generated `etc/tmpfiles.d/10-k3s.conf`. Neither system may recreate the
old chart, archive or issuer. Confirm `cat "$STAGED_SYSTEM/etc/flux-handoff"`
prints `stage` and the corresponding adoption file prints `adopt`.
Both generations set the systemd-boot configuration limit to one and
disable boot counting.

### Choose the activation path

The reboot path remains available. **A host reboot destroys a running
dev-machine instance and its ephemeral scratch disk.** Save work elsewhere
before either path. Keep the independent console and these instructions
outside the cluster. Stop if backup, restore or other maintenance requires
an outage that has not been approved.

For an in-place attempt, compare both target closures against the running
system before retirement. Verify the same kernel, k3s unit and restart
triggers, container runtime, KubeVirt, networking and guest inputs. Only
the expected tmpfiles changes and platform inputs may change. In particular
the k3s unit must be identical. Use the resolved system paths on Erebonia.

```bash
(
  set -euo pipefail
  for target in "${STAGED_SYSTEM:?}" "${ADOPTION_SYSTEM:?}"; do
    test /run/current-system/kernel -ef "$target/kernel"
    test /run/current-system/etc/systemd/system/k3s.service -ef "$target/etc/systemd/system/k3s.service"
    diff -u /run/current-system/etc/tmpfiles.d/10-k3s.conf "$target/etc/tmpfiles.d/10-k3s.conf" ||
      test "$?" -eq 1
  done
)
```

Record the host boot ID, k3s invocation and guest identity on Erebonia.
Use the actual VMI name and namespace. Repeat after staging, adoption and
renewal. Require unchanged values, a running VMI, working guest access
and the original workspace and scratch data. From the workstation keep a
`dev-machine ssh` session open, record the guest boot ID and verify a
unique nonsecret file in the workspace across each transition.

```sh
cat /proc/sys/kernel/random/boot_id
systemctl show k3s -p ActiveState -p InvocationID -p MainPID
k3s kubectl -n dev-machines get vmi "${VMI:?set dm-name}" -o json |
  jq -e 'select(.status.phase=="Running" and .metadata.deletionTimestamp==null)
    | [.metadata.uid,.status.nodeName,.status.activePods]'
```

### Arm staging only

The [temporary check](../hosts/erebonia/k3s/flux-handoff.sh) requires an
operator-created link to the exact target on each first transition.
It guards normal NixOS switches and boot menu updates. It cannot protect
against bypass flags, direct activation, old boot media or stale profiles.
Never set `NIXOS_NO_CHECK`. If a check fails, inspect the system profile
and boot menu before any further action. A rebuild can change the profile
before activation succeeds. Never leave a failed candidate selected.

From the clean **staging** checkout after approval, with automatic updates
disabled and all recovery inputs secured, run each command separately.
Stop on any failure. Keep the approval link until staging activation.
**Staging arms the next reboot immediately.** An interrupted cutover
requires inspection of the current boot, files and live writers before
resuming. Staging never publishes the roots.

```bash
(
  set -euo pipefail
  rev=$(git rev-parse HEAD)
  test "$rev" = "${STAGED_REV:?}"
  dirty=$(git status --porcelain)
  test -z "$dirty"
  ln -sT "${STAGED_SYSTEM:?}" /run/flux-handoff-approved
  nixos-rebuild boot --flake .#erebonia
  test /nix/var/nix/profiles/system -ef "$STAGED_SYSTEM"
)
```

- Check `systemctl list-timers --all`, `bootctl status`, `bootctl list`
  and `grep -H '^options ' /boot/loader/entries/nixos-*.conf`. Disable
  automatic updates and rollback. Exclude stale one-shot, fallback,
  custom and other profile entries. Require exactly one Erebonia entry
  selected by default with `init=` pointing at the reviewed system's
  `/init`. Check the system profile points at that same closure.
- Stop on any mismatch. Keep console supervision, repair the menu and
  check again. The limit applies per profile and leaves old profile
  links intact. Restrict manual switches and rollback access too.

## Retire the issuer manifest once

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
unlink "$issuer"
k3s kubectl -n kube-system delete addon/stepca-clusterissuer --cascade=orphan
```

Require absence of both old inputs and unchanged issuer UID, spec, Ready
condition and account identity now, after each boot and after Flux applies.
Stop if either input returns or if ownership is uncertain.

## Retire the k3s chart writer once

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

### Activate the armed staging system

After writer retirement, choose one method for the armed system.

- **Reboot** with the independent console. Require the running and booted
  systems to match the reviewed closure after startup.
- **In place** run the following against the armed closure. Inspect the
  dry run first and stop on unexpected operations, particularly any k3s,
  network, storage, VM or runtime restart. Tmpfiles reactivation delivers
  the manifests. Do not manually restart k3s to force publication.

For in-place activation define this Bash function once. Run each call
as a standalone command. Stop on any failure. The approval link must
still identify the reviewed phase and armed profile at each call.

```bash
activate_handoff() (
  set -euo pipefail
  case "$1" in
    stage) target=${STAGED_SYSTEM:?} ;;
    adopt) target=${ADOPTION_SYSTEM:?} ;;
    *) exit 1 ;;
  esac
  case "$2" in dry-activate|test) ;; *) exit 1 ;; esac
  test "$(<"$target/etc/flux-handoff")" = "$1"
  test "$target" -ef /nix/var/nix/profiles/system
  test "$target" -ef /run/flux-handoff-approved
  test "$target" -ef /run/flux-handoff-armed
  "$target/bin/switch-to-configuration" "$2"
  if [[ $2 == test ]]; then
    test /run/current-system -ef "$target"
    test "$target" -ef /nix/var/nix/profiles/system
    test "$target" -ef /run/flux-handoff-approved
    unlink /run/flux-handoff-armed
    unlink /run/flux-handoff-approved
  fi
)
```

For staging only, confirm the boot menu and default entry were verified
against the exact staging closure, then preview the changes. Never create
the armed link after a failed boot update. If the armed link exists from a
previous attempt, stop and inspect the profile, menu and running system.

```bash
ln -sT "${STAGED_SYSTEM:?}" /run/flux-handoff-armed && activate_handoff stage dry-activate
```

After a successful preview and manual review, activate staging.

```bash
activate_handoff stage test
```

Here `test` activates a closure already installed for boot. It does **not**
make this handoff reversible. The running system changes while
`/run/booted-system` remains the previous boot until the deferred reboot.
After either staging method verify the active closure, menu and profile, absence
of both legacy inputs in tmpfiles and on disk, no stale AddOn, binding,
Jobs or chart. For legacy migration only, require unchanged release
history, identity and health and keep the temporary guard active. Verify guest continuity on the in-place path.
If a switch fails or a guest changes, freeze the rollout. Inspect active
units, tmpfiles and actual writers before proceeding. Do not restore the
old profile or run old tmpfiles after retirement.

## Gate the first Flux boot

Before enabling either new root, compare installed policies, bindings and
roles with the staging YAML. Confirm that the API server has picked up
both policies. Require a successful server dry run of the proposed release
and an explicit denial by `publish-platform` when the installer changes.
Require `isolate-platform` to deny a Pod using the installer. Stop on
missing bindings, CEL warnings or denials from an unexpected policy.
Verify the pilot cannot publish HelmReleases and neither publisher can
write roots, sources in flux-system or admission policies.

```sh
k3s kubectl get validatingadmissionpolicy,validatingadmissionpolicybinding -o yaml
release=kubernetes/bases/cert-manager/release.yaml
publisher=system:serviceaccount:flux-system:publish-platform
k3s kubectl --as="$publisher" -n flux-platform create --dry-run=server -f "$release"
sed 's/serviceAccountName: install-platform/serviceAccountName: other/' "$release" |
  k3s kubectl --as="$publisher" -n flux-platform create --dry-run=server -f -
```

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

Only after those checks and explicit operator approval, arm the adoption
commit from its clean checkout. Stop on any command failure.

```bash
(
  set -euo pipefail
  rev=$(git rev-parse HEAD)
  test "$rev" = "${ADOPTION_REV:?}"
  dirty=$(git status --porcelain)
  test -z "$dirty"
  ln -sT "${ADOPTION_SYSTEM:?}" /run/flux-handoff-approved
  nixos-rebuild boot --flake .#erebonia
  test /nix/var/nix/profiles/system -ef "$ADOPTION_SYSTEM"
)
```

Repeat the menu and profile checks. An unexpected reboot can now publish
the roots. For the reboot path, reboot into the reviewed adoption closure and
verify both running and booted systems. For the in-place path, only after verifying the adoption boot entry,
use the [function above](#activate-the-armed-staging-system) to preview adoption.

```bash
ln -sT "${ADOPTION_SYSTEM:?}" /run/flux-handoff-armed && activate_handoff adopt dry-activate
```

Stop on errors or unexpected changes, including a restart of k3s,
networking, storage, VM or runtime services. Only after manual review
activate adoption and verify guest continuity.

```bash
activate_handoff adopt test
```

Verify the active closure, profile and boot menu. For an existing release,
keep the temporary guard active and verify both old writers remain absent.
Stop if the Git source, admission or writer state changes
unexpectedly.

## Adopt and verify

Confirm the expected running closure, current Ready conditions, selected
SHA for both roots, two cert-manager entries, one issuer entry and an upgrade in the **existing** Helm history (revision 1 for an empty installation).
Check the OCI artifact digest against the chart layer above. Compare
identities and runtime digests, run the consumer and renewal tests, then
force fresh reconciliation and repeat. Check admission status and verify
server dry runs of changing installer, release identity, target or storage
fail specifically under `publish-platform`. Verify a Pod using the privileged account
is still denied by `isolate-platform`. A suspend dry
run should succeed.

```sh
k3s kubectl -n flux-system get gitrepository/nixos kustomization/cert-manager kustomization/issuers -o yaml
k3s kubectl -n flux-platform get ocirepository,helmrelease -o yaml
k3s kubectl get validatingadmissionpolicy publish-platform isolate-platform -o yaml
helm history cert-manager -n cert-manager
k3s kubectl -n cert-manager get deployment,pods
k3s kubectl get clusterissuer/step-ca -o json |
  jq -e '.metadata.generation as $g | any(.status.conditions[];
    .type == "Ready" and .status == "True" and .observedGeneration == $g)'
```

For legacy adoption only, verify all stale boot paths and old inputs are
excluded. For an in-place cutover, recheck the VMI and scratch data and
keep the guard in place until a scheduled reboot window. Record the
pending reboot. Save the workspace off-host and arrange for guest
interruption before continuing. In the reboot window, repeat the checks
above, then remove the temporary guard with `k3s kubectl delete -f docs/operations/retire-cert-manager.yaml`.
Reboot into the same chart-free generation. Repeat the absence checks,
Git recovery, reconciliation and identity tests. Require operator acceptance
before lifting the freeze. No policy now prevents an administrator from
reintroducing the old writer.

## Recovery

Treat the first accepted Flux generation as the oldest routine rollback
target. Keep staging and all pre-adoption generations offline for
disaster recovery only. Never use blind `--rollback`. Raise the boot limit
only as compatible generations accumulate. Check every staged menu, even
after profile cleanup. Retain old OCI names and chart and image bytes.
Review grants, CRD compatibility and data before every update and rollback.
Budget ten history entries including failed attempts. Pruning is disabled.
Audit obsolete sources separately.

Stop on overlap, failed history, unexpected identity drift or failed
probes. Freeze writes. Suspend the issuer root and then cert-manager publishing.
If a root is missing or ownership is uncertain, stop and use the independent
restore procedure below.

```sh
k3s kubectl -n flux-system patch kustomization issuers --type=merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-system patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-platform get helmrelease/cert-manager
```

If the HelmRelease exists, suspend it immediately. Use
[Flux's field manager](https://fluxcd.io/flux/components/kustomize/kustomizations/)
for this patch. The Git manifest must omit `spec.suspend`. In rehearsal,
reapplying Git removed the default kubectl patch and started an upgrade
before the operator could verify the release.

```sh
k3s kubectl -n flux-platform patch helmrelease cert-manager \
  --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":true}}'
```

Only an explicit `NotFound` for the named HelmRelease during first publication
allows the missing-release path below. Verify the namespace and CRD exist.
An authorization error, timeout or disappearance of a previously published
release requires investigation. Never delete a release or restore the k3s
writer as routine rollback.

Suspension does not cancel active operations. Wait for them to finish and
recheck release existence. If it appeared in flight, suspend it and follow
the existing-release path. Select a compatible Flux-owned generation.
Verify all suspension flags or confirmed absence after every AddOn or host
change. Verify the running closure and set `RECOVERY_REV` to the full SHA
of that reviewed generation. Compare live admission policies, named issuer
permissions and issuer health settings with that generation. Keep the Git
source active. Require these common checks to print `true` and exit zero.
Stop on any unreviewed change to the cert-manager inventory.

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
  k3s kubectl -n flux-system get kustomization/issuers -o json | jq -e '.spec.suspend == true'
  k3s kubectl -n flux-system get kustomization/cert-manager -o json | jq -e '.spec.suspend == true'
)
```

### First publication failed before creating the HelmRelease

Confirm the publisher never created the release. Verify unchanged Helm
history, storage and identities for adoption, or no previous installation
for a fresh cluster. Confirm no old writer, active Job or pending Helm
operation. Repeat the [admission checks](#gate-the-first-flux-boot) and
verify the selected chart, images and rendered release. Recheck that
both roots remain suspended and the HelmRelease is still absent. If any
evidence is missing, stop for independent restore.

Resuming publication can start installation or upgrade immediately. With
operator approval, resume only the cert-manager root using the command below.
Verify the cert-manager root is Ready at the recovery SHA, the chart digest
and image IDs match, and Helm history shows the expected install or upgrade.
If any check fails, freeze again and reassess the now-existing release.
On success proceed directly to [issuer recovery](#resume-the-issuer).

```sh
k3s kubectl -n flux-system patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":false}}'
```

### Existing HelmRelease

Require the suspension check to print `true` and exit zero.

```bash
set -o pipefail
k3s kubectl -n flux-platform get helmrelease/cert-manager -o json | jq -e '.spec.suspend == true'
```

Resume only the publisher. Require a fresh reconciliation attempt at
the recovery SHA. Confirm the HelmRelease still has `spec.suspend: true`,
its live spec matches the intended release and the OCI artifact is Ready
at the reviewed digest. Stop on any mismatch. The publisher waits for
release health, so it may remain unready until Helm resumes.

```sh
k3s kubectl -n flux-system patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":false}}'
k3s kubectl -n flux-system get kustomization/cert-manager -o yaml
k3s kubectl -n flux-platform get helmrelease,ocirepository -o yaml
```

Only after those checks, resume Helm. For a failed install or upgrade,
inspect conditions, events and Helm history first. Resolve the cause and
obtain approval before attempting the action again. Stop on a pending
operation or uncertain release ownership.

```sh
k3s kubectl -n flux-platform patch helmrelease cert-manager \
  --field-manager=flux-client-side-apply --type=merge -p '{"spec":{"suspend":false}}'
```

Install and upgrade both allow zero automatic remediation retries.
Resuming alone may leave an unchanged release at `RetriesExceeded`.
If a retry is still needed and the unchanged action is safe and approved,
[reset the failure counts](https://fluxcd.io/flux/components/helm/helmreleases/#resetting-remediation-retries)
once with a new, matching token. Do not force an upgrade or reinstall.

```sh
token=$(cat /proc/sys/kernel/random/uuid)
k3s kubectl -n flux-platform annotate --overwrite helmrelease/cert-manager \
  --field-manager=flux-client-side-apply \
  "reconcile.fluxcd.io/requestedAt=$token" "reconcile.fluxcd.io/resetAt=$token"
```

Wait for both `status.lastHandledResetAt` and `status.lastHandledReconcileAt`
to equal that token. Stop on another failure.

After Helm reports Ready for the current generation, the publisher may
still show the previous health failure until its next interval. Ask the
cert-manager root to recheck the recovered release. This does not reset
Helm's failure counters.

```sh
k3s kubectl -n flux-system annotate --overwrite kustomization/cert-manager \
  "reconcile.fluxcd.io/requestedAt=$(cat /proc/sys/kernel/random/uuid)"
```

Before continuing, verify current Ready conditions, the publisher's
applied SHA, Helm history, resource identities and image IDs.

### Resume the issuer

After the cert-manager root is healthy at the recovery SHA, verify the
issuer declaration before resuming the dependent root. For adoption, also
check that the original account key and issuer identity are intact.

```sh
k3s kubectl -n flux-system patch kustomization issuers --type=merge -p '{"spec":{"suspend":false}}'
```

Require it to reach the recovery SHA. Repeat issuer, identity and consumer checks.

### Independent restore

If ownership is uncertain, isolate the cluster and stop both writers. Use an approved
independent restore. A pre-transfer restore loses subsequent cluster-wide
writes.

1. Boot matching offline media with `systemd.mask=k3s.service` and verify
   k3s is masked and stopped. Restore the host identity, server token,
   datastore, complete `/persist/k3s` and independent volumes together.
2. Check the recovery closure and verify `/var/lib/rancher/k3s` resolves
   to `/persist/k3s`. Match manifest and archive symlinks to the backup.
   A pre-transfer restore needs the original chart and issuer without platform inputs.
   A post-transfer restore needs the platform inputs without either old input.
   Stop on missing or mixed inputs.
3. With approval boot the matching generation without the mask. Verify a
   single owner and history. Wait for a live webhook response before renewal
   (for example, `cmctl check api --wait=3m`). Restored Ready conditions can
   predate this boot. Verify identity, issuance, renewal and consumers before
   reopening access.
