# Erebonia cluster composition

[Host selection](../k3s/flux.nix) points the module-owned root at
[infrastructure/](infrastructure/). Review changes there as administrative
changes, including child paths, dependency gates, publishers, grants and admission.
Keep the separately gated [CI parent](infrastructure/ci-workloads.yaml) under
the same review. Record intentional changes to administrative inputs in the
[independent inventory](../tests/flux-inventory.yaml).

Flux reads the generation's `OCIRepository/nixos` for both parents and all
children. Keep the six image placeholders in quoted YAML string values.
[The workload build](../workloads/default.nix) replaces only declared slots with
digest references before packaging. The encrypted workload Secrets remain
unchanged. See the [cutover runbook](../../../docs/operations/erebonia-oci.md).

Give each ordinary child its own `workloads/<child-name>/kustomization.yaml`.
Use local files and [shared bases](../../../kubernetes/) only. Select the
installer in the host package and authorize it in infrastructure. For example,
[cert-manager](workloads/cert-manager/) supplies the installer while its
[root](infrastructure/roots.yaml) sets the publication namespace. Keep dependencies
between workloads in the root graph. Do not import a sibling workload.

Render the host package from the checkout root with
`kustomize build hosts/erebonia/kubernetes/workloads/<child-name>`.
Run `./scripts/run-checks.sh kubernetes-ownership flux-bootstrap-guards`.
Follow the [workload review](../../../docs/design/cluster-ownership.md#workload-review)
for persistence, handoff, retirement and recovery. Removing a declaration can
leave live objects behind.
