# Hand Erebonia guest networking and KubeVirt to Flux

> This one-time procedure targets the former k3s AddOn layout. For the
> [infrastructure transfer](design/fleet-delivery.md#transfer-the-existing-erebonia-cluster)
> or a new cluster, skip these migration commands.

Plan for a dev-machine and CI interruption. Save scratch data outside the VM,
drain the VM worker, and use Edith with an independent console and a verified
off-host restore point. Confirm the operator can recover the node and Git
without guest networking. Freeze other changes until verification. This
procedure is for the existing single-node installation. A clean installation
has no legacy writers and uses the normal bootstrap without any markers.

Use one reviewed checkout on Edith throughout. No command below selects a
NixOS generation or reads the host checkout. The two transfer commands run
CLI tools from a standalone pinned nixpkgs shell on Erebonia.

## Rollout

1. Hold both sets of roots **before** deploying. Stop if either marker or
   roots manifest already exists.

   ```bash
   ./scripts/migrate-virtualization.sh erebonia.internal --prepare
   ```

2. Deploy this commit with your usual wrapper flake and normal
   `nixos-rebuild switch`. Flux fetches the pinned chart from Rancher before adoption.
   The two k3s skip markers still prevent workload adoption.
3. With approval for orphaning the AddOns and removing the exact k3s
   uninstall finalizer, run the network transfer.

   ```bash
   ./scripts/migrate-virtualization.sh erebonia.internal --network
   ```

   The worker checks the staged chart digest and dry-runs publication.
   It quiesces the original HelmChart under a temporary admission guard,
   retires only the old writers and releases the network marker. It
   verifies the deployed upgrade in the original Helm history, plugin
   rollouts, allocatable devices and attachment. It removes the guard on success.

4. **Stop here until guest traffic works with k3s still managing KubeVirt.**
   From Edith check an existing VM or start a disposable slot using the
   normal dev-machine workflow. Confirm the reserved MAC and DHCP address,
   SSH reachability from the lab and the expected VLAN restrictions. Check
   an ordinary flannel pod can still reach its services. If this fails,
   keep compute on hold. Do not reactivate a legacy generation.
5. After network acceptance transfer the operator and singleton CR.

   ```bash
   ./scripts/migrate-virtualization.sh erebonia.internal --apply
   ```

   Before detaching either writer the worker dry-runs both inventories as
   the Flux publisher. It then waits for KubeVirt to observe the current
   generation, deployment ID and all five pinned images, with healthy
   conditions and controller rollouts. A previously healthy CR alone
   cannot confirm the new operator configuration.

   Verify the original guest or its replacement and a newly launched slot
   from Edith. Check the guest can use `/dev/kvm` for nested tests. Confirm
   the previously drained CI worker has recovered before reopening builds.

## Verification and recovery

On Erebonia check the selected source, each root's applied revision,
the original Helm history, KVM allocation and guest state.

```sh
k3s kubectl -n flux-system get gitrepository/nixos
k3s kubectl -n flux-system get kustomization
k3s kubectl -n flux-platform get helmrelease/multus
k3s kubectl -n kubevirt get kubevirt,deploy,ds
k3s kubectl get vmi -A
k3s kubectl get nodes -o jsonpath='{.items[*].status.allocatable}'
k3s kubectl -n kube-system get addon,helmcharts.helm.cattle.io
```

Confirm there are no legacy AddOns for `multus`, `dev-machines-namespace`,
`macvtap-cni`, `cluster-vlan51-nad`, `kubevirt-operator` or `kubevirt-cr`.
Verify no temporary `hold-multus` policy, binding or skip marker remains.
At the next maintenance reboot repeat these checks and launch a guest.
Record evidence and the first accepted compatible generation in
[#389](https://forgejo.internal/mutantmell-net/dotfiles/issues/389)
and [#390](https://forgejo.internal/mutantmell-net/dotfiles/issues/390).

On interruption inspect the above resources, k3s server manifests, markers
and worker output. Do not replay a partial retirement or remove a marker
before accounting for every old writer. Retain the guard during incomplete
Helm retirement. Inspect the [shared worker](../scripts/lib/retire-helmchart.sh)
and [orphan sequence](../scripts/lib/migrate-virtualization.sh) to identify
the next uncompleted step. Never delete the HelmRelease, namespace, CRD or
KubeVirt CR for recovery. Use a reviewed forward fix or an already accepted
Flux generation with the same ownership. For unrecoverable damage isolate
both writers and [restore independently](operations/cert-manager-recovery.md#independent-restore).

## Ownership and portability

- NixOS provides k3s, the writable CNI directories, KVM modules, uplink,
  credentials, Git pin, native permissions and root declarations. Flux
  installs the version-pinned Multus chart in the existing `kube-system`
  release, then the plugin and shared attachment. Multus keeps flannel
  as the normal pod network. `uplink.51` bypasses the host bridge firewall
  path. The resource name `vlan51` is short enough for macvtap's generated
  Linux interface names. DHCP reservations and the guest MAC are independent.
- The compute bootstrap creates the privileged `kubevirt` namespace and
  binds `flux-kubevirt-health` to `flux-system:publish-kubevirt`. Flux needs
  to list ReplicaSets and Pods in this namespace to check the operator
  Deployment. Leave any matching manual grant in place for adoption.
- The operator root applies the pinned upstream operator and its CRD,
  then the dependent root publishes only the singleton KubeVirt CR.
  KubeVirt retains generated controllers and VM instances. Dev-machine
  owns session resources and identity. The worker VM, its credentials
  and backing storage do not transfer here.
- Treat edits to these protected roots as administrative. The publishers
  can change privileged host plugins and operator RBAC. Scope them to
  reviewed object names and namespaces. Keep per-session Secrets and VMs
  outside their inventory. The roots disable pruning to avoid deleting
  shared cluster state on a path change.
- For Calvard provision a separate source and permissions and qualify
  its own lower device, resource allocation, CNI paths, guest access,
  recovery and storage. Never deploy the Erebonia-specific attachment there
  without review. The shared operator base is for x86_64 Linux.

The [disposable test](../tests/modules/virtualization-adoption) uses
`nix build --no-link -L .#virtualization-adoption` on a nested KVM builder.
It uses a local Git server, an isolated DHCP peer and a CirrOS guest.
It cannot establish production reachability or recovery access.

For a smaller rehearsal run `nix build --no-link -L .#virtualization-network-adoption`.
It uses a test activation with the same two holds, exercises the network
transfer and server-side dry-runs the two compute inventories. The legacy
KubeVirt API and singleton exist, but the operator image is deliberately
absent. Expect image pull failures for that Deployment in this mode. It
cannot qualify guest traffic, running KubeVirt controllers or reboot.

Flux fetches `rke2-multus` version `v4.2.411` from
[Rancher’s Helm repository](https://rke2-charts.rancher.io/index.yaml).
Fresh fetches require upstream access over the ordinary pod network.
Git pins the version. The migration checks the fetched chart digest against
the original Nix pin before retiring the old writer. The isolated VM serves
a verified copy through its own HTTPS Helm repository.

The [KubeVirt v1.8.3 operator manifest](https://github.com/kubevirt/kubevirt/releases/download/v1.8.3/kubevirt-operator.yaml)
is vendored unmodified with its [upstream Apache 2.0 license](../kubernetes/bases/kubevirt-operator/LICENSE).
Apply local image pins through the Kustomize overlay.
