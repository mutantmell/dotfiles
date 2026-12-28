# Move cert-manager to Flux on Erebonia

For the existing installation, update both the workstation checkout and
Erebonia’s clean /etc/nixos main branch to the same merged commit. Keep
that commit fixed throughout. **Run prepare before switching.** Without
the marker, k3s can publish both Flux roots while the legacy writers
still own the release.

Confirm the [pre-cutover checks](operations/cert-manager-checks.md#before-cutover),
maintenance freeze, independent backup, console access and approval for
[one-time finalizer removal](operations/cert-manager-retirement.md).
Save work and record a [guest scratch marker](operations/cert-manager-checks.md#guest-continuity).
Keep SSH connected. No reboot is requested.

## Apply

Run these three commands from the workstation, continuing only on success.

```bash
./scripts/migrate-cert-manager.sh erebonia.internal --prepare
ssh root@erebonia.internal 'cd /etc/nixos && nixos-rebuild switch --flake .#erebonia'
./scripts/migrate-cert-manager.sh erebonia.internal --apply
```

1. Prepare checks the legacy installation, records the running system,
   VM and release identities and an ACME key fingerprint in
   `/persist/cert-manager-rollout`, then creates the
   [k3s skip file](https://docs.k3s.io/installation/packaged-components/#using-skip-files)
   `/var/lib/rancher/k3s/server/manifests/flux-platform-roots.yaml.skip`.
2. The normal switch installs policy, pins Git and supplies the roots
   manifest. The marker holds publication. Keep the previous generation
   available until retirement completes.
3. Apply checks the Git revision, marker, admission and continuity, retires
   the old writers under guard and checks the original release. It removes
   the marker to start adoption and runs verification automatically.

On failure or disconnect stop and [inspect ownership](operations/cert-manager-recovery.md).
Do not remove the marker by hand, replay retirement or boot the legacy
generation after transfer.

## Verify

```bash
./scripts/migrate-cert-manager.sh erebonia.internal --verify
```

Optionally repeat this read-only cluster check before reboot and before moving to
another commit. It checks the active profile and Git revision, inventory
counts, chart digest, admission, Helm history, issuer and certificate
identity, webhook, k3s process and dev-machine VMI continuity. Independently
check guest access, scratch, real issuance, renewal and TLS client trust.
Record [acceptance](operations/cert-manager-checks.md#acceptance) and the
pending reboot in [#387](https://forgejo.internal/mutantmell-net/dotfiles/issues/387).

## Deferred reboot

Keep the guard until guest interruption is acceptable. At that window save
work off-host, repeat verification and confirm the adopted boot entry.
With approval, from Erebonia remove the guard and reboot into the **same**
generation. Use the guard from the prepared commit.

```bash
set -o pipefail
git -C /etc/nixos show "$(cat /persist/cert-manager-rollout/baseline/commit)":docs/operations/retire-cert-manager.yaml | k3s kubectl delete -f -
```

After reboot verify the booted closure, absent legacy writers, reconciliation,
identities, consumers and renewal again. The in-place process IDs and VM
baseline no longer apply. Obtain operator acceptance before lifting the freeze.

## Other paths

For empty installations, independent rehearsals or operator-led recovery,
see [other installations](operations/cert-manager-checks.md#other-installations)
and the [manual procedure](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/ea0d253704146281d918749e7d59419fa821eb74/docs/cert-manager-handoff.md).
