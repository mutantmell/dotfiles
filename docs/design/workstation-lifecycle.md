# Proposed persistent workstation lifecycle

The operator selected this design for Edith’s migration. Edith remains configured as an Incus VM pending implementation and live acceptance. These rules preserve the original migration's ownership and private bootstrap boundaries.

## Ownership

KubeVirt supplies the same [VM management capabilities](cluster-ownership.md#kubevirt-as-a-shared-platform) used for cluster workloads. Edith retains its own provisioning, update and recovery procedures.

| Surface                           | Owner                         | Boundary                                                                                                                  |
| --------------------------------- | ----------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| Long-lived VM shell               | Flux                          | VM/run strategy, CPU/RAM, disks/PVC references, network attachments and snapshot policy; no guest OS activation           |
| Import, initial seed and recovery | One-shot operator provisioner | Stops/fences the VM, imports or restores a disk, seeds private files, validates, then exits; no continuous reconciliation |
| Guest system closure              | Pinned Comin inside the guest | Follows reviewed `main` independently of the host generation and leaves VM resources to Flux                              |
| Private bootstrap identities      | Operator passage store        | Supplies the private guest age/SSH/enrollment identities out of band                                                      |
| Ordinary guest service secrets    | In-guest sops-nix             | Decrypts with the private identity already seeded into the guest                                                          |

Standalone user home-manager state remains user-managed where intended; guest system convergence must not silently take it over. Host rebuilds must no longer be the ordinary guest OS update trigger. This persistent-workstation contract excludes on-demand development sessions.

## Offline private identity delivery

The provisioner must stop the VM and ensure the destination disk/static PVC has no competing writer before seeding. Preserve the guest-visible age identity path **`/static/var/lib/sops-nix/key.txt`** with restrictive ownership/mode. Retarget the existing `setup-guest.sh --output-dir` private tree into the guest disk or a dedicated static volume; reuse passage identities and preserve key-before-certificate convergence. Remove transient operator staging and any temporary attachment jobs after success, and make interruption/retry safe.

Do not deliver this root identity through cloud-init, configDrive, KubeVirt Secret volumes, Kubernetes Secrets, Flux SOPS, committed manifests, or a reusable base image. The decision is about trust ownership, not a claim that Flux lacks decryption support. Neither plaintext nor a second standing key capable of decrypting the guest root identity belongs in cluster desired state. Flux may hold public SSH access keys, network metadata and appropriately scoped image-pull credentials; those are distinct from the guest decryption root.

Offline seeding does not make the storage or virtualization administrator unable to inspect a VM disk. The boundary prevents adding a standing Kubernetes/Flux secret-distribution root; cluster/storage administrator access remains part of the infrastructure trust model. A temporary privileged disk-attachment mechanism needs explicit operator control, bounded lifetime and cleanup rather than a continuously available decryption service.

## Guest update enrollment and migration overlap

After explicit enrollment, pin Comin and configure the exact read-only remote, `main` and guest hostname. Disable testing branches and persist updater state under impermanence. Merging can trigger activation before CI completes. Permit trusted substitutes and local compilation. Test cold starts, source and cache outages, build failures, pause and resume, interrupted activation and service or boot recovery. Protect known-good generations from garbage collection and verify manual rollback. Keep reboots under operator control.

Serialize automatic and manual activations. Bound retries and surface repeated
failures to the operator. Before rollback, pause Comin and confirm that any
in-flight activation has stopped. Keep the pause in persistent state that the
recovery generation also honors. In a disposable guest, leave the faulty commit
at the tip of `main`, roll back and reboot. Verify that the known-good generation
stays active across polling intervals and that no automatic retry runs. After
the operator verifies a safe revision on `main` and explicitly resumes updates,
confirm the selected revision and guest health.

Prove that a running guest can update with the cluster API unavailable. Recovering a stopped VM may require platform repair. Rolling back [Calvard’s generation](fleet-delivery.md) must preserve Edith’s disk and independent guest history.

Use the pinned updater's `machineId` safeguard and explicit pause/fencing controls during migration. A cloned disk must not cause the old Incus instance and new KubeVirt guest to converge as the same host unintentionally. Validate overlap in isolation; only one instance may use the production hostname/address/identity at a time. Keep the stopped Incus disk and operator deployment/recovery route until acceptance. The one-shot provisioner does not become another steady-state updater.

Implementation and acceptance: [private provisioning](https://forgejo.internal/mutantmell-net/dotfiles/issues/255), [guest updates](https://forgejo.internal/mutantmell-net/dotfiles/issues/367), [edith cutover](https://forgejo.internal/mutantmell-net/dotfiles/issues/258).
