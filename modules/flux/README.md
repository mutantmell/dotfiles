# Flux bootstrap

Import this directory on a k3s server. The host selects the pinned Operator
chart, images, distribution, controllers, source and trusted infrastructure
path. Keep these selections outside this module.

The NixOS modules validate those inputs and register the Operator chart and
k3s AddOns. [kubernetes/](kubernetes/) owns the objects that establish trust
before reconciliation can start. Its Nix functions return Kubernetes data
from explicit inputs so they can render with the module alone.

- [FluxInstance](kubernetes/flux-instance.nix) limits the controller binding
  to the selected ServiceAccounts. The Operator chart deploys this object.
- [OCI source](kubernetes/oci-source.nix) uses the manifest digest from a
  single-artifact OCI layout. Set `services.flux.oci` with `enable`, `url`,
  `layout`, `certSecretName` and `infrastructurePath`. The host serves the
  layout and provides TLS credentials in the named `flux-system` Secret.
  Resolve artifact references before packaging the tree.
- [Git source](kubernetes/git-source.nix) pairs the pinned GitRepository with
  a Secret containing only the public CA.
- [Infrastructure root](kubernetes/infrastructure.nix) delegates to one
  repository path. The root does not wait for dependent children or prune
  administrative resources.

Choose only one source. With Git enabled and a null infrastructure path, the module exposes
`services.flux.git.source` without registering either AddOn.

Keep the bootstrap independent of host and shared manifest trees. The host's
infrastructure root owns child reconciliations, grants and workload policy.
See [cluster ownership](../../docs/design/cluster-ownership.md).

For SOPS decryption set `services.flux.sops.ageKeyFile` to an absolute runtime
path supplied by the host. Leave it null to disable delivery. The optional
`flux-sops-age.service` loads one PQ age identity into `flux-system/sops-age`.
It expects an Opaque Secret with exactly one entry, `identity.agekey`,
matching the host file. Onboarding verifies the public recipient.
Reserve this Secret for bootstrap. Select it explicitly in the trusted
child Kustomizations that need decryption and scope publisher permissions
to their workload namespaces. See [enrollment](../../docs/secrets.md#flux-cluster-identities).
