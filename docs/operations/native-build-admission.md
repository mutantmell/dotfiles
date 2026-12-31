# Move Erebonia build admission off Kyverno

For an existing installation, **do not switch directly from #442 to the
final generation**. Flux reconciles the two parents independently. Deleting
a chart source before Helm finishes uninstalling can strand a release.
Withdrawing admission before its replacement works can expose the build
namespace. A fresh cluster starts at the final revision with scheduling
paused until the [build checks](../design/cluster-ownership.md#woodpecker-build-limits) pass.

## Prepare

Finish the [OCI rollout](erebonia-oci.md#switch-and-check) first. Confirm
Kyverno is Ready on the 1.19 line, both backends work, and the current
agent passes its generation's admission probe. Retain the working closures,
worker disk and [independent recovery inputs](erebonia-oci.md#recovery-without-scheduled-datastore-snapshots).
Keep console access independent of CI. Freeze other changes and stage the
reviewed commits below before starting. Preserve those commits across merge.

Use the Erebonia context on the operator workstation. Check the server
advertises both policy types and their bindings in `admissionregistration.k8s.io/v1`.
Check for policies outside this repository, including namespaced policies,
generated controller rules and webhook consumers. Stop if any other workload
relies on Kyverno. Record the Helm release, webhook names and retained CRDs.

```bash
kubectl --context erebonia get --raw /apis/admissionregistration.k8s.io/v1 |
  jq -r '.resources[].name'
kubectl --context erebonia get clusterpolicies.kyverno.io -o yaml
kubectl --context erebonia get policies.kyverno.io -A
kubectl --context erebonia api-resources --api-group=policies.kyverno.io
kubectl --context erebonia get validatingwebhookconfigurations,mutatingwebhookconfigurations
kubectl --context erebonia get crd | grep kyverno
```

Pause both agents and let active jobs finish. Verify `woodpecker-builds`
has no pods or claims. Use only the temporary live-pod drain from the
[historical guard file](retire-kyverno.yaml). The other pair targets the
old k3s AddOn. With Mike Farah's yq, run from the repository root.

```bash
set -o pipefail
yq 'select(.metadata.name == "drain-woodpecker")' docs/operations/retire-kyverno.yaml |
  kubectl --context erebonia apply -f -
kubectl --context erebonia get validatingadmissionpolicy/drain-woodpecker \
  validatingadmissionpolicybinding/drain-woodpecker
```

Check the binding uses `Deny` and the policy has observed its current
generation without type warnings. The guard blocks new live build pods
while allowing server dry runs. Keep scheduling paused independently.

## Activate each stage

Before **each** switch run the [retirement preview](../design/fleet-delivery.md#preview-administrative-removals)
from the proposed checkout. Review the inventory changes and stop on errors.

```bash
python3 scripts/check-flux-retirement.py --context erebonia --probe
```

Use the wrapper flake to select the stage's server revision and activate Erebonia
with `nixos-rebuild switch`. Compare the selected OCI digest to the source
and all remaining Kustomizations. Require current observed generations and
Ready conditions. Inspect actual deletions, including terminating objects.
On Erebonia run these checks from the matching checkout after each stage.

```bash
k3s kubectl -n flux-system get ocirepository/nixos -o jsonpath='{.spec.ref.digest}{"\n"}'
k3s kubectl -n flux-system get kustomizations
k3s kubectl -n flux-platform get helmreleases
bash scripts/check-woodpecker-admission.sh
```

1. **Overlap** (`da0c112cf3dbccbdeb013244c2dc33cfd3e2a4a0`). Keep all three ClusterPolicies active.
   Verify the native policies and bindings came from `ci-workloads`.
   Require denials attributed to `woodpecker-builds` and the exact helper
   digest with `IfNotPresent`. Successful mutation during overlap alone
   cannot establish which implementation performed it.
2. **Native enforcement** (`57b3eff4022e4a3ad1ef5f654346e10a5f97b7a5`). Confirm the `build-policies` child,
   its three ClusterPolicies and the dedicated `publish-build-policies`
   account and grants are gone. Keep Kyverno running. Repeat the probes
   and run the [controlled checkout](#controlled-checkout) with Erebonia at stage 2
   to establish independent enforcement.
   Restore the drain and verify zero active jobs before proceeding.
3. **Uninstall** (`45ab8626d806cec2057eb2e113a3443f87da8bd3`). Confirm the `kyverno` child and
   `flux-platform/kyverno` HelmRelease have finished deletion. Keep
   `kyverno-chart`, the shared publisher and installer working through
   uninstall. Inspect `kubectl --context erebonia -n kyverno get pods,jobs,svc`
   and check the recorded webhook configurations and Helm storage Secrets.
   Stop on stuck hooks or webhooks pointing at removed services. Retained
   CRDs or an empty namespace may remain. Never delete them as a shortcut
   to removing the controller.
4. **Remove the source** (final merged revision). Confirm that
   `kyverno-chart`, HelmChart `kyverno-3-8-1`, HelmRepository `kyverno`
   and the `publish-ci-chart` account, Role and RoleBinding are gone
   from `flux-system`. Verify cert-manager and Multus still reconcile and
   repeat the [controlled checkout](#controlled-checkout) before reopening
   normal scheduling.

## Controlled checkout

For both stage 2 and stage 4, select the tested commit
`c7806b08a5a310181a2128057360582e06f5a1b4` for the **manual Woodpecker pipeline**.
This overrides the [general OCI checkout guidance](erebonia-oci.md#switch-and-check)
for this migration. The stage 2 commit has a variable name conflict in
the NixOS VM test driver that fails type checking. The tested commit fixes
it and uses the same workflows, Woodpecker image inputs and native build
policies. Keep Erebonia and its admission probe on the current stage's
server revision throughout the checkout.

While normal scheduling remains paused, remove just the temporary drain.

```bash
kubectl --context erebonia delete validatingadmissionpolicybinding/drain-woodpecker
kubectl --context erebonia delete validatingadmissionpolicy/drain-woodpecker
```

Run one fresh manual pipeline and verify its commit matches the hash above.
Require the [Kubernetes workspace probe](../../.woodpecker/k8s-workspace-smoke.yml)
and VM checks to pass. Observe the build pod's runtime, tokenless account,
helper image and pull policy. Confirm a non-root checkout, a writable
workspace and cleanup of pods, services and claims. Repeat the admission
probe. Reapply the drain before the next retirement stage or on failure.

## Recovery

Keep scheduling paused and the drain installed. Inspect events, finalizers
and the live parent inventories before changing generations. Restore
missing grants and allow accepted deletions to finish. Never strip
finalizers. Restore one stage at a time in reverse order, waiting for the
chart source before the release and for a healthy controller before legacy
policies. Confirm both policy systems work at the overlap revision.
Native policies and bindings are protected against pruning. A generation
rollback leaves them active. If they need repair, roll forward with corrected
declarations under the drain. Do not drop either boundary until the other
has passed independent probes. Resume scheduling only after a successful
controlled checkout.
