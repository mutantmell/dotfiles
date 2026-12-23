# Workload networking and trust boundaries

Status: selected Arteria architecture with dated BT8 runtime observations retained as evidence. Configuration is not proof of live cutover; verify the accepted gateway before changing policy.

The network registry in `lib/common/data/network.nix` owns names, VLANs, addresses, and gateway placement. Derive configuration from it rather than copying tables from old migration plans. The selected routing owners are NixOS thebeyond and Arteria; OpenWrt provides Layer-2 wireless transit. The historical BT8-gateway routing owner applies only to the pre-cutover path and retained physical rollback. APP and cluster traffic require policy at the actual office gateway as well as thebeyond's router6 zones.

Dev-machine VMs use a shared `cluster-vlan51` Multus/macvtap attachment over erebonia's host-IP-less `uplink.51`, bypassing flannel. Deterministic MACs and registry-derived DHCP reservations at the active office gateway give slots `dev-1` through `dev-16` stable identities. Arteria enforces VM egress in the selected design (the BT8 firewall owns the historical pre-cutover path); Kubernetes NetworkPolicy does not govern this secondary data plane.

Ordinary flannel pods have a different path: their traffic is masqueraded through erebonia's management identity unless an explicit egress design changes it. A pod is not isolated like a VLAN-51 VM merely because it belongs to the cluster. Keep less-trusted general workloads off this path until egress and NetworkPolicy acceptance succeeds. CI namespaces have their own declared policies; audit the actual runner backend before drawing conclusions about a job.

Avoid bridge-netfilter coupling on guest VLANs: use host-IP-less macvtap carriers where suitable and keep host management on its own interface. Host-to-child L2 communication is a macvlan/macvtap limitation; validate required routed and storage paths rather than assuming a bridge replacement is transparent. Choose bridge/private/VEPA mode against the trust boundary and test same-zone communication explicitly.

Dated pre-Arteria deployment observations are in [BT8 observed state](bt8-observed-state.md). [OpenWrt operations](../openwrt-operations.md) describes evidence capture and cutover boundaries. Proposed pod egress redirection must preserve pod/Service routes and keep its host VLAN-51 interface outside trusted interfaces, with default-drop host INPUT and no inbound host services except explicitly justified control traffic. Test direct VLAN-51 client access to the egress IP independently of pod policy. Future egress redirection, service VIPs, NAS hardening, and multi-node designs are proposed work, not deployed guarantees.

## Arteria operator Tailscale pilot

Hosted Tailscale runs on Arteria as a subnet router. Verify that Arteria
owns the live lab routes before enabling pilot access. The pilot advertises
the management, trusted, lab, netmgmt, app, and cluster networks in both
address families. SSH and echo requests to Arteria itself are allowed. DNS is allowed on
Arteria’s management IPv4 address, `10.97.11.1`, over UDP and TCP.
The pilot provides lab access. Remote administration of thebeyond, direct
DMZ access, and home internet egress are outside this configuration.

1. Review the routes derived from the zone list in `hosts/arteria/tailscale.nix`. In the
   hosted tailnet, replace any default or overlapping wildcard grant or
   legacy ACL before approving routes. Allow only the operator identity to
   reach those subnets. Scope access to Arteria's tailnet address separately.
2. Sign in to a hosted Tailscale tailnet you administer. Enroll the operator
   device using Tailscale 1.106 or newer. Generate a short-lived, single-use,
   non-ephemeral auth key with a dedicated Arteria device tag and provision
   it as a `root:root` file with mode
   `0600` outside the Nix store, such as `/run/tailscale-arteria-authkey`. Set
   `authKeyFile` in `hosts/arteria/tailscale.nix` to that quoted path and switch
   the configuration.
   After confirming enrollment, set it back to `null` and switch again before
   deleting the file. Arteria retains its identity in `/var/lib/tailscale`.
3. Approve Arteria's advertised routes in the admin console and
   enable subnet route acceptance on the operator device.
4. Test from outside the lab. After sending traffic, verify on Arteria that
   `tailscale status --json` reports `Protocol: wg-v1-ts-pqh-v1` for the
   operator client peer. Check an allowed subnet, a destination outside the
   advertised subnets, Arteria SSH, and a blocked local port. Repeat for IPv6.

To resolve lab names through Tailscale, approve the management IPv4 route
(`10.97.11.0/24`) and allow the operator to query `10.97.11.1` on TCP and
UDP port 53 in the tailnet policy. In the Tailscale DNS settings, use
`10.97.11.1` as a restricted nameserver for `internal` and
`internal.mutantmell.net`. Enable Tailscale DNS on the operator client.
From the tailnet, use `dig @10.97.11.1 edith.internal` to test
the resolver directly, then `dig edith.internal` to test split DNS.

Keep enrollment credentials in the private operator secret store. If Arteria
loses its node state or you revoke the node, generate a fresh enrollment key.
With subnet SNAT, a destination sees Arteria's address as the source. The
router6 policy limits traffic from `tailscale0`. An earlier nftables table
drops traffic outside the same allowlist even if router6 gains broader rules.
To suspend the pilot, withdraw route approval and disable the Tailscale service
in Arteria's configuration. Before retiring the WireGuard listeners on
thebeyond, confirm a local recovery path and test any offsite services you
rely on, such as phone alerts. Use local access or a previous system
generation if the Tailscale path is unavailable during the cutover.

## Media devices

The unused Arcus WireGuard tunnel is retired with the operator tunnel.
Arcus can still be updated locally. Scoped remote media access is tracked
separately in [issue #302](https://forgejo.internal/mutantmell-net/dotfiles/issues/302).

## Calvard VLAN 100 cutover and rollback

Langport is the only registered DMZ guest. Its private macvtap
`vm-100-langport` on `enp88s0.100` keeps its MAC and static addresses and
blocks direct communication with local macvtap siblings. Reassess before
adding peers. Calvard has no address on this VLAN. Use routed access from
authorized networks. The original VLAN 100 cutover retained management on `br11`.

1. Before deployment, run
   `./scripts/run-checks.sh calvard-vlan100 host-eval-calvard`.
   In an approved window, verify independent
   console access and a bootable previous generation with the old Langport
   runner. Record the current generation, bridge members (`bridge link show master br100`),
   guest addresses, routed service probes and monitoring baseline. Stop if
   there are unexpected consumers or recovery depends on Langport.
2. Stage the new Calvard generation for boot and reboot in the window.
   A live switch can leave the old bridge attached and prevent macvtap
   creation. Account for downtime of all Calvard guests. Check
   `systemctl status microvm-macvtap-interfaces@langport microvm@langport`
   and `ip -d link show vm-100-langport`. Expect private mode on
   `enp88s0.100`, MAC `5E:64:00:29:00:01`, no bridge master and no
   `br100`. Check both host links with `ip address show dev DEVICE` for
   absence of IPv4 and IPv6 addresses, including link-local.
3. Verify Langport's static IPv4 and IPv6 addresses, RA routes and gateway
   neighbor resolution. Check DNS and repeat permitted routed ingress probes
   in both families from independent clients. Verify fresh logs and metrics
   on Tharbad, access to persistent files and the read-only store, and
   continued denial of unauthorized paths. Check fresh management SSH,
   Edith and the other guests on VLANs 11, 21 and 50.
4. On failure, use the console to boot the recorded previous generation,
   restore it as the boot default and check `br100` membership, Langport's
   TAP and the same service probes. Keep guest data intact. Record the
   deployed revision, results and any rollback in #231 before proceeding.

## Calvard VLAN 11, 21 and 50 cutover

One boot generation replaces all three Linux bridges. The host uses
`mgmt11` and the infrastructure and application microVMs use bridge-mode
macvtap. Edith uses Incus macvlan. Langport stays on private macvtap.
Use an approved window with independent console access. Rehearse rollback
including Edith's persistent NIC before deployment. Keep firewall changes
and k3s separate.

1. Run `./scripts/run-checks.sh calvard-carriers calvard-vlan100 calvard-incus-nic host-eval-calvard`
   on the target revision. Verify independent console access, a tested
   previous generation and enough downtime for all guests. Record the
   generation, bridge members, MACs, addresses, routes, DNS, SSH sources,
   application, monitoring and storage baselines. Stop for unknown bridge
   consumers. Check switch MAC limits, bindings and uniqueness of Calvard's
   new management MAC `5E:0B:11:1E:00:01`. Review #316 before VLAN 11.
   Bridge mode permits local siblings to communicate without the gateway.
2. Stage with `nixos-rebuild boot --flake .#calvard` and verify the chosen
   generation. Avoid live switching because an old bridge can retain a
   parent. Save `incus config show edith` securely outside Calvard. Confirm
   a local eth0 device on br21 and `boot.autostart=true`. Record the running
   NIC's MAC from `incus info edith` or inside Edith. An unset device
   `hwaddr` can mean Incus generated the address. The stopped-VM test covers
   an explicit MAC only. Use the recorded value for `EDITH_MAC` below and
   keep it available at the recovery console.

   From the independent console, stop Edith and temporarily disable daemon
   autostart so a failed cutover can be recovered with the VM stopped.
   Pin the recorded MAC while changing both NIC settings together.

   ```sh
   incus stop edith
   incus config set edith boot.autostart=false
   incus config device set edith eth0 nictype=macvlan parent=enp88s0.21 hwaddr="${EDITH_MAC:?set the recorded MAC}"
   incus config show edith
   ```

   Verify the NIC, MAC and autostart setting before rebooting. If preparation
   fails, restore the NIC as in step 4 and the previous boot default before
   resuming service. Incus persists these changes across NixOS generations.

3. Reboot from console. Inspect `networkctl`, `ip -d link`, `ip address`
   and failed units. Each migrated enp88s0.VLAN must have no bridge master
   or addresses, including link-local. Confirm the old bridges are gone and
   MACs unchanged on guests. Check `incus-ensure-instances.service`, which
   sets `boot.autostart=true` and starts Edith. Verify both with
   `incus config get edith boot.autostart` and `incus info edith`.
   Confirm `microvm-macvtap-interfaces@GUEST` and
   `microvm@GUEST` startup and check the following paths in both families.

   | VLAN | Live checks                                                                                                                                                                       |
   | ---- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
   | 50   | Creil and Oracion on bridge-mode macvtap, same-zone traffic, Forgejo and media HTTPS, certificate issuance and storage                                                            |
   | 21   | Edith boots on macvlan with its static addresses, routed SSH to Calvard, Liberl and Erebonia, independent client access and recovery                                              |
   | 11   | mgmt11 on enp88s0.11, static addresses, RA default, privacy addressing, internal routes and DNS, fresh independent SSH, Basel issuance, Messeldam login, Tharbad metrics and logs |

   Repeat authorized and denied probes including sibling paths, Langport
   and unchanged VLANs. Before k3s, rehearse VLAN 21 with a disposable
   peer and verify Incus and Multus coexistence and bridge filtering as
   specified in #231. Record revisions and evidence before proceeding.

4. **Rollback across VLAN 21.** Booting an older generation does not undo
   Edith's persisted NIC settings. If Incus is reachable, restore the NIC
   before rebooting. If it is unavailable, use the recovery boot below first.

   **Recovery boot when Incus is unavailable.** In the bootloader, edit the
   saved previous generation for this boot only. Append
   `systemd.mask=incus-ensure-instances.service` to its kernel command line.
   This also blocks the dependent update service. Leave Incus itself enabled
   for repairs. Verify the mask with
   `systemctl is-enabled incus-ensure-instances.service` (expect `masked`).
   The mask cannot suppress Incus's own autostart if the new generation
   already re-enabled it. Wait for `incus admin waitready`, then inspect
   `incus info edith`. If Incus remains unavailable, keep reconciliation
   masked on any further recovery boots and repair the daemon first.

   **Restore the NIC.** Stop Edith cleanly with `incus stop edith` if running.
   Confirm it is stopped. Set `EDITH_MAC` again from the saved record.

   ```sh
   incus config set edith boot.autostart=false
   incus config device set edith eth0 nictype=bridged parent=br21 hwaddr="${EDITH_MAC:?set the recorded MAC}"
   incus config show edith
   ```

   Verify the saved MAC and bridged parent. Boot the previous generation
   normally without the temporary mask. Its ensure service restores autostart
   and starts Edith once the old topology is back. Restore the previous boot
   default, verify Edith's state, MAC, autostart and `br11`, `br21` and `br50`
   membership, then repeat guest health, management, service and access checks.
   Check gateway ARP and NDP caches after either management MAC change.
   Preserve guest data.

## Erebonia VLAN 11 management cutover

The host uses `mgmt11`, a bridge-mode macvlan on unnumbered `uplink.11`.
Bridge-mode siblings can exchange frames locally without traversing the
gateway. Review host input rules (#316) before admitting any sibling.
The VLAN 50 microVM and VLAN 51 Multus attachments retain their own parents.

1. Run `./scripts/run-checks.sh erebonia-mgmt11 host-eval-erebonia`.
   Require an approved window, working independent console and a known
   bootable previous generation. Plan for cluster and VM downtime. Record
   addresses, routes, DNS, fresh SSH paths, k3s node IP and workload health
   before the change. Confirm switch MAC limits, address uniqueness and any
   gateway bindings allow `5E:0B:11:1F:00:01`. The static IPs stay the same.
   Link-local and SLAAC addresses may change.
2. Stage the approved generation with `nixos-rebuild boot --flake .#erebonia`
   and reboot from the console. Avoid moving the active SSH path with a live
   switch. Check `ip -d link show mgmt11` for the expected MAC, parent and
   mode. Confirm `ip address show dev uplink.11` has no addresses, including
   link-local. Inspect `networkctl status mgmt11`, `ip route`, `ip -6 route`
   and `resolvectl status mgmt11`. Verify static IPv4 and ULA, RA default
   route, privacy addressing and internal DNS resolution.
3. From independent clients, test fresh IPv4 and IPv6 SSH sessions on
   approved paths and expected denials. Verify k3s node IP and readiness,
   pod and service connectivity, NFS, Saint-Arkh and VLAN 51 VM access.
   Record the deployed revision and results in #231. A supervised networkd
   restart and a second reboot are optional.
4. If management or workload checks regress, boot the previous generation
   via console, restore it as the default and verify addresses and routes
   are back on `uplink.11`. Recheck SSH, gateway neighbor resolution and
   workload health. Record any stale peer ARP or NDP entries after either
   MAC transition.

Erebonia qualifies the host management path. The disposable VM already
exercised dual-stack sibling connectivity, so no test sibling is required
on Erebonia. During Calvard’s VLAN 11 migration, verify permitted paths
and expected denials with Basel, Messeldam and Tharbad.
