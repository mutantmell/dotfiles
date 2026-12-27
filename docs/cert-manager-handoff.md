# One-way cert-manager adoption on Erebonia

**Default owner is k3s.** Git's pilot Kustomization lists only the pilot and
cannot apply anything from [the child directory](../kubernetes/clusters/erebonia/cert-manager).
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
  or consumers needed for boot or recovery. Confirm `flux-cert-manager`,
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

## Hold the existing writer

Build a reviewed generation setting `erebonia.certManagerOwner = "held";`
in [the Erebonia k3s configuration](../hosts/erebonia/k3s/default.nix), at the
same level as `services.k3s`. Do not activate it yet. Prepare a separate
reviewed `"flux"` generation for after the hold. Neither a direct switch to
Flux nor sequential filenames in the k3s manifest directory provide ordering.
Always complete and verify the hold first.

On the authorized host, confirm the HelmChart has the expected UID and
finalizer, no deletion timestamp and no unfinished job. Record the AddOn and
source path. Check the old link points to that generation's chart. Stop on any
mismatch. Removing the input alone leaves an active writer. Deleting the
HelmChart can uninstall the release.

```sh
k3s kubectl -n kube-system get addon/cert-manager helmcharts.helm.cattle.io/cert-manager -o yaml
k3s kubectl -n kube-system get jobs
readlink /var/lib/rancher/k3s/server/manifests/cert-manager.yaml
```

After the verified backup and freeze, unlink only that confirmed symlink
and patch the retained HelmChart **before** installing the hold policy.
The policy freezes its spec. Do not delete the AddOn, HelmChart or finalizer.

```sh
unlink /var/lib/rancher/k3s/server/manifests/cert-manager.yaml
k3s kubectl -n kube-system patch helmcharts.helm.cattle.io cert-manager --type=merge \
  -p '{"metadata":{"annotations":{"helmcharts.helm.cattle.io/unmanaged":"true"}},"spec":{"failurePolicy":"abort"}}'
```

Verify the same UID, `unmanaged=true`, `failurePolicy=abort`, preserved
`wrangler.cattle.io/on-helm-chart-remove` and no pending deletion. Stop
on any change in release history, activity or health. Activate the held
generation. It omits the old chart and keeps three admission policies
and bindings in the NixOS-managed `cert-manager-hold` AddOn. Confirm
all three policies have observed their current generation with no type warnings.

```sh
k3s kubectl get validatingadmissionpolicy,validatingadmissionpolicybinding
k3s kubectl get validatingadmissionpolicy hold-cert-manager adopt-cert-manager pin-cert-manager-chart -o yaml
k3s kubectl -n kube-system get addon/cert-manager-hold
```

Require each of these **server dry runs** to fail specifically with
`cert-manager held by Flux`. A missing object or unrelated denial is not a pass.

```sh
k3s kubectl -n kube-system delete helmcharts.helm.cattle.io cert-manager --dry-run=server
k3s kubectl -n kube-system annotate helmcharts.helm.cattle.io cert-manager \
  helmcharts.helm.cattle.io/unmanaged- --dry-run=server
```

If a completed `helm-install-cert-manager` Job remains, verify it succeeded
and archive the evidence before deleting just that completed Job. Check
server dry runs of `k3s kubectl -n kube-system create job NAME --image=invalid --dry-run=server`
for both `helm-install-cert-manager` and `helm-delete-cert-manager` yield
the same denial. Verify neither Job returns and the old release is still
deployed before proceeding.

## Review access before boot

Review the grants in [the host module](../hosts/erebonia/k3s/cert-manager-flux.nix).
The isolated publisher applies HelmRelease and OCIRepository only in
`flux-cert-manager`. The installer can access all Secrets in `cert-manager`
for Helm storage, change named RBAC including bind/escalate, and change
named CRDs and admission webhooks. Admission pins OCI name, URL, manifest
digest and exact Helm layer selection, rejecting alternate refs, insecure
transport and credential overrides. It does not constrain arbitrary Helm
values or post-render patches. Treat the publisher, installer, Git inputs and
policy changes as cluster-privileged. Keep Helm grants away from the
pilot account. Approval includes retaining the inert
chart and all three admission policies through upgrades and disaster recovery.
They guard specific resources and Job names. Administrators can bypass them.

## Gate the first Flux boot

The child can reconcile the held Git artifact before source-controller
fetches the new SHA. Review the three regular YAML files in **both**
commits. Require identical trees, no remote bases, substitutions or
symlinks, and unchanged source filters. Freeze other updates to the shared
source. From the clean held checkout on Erebonia after activation, record
`HELD_REV=$(git rev-parse HEAD)` and
`HELD_SYSTEM=$(nix eval --raw .#nixosConfigurations.erebonia.config.system.build.toplevel.outPath)`.
In the clean published first Flux checkout, run the following Bash check.
Require exit zero and `true`. On failure stop, repair or stage another
reviewed hold and repeat. Do not rely on checking the SHA after adoption.

```bash
(
  set -euo pipefail
  held=${HELD_REV:?set the reviewed held commit}
  test /run/current-system -ef "${HELD_SYSTEM:?set the reviewed held closure}"
  dirty=$(git status --porcelain)
  test -z "$dirty"
  child=kubernetes/clusters/erebonia/cert-manager
  test "$(git rev-parse --verify "$held^{commit}")" = "$held"
  tree=$(git rev-parse --verify "$held:$child")
  test "$tree" = "$(git rev-parse --verify "HEAD:$child")"
  test "$(git ls-tree HEAD:"$child" | awk '{print $1,$4}')" = \
    "$(printf '%s\n' "100644 chart.yaml" "100644 kustomization.yaml" "100644 release.yaml")"
  git diff --exit-code "$held" HEAD -- ':(glob)**/.sourceignore' ':(glob)**/.gitattributes'
  k3s kubectl -n flux-system get gitrepository/nixos -o json |
    jq -e --arg rev "$held" '
      .spec.url == "https://forgejo.internal/mutantmell-net/dotfiles.git" and
      .spec.ref == {commit: $rev} and (.spec.suspend != true) and
      .status.artifact.revision == ("sha1:" + $rev) and
      (.metadata.generation as $g | any(.status.conditions[];
        .type == "Ready" and .status == "True" and .observedGeneration == $g))'
)
```

**Staging arms the next reboot immediately.** With the write freeze and independent
rescue media in place, use the first Flux commit with
`boot.loader.systemd-boot.configurationLimit = 1;` and boot counting off.
Verify the expected owner, generation limit and boot counting values
(`flux`, `1`, `false`). Confirm no active automatic upgrade or rollback
service, pending EFI override or competing deployment. Preserve the
matching old closures separately. Erebonia's weekly `nh-clean` can expire
old generations.

```sh
nix eval --raw .#nixosConfigurations.erebonia.config.erebonia.certManagerOwner
nix eval --json .#nixosConfigurations.erebonia.config.boot.loader.systemd-boot.configurationLimit
nix eval --json .#nixosConfigurations.erebonia.config.boot.loader.systemd-boot.bootCounting.enable
systemctl list-timers --all
bootctl status
bootctl list
```

With approval run `nixos-rebuild boot --flake .#erebonia`. Before
rebooting, require the held system still running and the system profile
pointing at the reviewed new closure. Check `bootctl status`, `bootctl list`
and `grep -H '^options ' /boot/loader/entries/nixos-*.conf`. Require
exactly one Erebonia entry with `init=` matching that new closure's
`/init`, selected by default, no stale one-shot or fallback entry, and
no pre-transfer generation available to boot. On mismatch keep the host
running under console supervision, repair the staged boot menu and
repeat all checks. The limit applies per profile and does not remove
other profiles, custom entries or old system profile links.

```sh
test /run/current-system -ef "$HELD_SYSTEM"
test /nix/var/nix/profiles/system -ef "$(nix eval --raw .#nixosConfigurations.erebonia.config.system.build.toplevel.outPath)"
```

## Adopt and verify

After all gates pass, reboot into the staged Flux generation. Verify
`/run/current-system` matches the reviewed Flux closure. The new
Kustomization uses the same pinned source as the pilot. It publishes only
the OCIRepository and HelmRelease, with pruning off. Wait for **current**
Ready conditions, matching applied SHA and an upgrade in the original
release history. Kubernetes readiness alone missed a failed revision in
[the reversal experiment](https://forgejo.internal/mutantmell-net/dotfiles/issues/381).

```sh
k3s kubectl -n flux-system get gitrepository/nixos kustomization/cert-manager -o yaml
k3s kubectl -n flux-cert-manager get ocirepository,helmrelease -o yaml
helm history cert-manager -n cert-manager
k3s kubectl -n cert-manager get deployment,pods
k3s kubectl get clusterissuer/step-ca
```

Confirm the OCI artifact digest equals the Jetstack archive hash above.
Helm can append the OCI manifest digest prefix to the chart version.
Compare UIDs, CRDs, keys, hook and runtime images to the baseline and
reviewed pins. Repeat the consumer test, issuance and renewal. Verify
the hold, no competing jobs, identities, Git recovery and Helm history
again after reboot. Admission can temporarily reject HelmRelease writes
while the API server discovers the HelmChart CRD. Wait for fresh successful
reconciliation. Never bypass a denial. Confirm a server dry-run suspend succeeds while
changing the chart reference or installer fails specifically with the
`adopt-cert-manager` policy. Also require the OCI URL patch to fail specifically with
`pin-cert-manager-chart`. Require both access checks to report `no`.

```sh
k3s kubectl -n flux-cert-manager patch helmrelease cert-manager --dry-run=server \
  --type merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-cert-manager patch helmrelease cert-manager --dry-run=server \
  --type merge -p '{"spec":{"serviceAccountName":"default"}}'
k3s kubectl -n flux-cert-manager patch ocirepository cert-manager-v1-20-2 --dry-run=server \
  --type merge -p '{"spec":{"url":"oci://example.invalid/other"}}'
k3s kubectl -n flux-cert-manager auth can-i create helmreleases.helm.toolkit.fluxcd.io \
  --as=system:serviceaccount:flux-system:nixos
k3s kubectl -n cert-manager auth can-i get secrets \
  --as=system:serviceaccount:flux-system:publish-cert-manager
```

Record operator acceptance before resuming writes.

## Recovery

Preserve the first accepted Flux-owned generation as the oldest routine
rollback target. Exclude all prior generations including 96 and the hold
from automatic rollback, boot selections and normal operations. Never use
blind `--rollback`. Raise the boot limit only as compatible generations
accumulate. Check every staged menu before reboot, including after profile
cleanup. Never restore an unlimited menu while old profiles remain. Keep
pre-handoff inputs offline for coordinated disaster recovery only.
Rollback to a compatible Flux-owned selection retains the hold. Select
only compatible schemas and persistent data. Budget ten Helm history
entries including failed attempts. Before changing chart versions, prepare an
intermediate generation with both reviewed names allowed by
`adopt-cert-manager`, both complete name/URL/digest/layer tuples allowed
by `pin-cert-manager-chart` (OR the two tuples, never mix fields), and
all required scoped grants. Keep the old
release selected until you verify admission. Retain that compatible
generation as the rollback target. In the next generation select the new
versioned OCIRepository name and its image pins. Rehearse the reverse
selection while both names remain allowed. Preserve old bytes and both
names throughout the rollback window. Audit old sources separately
because pruning is off.

Stop on overlap, failed history, unexpected UID/key drift or failed probes.
Keep the old chart held. Freeze writes. Suspend publishing first, then
suspend the HelmRelease if present and verify both conditions before repair.

```sh
k3s kubectl -n flux-system patch kustomization cert-manager --type=merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-cert-manager patch helmrelease cert-manager --type=merge -p '{"spec":{"suspend":true}}'
```

Recheck suspension after any NixOS or AddOn change. If the hold is damaged,
admission may deny suspension. Isolate the cluster and stop controllers
before restoring anything. Never clear the annotation, strip the finalizer
or delete the HelmRelease to undo the handoff. Recover a compatible release
by reviewing the selected commit and restoring reconciliation under Flux.
If necessary, stop both writers and use the approved independent restore
procedure. A pre-transfer restore discards subsequent cluster-wide writes.

1. Isolate the host. Boot matching recovery media or the backed-up
   generation with `systemd.mask=k3s.service` on the kernel command line.
   Check `systemctl status k3s` and confirm it is masked and stopped.
   Restore the matching host identity, server token, datastore, **whole**
   `/persist/k3s` tree and independent volumes at one recovery point.
   The initrd root reset leaves this data directory intact.
2. Before starting k3s, verify `/run/current-system` against the recorded
   recovery closure and `readlink -f /var/lib/rancher/k3s` against
   `/persist/k3s`. Compare `server/manifests`, symlink targets and
   `server/static/charts` there against the backed-up generation.
   A pre-transfer restore must have the old chart and **no** delivery or
   hold manifests. A Flux-owned restore must have matching protections,
   retained inactive chart in the database and delivery inputs, and no
   k3s cert-manager install manifest. Stop on missing or mixed inputs.
3. Only after approval boot the matching generation without the temporary
   mask. Confirm a single writer, history, identity, issuance, renewal and
   consumers before reopening access.
