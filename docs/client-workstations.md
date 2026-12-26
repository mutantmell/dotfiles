# Managed clients and existing workstation substrates

Angbar (laptop), kernviter (WSL) and arcus (Steam Deck) are client systems; host names and roles are listed in [hostnames](hostnames.md). Follow current Authelia SSH-certificate guidance for operator access.

Edith on Calvard is the only Incus guest declared in this checkout. Incus image building uses the repository's disko integration; old disk-full recovery stories are not instructions to recreate a healthy guest. Back up state and identify the current backing disk/filesystem before any rescue operation. A move to a persistent KubeVirt VM remains proposed and must preserve Edith’s mutable state and workflows. See [deferred decisions](design/deferred-decisions.md) and the workstation issues.

Do not remove Incus modules, images, secrets or provisioning support until both workload and recovery consumers are retired. Guest identities remain independent of the intended substrate; operator private keys must not enter generated images or issue attachments.

The persistent workstation migration follows the [selected ownership and private bootstrap contract](design/workstation-lifecycle.md), including in-guest Comin following reviewed `main` after enrollment and old/new instance safeguards.

## Updating Angbar

Use a local session and keep a working boot generation available. Check
`df -h /boot` before rebuilding. Inventory any manual VPN profiles with
`nmcli connection show` and disable auto-connect on the old homelab
WireGuard profile if present. Disconnect that profile before testing.
[The WireGuard plan](https://forgejo.internal/mutantmell-net/dotfiles/issues/237)
was superseded by the [Arteria Tailscale pilot](network/workload-isolation.md#arteria-operator-tailscale-pilot).

Run both activations from the same checkout as `mutantmell`. Close Firefox
first. The standalone user profile creates a fresh Firefox profile under
`~/.config/mozilla/firefox`. Leave any old `~/.mozilla/firefox` data in place.
If files already exist at the new location, back them up before activation.

```bash
sudo nixos-rebuild switch --flake .#angbar
home-manager switch --flake '.#mutantmell@angbar'
```

Reboot and sign in through greetd. The screen locks after 10 minutes idle
and powers off after 15 minutes. Print copies a selected region to the
clipboard. Verify unlocking, lid suspend and resume, audio, notifications
and credential storage. Firefox installs uBlock Origin from Mozilla Add-ons
when online.

For first enrollment, run `sudo tailscale up --accept-routes --accept-dns`
and authenticate as the operator. Confirm route approval, grants and the
restricted DNS domains in the pilot guide. Test from outside the lab.

```bash
tailscale status
tailscale ping arteria
resolvectl query edith.internal
ssh edith.internal
```

Check internal HTTPS in Firefox and Eternal Terminal access to Edith. Run
the pilot's dual-stack and denied-access checks. Repeat after suspend and
a network change. Run `sudo tailscale down` and verify ordinary DNS and
internet access still work. Reconnect with `sudo tailscale up`. Retire the
old manual profile only after confirming access and recovery.

If activation fails, use a previous boot generation for the system and
`home-manager generations` to find the previous user generation. Run its
`activate` script as `mutantmell` to restore the user configuration.

## Retiring Trista and Incus on Erebonia

Trista has no users or data to preserve. The final Erebonia configuration
removes the Incus daemon, CLI, persistence and unused DMZ carrier. **Complete
live inventory and cleanup before deploying that configuration.** A rebuild
alone leaves persistent data behind. Keep a working management console and
record the current host generation and network baseline.

1. **Inventory.** On Erebonia verify the local remote, run
   `incus project list` and `incus list --all-projects`, and inspect each
   project's stopped and running guests, profiles, images, snapshots,
   storage pools, volumes, networks and trust entries. Check external jobs,
   exports, recovery users and consumers of `uplink.100`. Inspect
   `incus info trista` and `incus config show trista --expanded` privately
   in the confirmed project. Stop if any other consumer depends on Incus,
   its storage or that carrier. Record exceptions in
   [#291](https://forgejo.internal/mutantmell-net/dotfiles/issues/291).
2. **Fence the guest.** During the maintenance window, prevent older
   generations or automation from starting the guest. The
   [staging revision](https://forgejo.internal/cc/dotfiles/src/commit/08ce4ff7092cbcb8da5ddb91ee39759d24664095)
   retains Incus and its persistence without managed guests. Review its
   base against the deployed revision and apply the staging change to
   Erebonia. Verify `incus-ensure-instances.service` and
   `incus-update-instances.service` are gone. In the confirmed project set
   `incus config set trista boot.autostart=false` and verify the setting.
   An older host generation can recreate or restart Trista.
3. **Clean up with Incus available.** Stop the running VM with
   `incus stop trista`. Confirm it is stopped before `incus delete trista`,
   which discards the root disk and snapshots. Skip instance commands if
   already absent. Inspect the `trista` image alias, profiles (`dmz-vm`,
   `dev`), custom volumes and Btrfs pool for shared or recovery use. Remove
   only verified unused resources through Incus, working from consumers
   back to storage. Account for trust entries, operator-held SSH, age and
   enrollment keys and certificates. Verify all projects are clear.
4. **Remove the host integration.** Stop the Incus socket and daemon.
   Inspect mounts and Btrfs subvolumes before disposing of dedicated state
   under `/persist/var/lib/incus` (including `.image-source-trista`) and
   `/persist/guests/trista/static`. Preserve unrelated persistent data,
   including `/persist/k3s` and microVM state. Deploy the final Erebonia
   revision. Roll out DNS, host and trust changes to affected consumers
   before reusing the address or identity.
5. **Verify after reboot.** Confirm no Incus units, sockets, persistence
   mounts or Trista resources remain and `uplink.100` is absent. Verify
   management SSH, nftables policy, k3s API access and pod networking,
   Saint-Arkh on VLAN 50, KubeVirt on VLAN 51 and NFS access. Check bridge
   filtering against the k3s baseline now that Incus sysctls are gone.
   Record deployed revisions, credential disposition and results without
   secrets in [#259](https://forgejo.internal/mutantmell-net/dotfiles/issues/259).

## Incus guest recovery while Incus remains in service

Use this only for a guest that cannot be repaired in place, on its actual parent
(Calvard for Edith). Identify the backing disk/filesystem,
current deployed configuration and all mutable state first. Recreating an instance
loses its root disk, including homes, databases and logs. `/home` alone is not a
complete backup. Preserve required additional state and verify restoration from
a copy stored outside the instance before approving deletion.

When the guest agent is reachable, `incus exec` uses vsock even if guest networking
is broken. As root on the parent, capture a private backup to durable operator
storage (replace the example name/path):

```bash
guest_name=edith
backup_file=/path/to/private-backup/edith-home.tar
incus exec "$guest_name" -- tar cf - /home > "$backup_file"
tar tf "$backup_file" >/dev/null
```

Check the command exit status, archive contents and a trial extraction; a listing
alone does not prove a complete backup. If the agent/root disk is inaccessible,
stop here and recover from the disk or another verified backup. Host-side
`/persist/guests/<name>/static/` contains identities mounted at `/static`; verify
and privately back up that directory separately. Do not delete or regenerate it.
Never attach these archives or keys to an issue.

After verified backups and the operator's destructive-recovery decision:

1. Stop and delete only the broken instance (`incus stop <name>`, then
   `incus delete <name>`). Inspect its image alias before removing a stale image
   with `incus image delete <name>`; do not remove a shared image blindly.
2. If removing that alias, also remove its stale source marker
   `/var/lib/incus/.image-source-<name>`: the ensure script otherwise considers
   the missing image current. Deploy the reviewed parent configuration if needed
   using the normal deployment procedure.
3. Run `incus-ensure-instances` on the parent to import the declared image and
   recreate the guest, then `incus-update-instance <name>` to transfer/activate
   its current system closure. These helpers reconcile managed guests; inspect
   their journal and changes to other guests.
4. Restore the home archive with
   `incus exec <name> -- tar xf - -C / < /path/to/private-backup/<name>-home.tar`,
   then restore the separately backed-up application state with its own procedure.
5. Verify identity fingerprints, ownership, guest IP/routes, services and user data.
   Restart with `incus restart <name>` and repeat connectivity/persistence checks.

The helper behavior is defined in `modules/incus/default.nix`; guest static-path
ownership is coordinated by `modules/common/incus.nix`. The old ext4 corruption
incident does not establish that a current disko-built guest has that failure.
