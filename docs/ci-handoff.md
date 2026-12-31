# Hand Erebonia CI to Flux

> For a cluster running Kyverno, follow [native build admission](operations/native-build-admission.md).
> For the current [OCI rollout and recovery](operations/erebonia-oci.md), use the
> registry runbook. This historical procedure requires the Git-based checkout
> and targets the former k3s AddOn layout. For the
> [infrastructure transfer](design/fleet-delivery.md#transfer-the-existing-erebonia-cluster)
> or a new cluster, skip these migration commands.

Use one maintenance window for both Woodpecker backends. These steps are
for the existing installation. A fresh host uses the regular bootstrap.

## Rollout

Before draining, stage the reviewed generation and the pinned CLI tools
from [handoff-ssh.sh](../scripts/lib/handoff-ssh.sh). Keep an independent
console, administrative kubeconfig, off-host datastore and token backup,
and the working Nix closure available without CI. Confirm the Kubernetes
and KubeVirt lanes are healthy. Freeze unrelated changes, pause normal
scheduling and let running jobs on **both** agents finish.

1. From the reviewed checkout on Edith, hold the four new workload roots
   before activation.

   ```bash
   ./scripts/migrate-ci.sh erebonia.internal --prepare
   ```

2. Deploy with the usual wrapper flake and `nixos-rebuild switch` on
   Erebonia. Wait for activation to finish. The Kyverno chart can download
   while the host imports images. The workload roots are still held.

3. From Edith, transfer Kyverno, then the build policies, then the agent.

   ```bash
   ./scripts/migrate-ci.sh erebonia.internal --agent
   ```

   The script guards the existing Helm release against uninstall, blocks
   new live build pods during the transfer and exercises server dry runs
   before and after each stage. It removes the temporary guards on success.
   Trigger a controlled **manual** pipeline for this commit. Require the
   [Kubernetes workspace probe](../.woodpecker/k8s-workspace-smoke.yml)
   to pass and verify [cleanup](design/cluster-ownership.md#woodpecker-build-limits).
   Manual pipelines also run the existing full checks on the VM. Wait for
   that job to finish before transferring the worker.

4. From Edith, transfer the worker VM.

   ```bash
   ./scripts/migrate-ci.sh erebonia.internal --worker
   ```

   Run one more controlled manual pipeline. Require both the Kubernetes
   probe and VM-backed checks to pass. Confirm workspace cleanup, normal
   tenant health and no pending VM restart before reopening scheduling.

## If interrupted during the historical Git handoff

Keep both lanes drained. Correct the reported problem and rerun the same
transfer command. The script tolerates removed old manifest links, a
quiesced HelmChart and already retired AddOns. It never uninstalls Kyverno,
deletes its CRDs or overwrites release history. Do not restore a generation
that republishes an old writer. A failed Helm revision requires operator
repair under the drain before continuing.

On Erebonia, check the relevant failure without depending on CI.

```bash
journalctl -u woodpecker-ci-import-images -b
k3s kubectl -n flux-system get gitrepository,kustomization
k3s kubectl -n flux-platform get helmrelease/kyverno
k3s kubectl get clusterpolicies
k3s kubectl -n woodpecker-ci-workers get vm,vmi
```

If the node cache was lost, restart `woodpecker-ci-import-images.service`
from a compatible retained generation. This restores verified local aliases
from its closure without a registry or CI. The workloads keep their last
applied references during a Git outage. New reconciliation still needs Git
and the Kyverno repository. Repair the source and check the applied
revisions. A datastore restore is cluster-wide, loses intervening writes and
does not restore workload volumes or CI server data.

## Later rotations

A Secret change does not update a running VMI’s disk. Drain both lanes before
rotating the shared agent credential. Update Saint-Arkh and both
[Flux Secrets](secrets.md#transfer-woodpecker-credentials-to-flux) together.
For a rotation, use a fresh random single-line token such as 32 bytes encoded
as hexadecimal, without whitespace or shell quoting. Use `sops edit` to set
the plain token in `stringData.WOODPECKER_AGENT_SECRET`
on the agent. In the worker Secret, set `stringData["agent.env"]` to the line
`WOODPECKER_AGENT_SECRET=<token>` ending with a newline.
After both roots reconcile the new revision, restart the agent and replace
the instance from Erebonia. The worker's temporary disk and scratch state are disposable.
A changed worker disk also requires instance replacement.

```bash
k3s kubectl -n woodpecker-system rollout restart deployment/woodpecker-agent
k3s kubectl -n woodpecker-ci-workers delete vmi/woodpecker-ci-worker
```

KubeVirt recreates the instance from the Flux-managed VM. Repeat both
backend checks, including after the next planned boot.

## Ongoing checks

The full x86_64 Linux suite runs `woodpecker-integration` with KVM.
For a focused run, use `./scripts/run-checks.sh woodpecker-integration`.
Flux installs native build admission and the agent from the local
OCI source into an empty cluster. The RPC fixture exercises real Kubernetes
admission, gVisor execution and workspace cleanup.
Use the operator checks above for the KubeVirt worker, actual credentials,
server connection and both live jobs.
