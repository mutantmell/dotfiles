# Move cert-manager to Flux on Erebonia

> This one-time procedure targets the former k3s AddOn layout. For the
> [infrastructure transfer](design/fleet-delivery.md#transfer-the-existing-erebonia-cluster)
> or a new cluster, skip these migration commands.

Run the migration utility from the reviewed dotfiles checkout on the
workstation. Both calls use the same checkout and connect over SSH as
root. Keep SSH connected. The host can use its usual wrapper flake.

Confirm [recovery access and consumer checks](operations/cert-manager-checks.md#before-cutover),
the maintenance window and approval for [one-time finalizer removal](operations/cert-manager-retirement.md).
Save work and record a [guest scratch marker](operations/cert-manager-checks.md#guest-continuity).

## Apply

1. **Prepare before switching.** The utility confirms that k3s still owns
   cert-manager and the issuer, then creates the [k3s skip file](https://docs.k3s.io/installation/packaged-components/#using-skip-files)
   `/var/lib/rancher/k3s/server/manifests/flux-platform-roots.yaml.skip`.
   This step needs no Git or Nix on Erebonia.

   ```bash
   ./scripts/migrate-cert-manager.sh erebonia.internal --prepare
   ```

2. Deploy the reviewed dotfiles revision through the usual wrapper flake
   and run your normal `nixos-rebuild switch`. The new configuration
   installs the platform policy and roots manifest. The marker keeps
   publication on hold.

3. Run the handoff from the workstation. It checks the held manifests and
   live admission policies, retires the old writers under guard, removes
   the marker and waits for Flux. The workstation supplies the manifests.
   Apply uses an independent pinned nixpkgs shell on Erebonia for CLI tools.

   ```bash
   ./scripts/migrate-cert-manager.sh erebonia.internal --apply
   ```

Stop on failure or disconnect and [inspect ownership](operations/cert-manager-recovery.md).
Do not manually remove the marker, replay retirement or boot a generation
that reintroduces the old writers.

## Verify

Apply checks both Flux roots, the Helm release and history, issuer and
ACME account identity during handoff, and the webhook. Check guest access,
scratch, deployment revision, real issuance, renewal and client trust
independently. Record [acceptance](operations/cert-manager-checks.md#acceptance)
and the pending reboot in [#387](https://forgejo.internal/mutantmell-net/dotfiles/issues/387).

## Deferred reboot

Keep the guard until guest interruption is acceptable. At that window save
work off-host and confirm the adopted boot entry. With approval remove the
guard from the same workstation checkout, then reboot into the adopted system.

```bash
ssh root@erebonia.internal 'k3s kubectl delete -f -' < docs/operations/retire-cert-manager.yaml
```

After reboot verify the booted closure, absent legacy writers, reconciliation,
identities, consumers and renewal again. Obtain operator acceptance before
lifting the freeze.

## Other paths

For empty installations, independent rehearsals or operator-led recovery,
see [other installations](operations/cert-manager-checks.md#other-installations)
and the [manual procedure](https://forgejo.internal/mutantmell-net/dotfiles/src/commit/ea0d253704146281d918749e7d59419fa821eb74/docs/cert-manager-handoff.md).
