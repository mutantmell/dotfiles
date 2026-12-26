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
generation. It omits the old chart and keeps the two admission policies
and bindings in the NixOS-managed `cert-manager-hold` AddOn. Confirm
both policies have observed their current generation with no type warnings.

```sh
k3s kubectl get validatingadmissionpolicy,validatingadmissionpolicybinding
k3s kubectl get validatingadmissionpolicy hold-cert-manager adopt-cert-manager -o yaml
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

## Adopt and verify

Review the grants in [the host module](../hosts/erebonia/k3s/cert-manager-flux.nix).
The isolated publisher applies HelmRelease and OCIRepository only in
`flux-cert-manager`. The installer can access all Secrets in `cert-manager`
for Helm storage, change named RBAC including bind/escalate, and change
named CRDs and admission webhooks. Treat changes to the Git directory,
chart source, service accounts and policies as privileged. The pilot
account must have no Helm grants. Approval includes retaining the inert
chart and both admission policies through upgrades and disaster recovery.
They guard specific resources and Job names. Administrators can bypass them.

Activate the reviewed `"flux"` generation only after all gates pass. The new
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
`adopt-cert-manager` policy. Require both access checks to report `no`.

```sh
k3s kubectl -n flux-cert-manager patch helmrelease cert-manager --dry-run=server \
  --type merge -p '{"spec":{"suspend":true}}'
k3s kubectl -n flux-cert-manager patch helmrelease cert-manager --dry-run=server \
  --type merge -p '{"spec":{"serviceAccountName":"default"}}'
k3s kubectl -n flux-cert-manager auth can-i create helmreleases.helm.toolkit.fluxcd.io \
  --as=system:serviceaccount:flux-system:nixos
k3s kubectl -n cert-manager auth can-i get secrets \
  --as=system:serviceaccount:flux-system:publish-cert-manager
```

Record operator acceptance before resuming writes.

## Recovery

Preserve the first accepted Flux-owned generation as the oldest routine
rollback target. Exclude all prior generations including 96 and the hold
from automatic rollback, boot selections and normal operations. Keep
pre-handoff inputs offline for coordinated disaster recovery only.
Rollback to a compatible Flux-owned selection retains the hold. Select
only compatible schemas and persistent data. Budget ten Helm history
entries including failed attempts. Before changing chart versions, prepare an
intermediate generation with both reviewed names allowed by the
`adopt-cert-manager` policy and all required scoped grants. Keep the old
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
procedure for the matching host, datastore and volumes. A pre-transfer
restore discards subsequent cluster-wide writes. Confirm a single writer,
history, identity, issuance, renewal and consumers before reopening access.
