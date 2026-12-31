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

## Reconciliation health

Enabling the Operator also enables `flux-health.timer`. The timer runs
`flux-health.service` on the k3s server once per minute. It reads the
local API with `kubectl` and the host's administrative k3s kubeconfig.
The check uses only GET requests. It does not inspect Helm Secrets,
change cluster resources or block activation.

The monitor checks the selected HelmChart inputs, installer Job, deployed
Operator chart version and image, and applied FluxInstance version. It uses
[FluxReport](https://fluxoperator.dev/docs/crd/fluxreport/) for controller
readiness and failing resource counts. Intentionally suspended children
do not count as failing. With OCI enabled it also checks that the trusted
source and infrastructure root have reached the generation's digest.

Configure `services.flux.health` as needed.

| Option               | Default          | Meaning                                                                |
| -------------------- | ---------------- | ---------------------------------------------------------------------- |
| `enable`             | Operator enabled | Set false to disable the monitor                                       |
| `intervalSeconds`    | 60               | Delay before the first check and between checks                        |
| `graceSeconds`       | 600              | Tolerance for API errors, unavailable controllers or reported failures |
| `convergenceSeconds` | 900              | Time allowed for bootstrap and root reconciliation                     |

Stalled resources and explicit installer failures fail the unit immediately.
Other problems share the earliest deadline for the current target under
`/run/flux-health`. The next healthy sample clears it. The timer continues
after failures. Monitor `systemctl --failed` and inspect
`journalctl -u flux-health.service` for the reason.

Health is sampled. Reports can lag behind live changes. A controller that
stops updating unchanged Ready conditions can escape detection. The service
cannot prove every workload is present or that a same-version chart archive
with a changed hash was installed. The upgrade VM checks the deployed Helm
release and running image IDs separately.
