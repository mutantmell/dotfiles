# Erebonia cert-manager checks

Use these checks at the indicated steps of the [handoff](../cert-manager-handoff.md).
For manual inspection, use Bash on Erebonia. With the combined command,
`STAGED_SYSTEM` and `ADOPTION_SYSTEM` are the resolved `stage` and `adopt`
links under `/persist/cert-manager-rollout`. Require successful API queries,
including when checking absence. Stop if state or ownership is uncertain.

## Before cutover

- Confirm [Git recovery](https://forgejo.internal/mutantmell-net/dotfiles/issues/366),
  independent console and rescue access. Freeze unrelated writes and deployments.
  Verify a consistent off-host restore covering the datastore, matching server
  token, host identity and configuration, Helm storage, ACME and serving keys,
  independent volumes and retained artifacts. Agree on the write loss boundary.
  Keep private keys and backups out of Git, logs and the Nix store.
- Inventory certificates, TLS clients, webhooks and ACME dependencies.
  Stop on any bootstrap or recovery dependency. Record deployed release
  history, values, hooks, field managers, six CRDs, workload image IDs,
  issuer UID and ACME spec, account Secret UID and certificate revisions.
  Verify key continuity privately. Test issuance and renewal on a reviewed
  name and check the served chain from a real client. Require one healthy
  release in the `cert-manager` target and storage namespace.
- Check both [rendered inventories](../../kubernetes/clusters/erebonia)
  with `kustomize build` on `cert-manager/` and `issuers/`. Verify the
  [chart](../../kubernetes/bases/cert-manager/chart.yaml) and [release](../../kubernetes/bases/cert-manager/release.yaml)
  against the existing release, including hooks and all five linux/amd64 image
  digests. Check signing trust separately and verify Quay access from the
  source controller and node. Retain verified bytes independently of CI.
  The chart **content layer** digest is `sha256:d2a50bd44a09d838c2576a8f3dfca1524597c7393cf8d82ab3ec8a465b9eeb79`.
  The OCI manifest digest is different. Its first layer is provenance.
- Check the new root, namespace, policy and RBAC names are unused.
  Only adoption may include `flux-platform-roots`. Neither closure may
  reinstall the old chart, archive or issuer. For in-place activation
  require identical kernel and k3s unit, unchanged restart triggers,
  runtime, KubeVirt and networking inputs. Inspect both tmpfiles diffs.

```bash
helm history cert-manager -n cert-manager
k3s kubectl get certificates -A
k3s kubectl get clusterissuer/step-ca -o yaml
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

## Guest continuity

For each running dev-machine set `VMI` to the actual instance name.
Record the following before retirement, after each activation and after
renewal. Require unchanged IDs, healthy k3s and a running VMI. Keep a
`dev-machine ssh` session open from the workstation. Verify the guest
boot ID, workspace and a unique nonsecret scratch file at each check.
Stop on unexpected changes.

```bash
cat /proc/sys/kernel/random/boot_id
systemctl show k3s -p ActiveState -p InvocationID -p MainPID
k3s kubectl -n dev-machines get vmi "${VMI:?}" -o json |
  jq -e 'select(.status.phase=="Running" and .metadata.deletionTimestamp==null)
    | [.metadata.uid,.status.nodeName,.status.activePods]'
```

## Staging checks

Flux can reconcile the previous artifact before the next fetch. Require
the identical Kubernetes trees and source filters checked during preflight, only
reviewed local resources, no symlinks, substitutions or remote bases, and
the staged Git artifact below. Freeze the source until adoption.

```bash
(
  set -euo pipefail
  test /run/current-system -ef "${STAGED_SYSTEM:?}"
  k3s kubectl -n flux-system get gitrepository/nixos -o json |
    jq -e --arg rev "${STAGED_REV:?}" '
      .spec.url == "https://forgejo.internal/mutantmell-net/dotfiles.git" and
      .spec.ref == {commit: $rev} and (.spec.suspend != true) and
      .status.artifact.revision == ("sha1:" + $rev) and
      (.metadata.generation as $g | any(.status.conditions[];
        .type == "Ready" and .status == "True" and .observedGeneration == $g))'
  remaining=$(k3s kubectl -n flux-system get kustomization/cert-manager kustomization/issuers --ignore-not-found -o name)
  test -z "$remaining"
)
```

Compare live roles, bindings and policies to [platform.yaml](../../kubernetes/bootstrap/erebonia/platform.yaml).
Require observed generations and no CEL warnings. Treat publication, chart
selection and `install-platform` as administrative access. The pilot cannot
publish releases. Neither publisher may modify roots, Git sources or admission.
Check ordinary workloads cannot write privileged objects, impersonate trusted
accounts or mint their tokens. The issuer publisher may apply only `step-ca`.

```bash
k3s kubectl get validatingadmissionpolicy,validatingadmissionpolicybinding -o yaml
release=kubernetes/bases/cert-manager/release.yaml
publisher=system:serviceaccount:flux-system:publish-platform
k3s kubectl --as="$publisher" -n flux-platform create --dry-run=server -f "$release"
```

Require the previous dry run to succeed. The next two must fail
specifically under `publish-platform` and `isolate-platform` respectively.

```bash
sed 's/serviceAccountName: install-platform/serviceAccountName: other/' "$release" |
  k3s kubectl --as="$publisher" -n flux-platform create --dry-run=server -f -
k3s kubectl -n flux-platform create --dry-run=server -f - <<'YAML'
apiVersion: v1
kind: Pod
metadata: { name: probe }
spec:
  serviceAccountName: install-platform
  securityContext: { runAsNonRoot: true, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: probe
      image: registry.k8s.io/pause:3.10
      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
YAML
```

Return to [adoption](../cert-manager-handoff.md#apply).

## Acceptance

```bash
k3s kubectl -n flux-system get gitrepository/nixos kustomization/cert-manager kustomization/issuers -o yaml
k3s kubectl -n flux-platform get ocirepository,helmrelease -o yaml
helm history cert-manager -n cert-manager
k3s kubectl -n cert-manager get deployment,pods
cmctl check api --wait=3m
k3s kubectl get clusterissuer/step-ca -o json |
  jq -e '.metadata.generation as $g | any(.status.conditions[];
    .type == "Ready" and .status == "True" and .observedGeneration == $g)'
```

- Require current Ready conditions and the selected SHA for the Git artifact
  and both roots. The cert-manager root owns two entries and must become
  healthy before the issuer root applies its one entry. Check artifact
  digest, runtime image IDs, established CRDs, webhook and Helm startup check.
- Confirm the original history gained a deployed revision. Compare issuer
  and account identities, keys and consumers against the baseline. Verify
  issuance, renewal and client trust. Basel retains signing keys. The
  [issuer](../../kubernetes/clusters/erebonia/issuers/step-ca.yaml) carries
  only the public root and intermediate bundle. cert-manager owns runtime Secrets.
- Check both legacy writers remain absent. Repeat the Pod denial. Server
  dry runs changing installer, release identity, target or storage must
  fail under `publish-platform`. A suspend dry run should succeed.
  Request fresh reconciliation and repeat health and identity checks.

Return to [reboot verification](../cert-manager-handoff.md#deferred-reboot).

## Other installations

**Empty cluster.** Stop on any earlier installation or missing datastore.
Verify bootstrap recovery, namespaces, artifact access and Basel reachability.
Use step 1 of the [manual procedure](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/ea0d253704146281d918749e7d59419fa821eb74/docs/cert-manager-handoff.md) and boot staging directly. Skip legacy retirement, temporary guard
and previous identity comparisons. Complete the staging checks before step 5.
Expect Helm revision 1. Verify registration, issuance, renewal and trust.

**Disposable rehearsal.** Run the [isolated fixtures](../../tests/modules/cert-manager-adoption)
sequentially on x86_64 Linux with KVM and 4.5 GiB guest RAM. Never run the
fixture scripts directly on a host.

```sh
./scripts/agent-preflight.sh flux-bootstrap-guards cluster-dependencies
nix build --no-link -L .#cert-manager-fresh
nix build --no-link -L .#cert-manager-adoption
nix build --no-link -L .#cert-manager-in-place
```

The tests use GRUB, local Git and OCI mirrors, a test CA and an independent
backup disk. They exercise failure, rollback and restore, including loss of
post-checkpoint writes. The in-place test checks k3s and a pilot Pod.
Production boot selection, guest continuity and off-host restore require
separate evidence.
