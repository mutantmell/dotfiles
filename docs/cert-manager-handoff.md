# Move cert-manager to Flux on Erebonia

Use the [operator command](../scripts/migrate-cert-manager.sh) once for
the existing legacy installation. Run it from a reviewed workstation
checkout. Pass the host first, then the mode. A bare hostname uses
root over SSH. You can also pass `root@alias`. Keep the connection open.

The command leaves `/etc/nixos` on clean, updated `main`. After merging,
fast-forward that checkout without activating it. **Do not run a normal
switch to main before the handoff.** No worktrees or host installation
are required.

## Check

```bash
./scripts/migrate-cert-manager.sh erebonia --check
```

This builds both pinned commits directly from the host Git repository,
previews service changes and validates the live writers. There are no
cluster changes or activations. The closure links and private baseline
are in `/persist/cert-manager-rollout` on Erebonia. The baseline records
guest and release identifiers and an ACME key fingerprint, never key bytes.

Before applying, confirm [recovery access, consumer and artifact checks](operations/cert-manager-checks.md#before-cutover),
a tested off-host backup and the maintenance freeze. Save work independently
and record a [guest scratch marker](operations/cert-manager-checks.md#guest-continuity).
Confirm the expected VM inventory and normal systemd-boot selection without
firmware overrides. Keep an independent console and this guide off-host.

## Apply

```bash
./scripts/migrate-cert-manager.sh erebonia --apply
```

Use only with approval for both transitions and the [one-time finalizer
removal](operations/cert-manager-retirement.md). Do not run retirement separately.

1. Repeat preflight and compare the baseline. Select staging `e28feccb`
   for the next boot and check the default entry. Retire both k3s writers
   under the temporary Kubernetes guard, retaining the existing release.
2. Preview and activate that same closure in place. Require healthy Git
   reconciliation, unchanged release and guest identities, effective RBAC,
   working admission and absent new roots.
3. Select adoption `9414ddc5` for boot, check the default entry, preview and
   activate in place. Wait for the release and dependent issuer, then verify.

Neither transition requests a reboot. An unexpected reboot starts the
selected generation and can destroy ephemeral guest data. On failure or
disconnect **stop**. Check whether the command is still running, inspect
[actual ownership and recovery](operations/cert-manager-recovery.md) and
roll forward deliberately. Never replay retirement, run legacy tmpfiles
or boot a legacy generation after transfer.

## Verify

```bash
./scripts/migrate-cert-manager.sh erebonia --verify
```

Repeat this read-only cluster check before reboot and before moving to
another commit. It checks the selected closure and Git revision, inventory
counts, chart digest, admission, Helm history, issuer and certificate
identity, webhook, k3s process and dev-machine VMI continuity. Independently
check guest access, scratch, real issuance, renewal and TLS client trust.
Record [acceptance](operations/cert-manager-checks.md#acceptance) and the
pending reboot in [#387](https://forgejo.internal/mutantmell-net/dotfiles/issues/387).

## Deferred reboot

Keep the guard until guest interruption is acceptable. At that window save
work off-host, repeat verification and confirm the adopted boot entry.
With approval, from Erebonia remove the guard and reboot into the **same**
generation. Use the original guard from the adoption commit.

```bash
set -o pipefail
git -C /etc/nixos show 9414ddc5:docs/operations/retire-cert-manager.yaml | k3s kubectl delete -f -
```

After reboot verify the booted closure, absent legacy writers, reconciliation,
identities, consumers and renewal again. The in-place process IDs and VM
baseline no longer apply. Obtain operator acceptance before lifting the freeze.

## Other paths

For empty installations, independent rehearsals or operator-led recovery,
see [other installations](operations/cert-manager-checks.md#other-installations)
and the [manual procedure](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/ea0d253704146281d918749e7d59419fa821eb74/docs/cert-manager-handoff.md).
