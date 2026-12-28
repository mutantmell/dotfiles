# Shared Kubernetes packages

Each directory under [bases/](bases/) is an independently renderable Kustomize
package. Keep upstream resources, artifact pins and portable defaults together.
Use local inputs only. Do not reference hosts, bootstrap files or symlinks.
A shared package has no reconciler until a host selects it.

| Package                                       | Host responsibilities                                                                                                                               |
| --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| [cert-manager](bases/cert-manager/)           | Supply the HelmRelease installer identity, publication namespace, grants and issuer policy.                                                         |
| [kubevirt-operator](bases/kubevirt-operator/) | Decide who owns the upstream Namespace. Remove it in the overlay if infrastructure already declares it. Review image pins and operator permissions. |

Review every consuming overlay when changing a base. A chart or operator can
run with administrative privileges even when the publisher has limited access.
Run `kustomize build kubernetes/bases/<package>` and
`./scripts/run-checks.sh kubernetes-ownership flux-bootstrap-guards` from the
checkout root. See [cluster ownership](../docs/design/cluster-ownership.md).
