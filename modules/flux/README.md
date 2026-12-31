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
- [Infrastructure root](kubernetes/infrastructure.nix) delegates to one
  repository path. The root never waits for dependent children. It orphans
  its inventory on root deletion. Set `services.flux.oci.pruneInfrastructure`
  only after protecting durable objects and planning staged grant removal.
  This enables cleanup of entries omitted from subsequent revisions.

Leave `services.flux.oci.enable` off to bootstrap the Operator alone.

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

## Bootstrap verification

By default the Operator enables `flux-verify.service` on the k3s server.
Boot and live NixOS activations (`switch` and `test`) automatically queue
one verification each, including a repeated activation of the same generation.
A later activation replaces any pending run. A dry activation or preparing
a boot entry does not trigger the check.

The dispatcher runs when NixOS starts `multi-user.target`. It submits an
asynchronous restart so activation can finish independently. The verifier
waits for the NixOS switch lock to be released before sampling the local API.
It uses `kubectl` with the host's administrative k3s kubeconfig for GET requests
only. It never reads Helm Secrets or changes cluster resources.

The verifier checks HelmChart inputs, installer Job, deployed Operator
chart version and image, and applied FluxInstance version. With OCI enabled
it also checks that the trusted source and infrastructure root have reached
the selected generation's digest.

Configure `services.flux.verify` as needed.

| Option            | Default          | Meaning                               |
| ----------------- | ---------------- | ------------------------------------- |
| `enable`          | Operator enabled | Set false to disable verification     |
| `intervalSeconds` | 15               | Delay between attempts                |
| `timeoutSeconds`  | 900              | Convergence deadline after activation |

The service stays `activating` while polling. Even failure conditions can
belong to the previous generation, so the new deployment gets its full
window. Verification stops on success (`active (exited)`) or timeout
(`failed`). Either state records the result of the last run. No polling
continues after that. If Flux later recovers, retry explicitly with
`systemctl restart flux-verify.service` or activate again.

A successful bootstrap can coexist with failed controllers or downstream
reconciliations. Monitor those separately using Kubernetes and Flux metrics.
The service cannot prove that a same-version chart archive with a changed
hash was installed. The upgrade VM checks the deployed Helm release and
running image IDs separately.
