# Arteria: single-port office gateway

The current repository-managed physical `arteria` deployment replaces the routing duties of the office OpenWrt `bt8gw` on the old
Intel NUC BOXNUC7i5BNH previously used by `erebonia`. The Flint 2 provides the
office Ethernet bridge into a new 5 GHz 802.11s/BATMAN mesh on the existing
`bt8bridge`.
`bt8gw` is disconnected during cutover. `thebeyond` remains the Internet gateway
and NAT owner.
Arteria masquerades only permitted Tailscale subnet traffic.

The switch's current firmware, management address, and physical port assignments
must be checked on site. Historical switch notes disagree with the registry;
do not apply their management migration as part of this cutover.

## Architecture decision: gateway placement

Use the existing BOXNUC7i5BNH for the initial migration. The intended long-term
home for arteria is a dedicated NixOS gateway microVM on calvard, once calvard
has been prepared as a minimal, locked-down virtualization host. A dedicated
lab firewall appliance is not a planned prerequisite; invest in calvard's
hardware as capacity requires. The NUC can remain available as a recovery
gateway after the VM migration, with its gateway interfaces disconnected while
the VM is active.

Calvard's hypervisor is part of the network security boundary: host compromise
could alter the gateway VM or bypass its policy through host networking.
Application guests must remain isolated, with host-enforced VLAN membership
limited to their required networks. Restrict host administration to designated
operator paths. Calvard maintenance or failure will interrupt office routing
as well as its hosted services; accept that shared failure domain and retain
direct local-console recovery. Thebeyond remains the Internet gateway and NAT
owner. Arteria terminates the operator VPN.

Run the gateway microVM directly under NixOS/systemd, independently of calvard's
future k3s cluster. Keep its boot artifacts and writable storage local, start
it automatically, and avoid startup dependencies on DNS, PKI, NFS, Kubernetes,
or other services reached through the gateway. Preserve a direct management
path to calvard while its gateway VM is unavailable, including host-to-guest
connectivity through the chosen virtual networking arrangement.

The VM migration is future work, not implemented by this profile. Reuse
`hosts/arteria/router.nix` for routing policy and addresses, adapting the disk,
hardware, and interface bindings to the VM. Test host cold boot, gateway
restart, management access during an outage, and rollback to the NUC before
retiring the physical deployment. Only one deployment may own arteria's
gateway addresses and DHCP/IPv6 services at a time.

## Hardware and installation

The pre-migration `erebonia` hardware configuration (the parent of commit
`362ecdd`) records an Intel x86-64 machine, Intel virtualization, SATA storage,
and the `rtsx_pci_sdmmc` initrd driver. The operator has confirmed the model as
BOXNUC7i5BNH; the historical configuration does not record the NIC MAC or disk
serial. Before the generic uplink rename in commit `c2a553f`, the old
configuration used `eno1` for its Ethernet VLANs. The old deployment used
`/dev/sda`; that is an installation
default, not proof that today's disk has that name.

Before installing, attach a monitor/keyboard and boot a NixOS installer in UEFI
mode. Record:

```sh
lsblk -o NAME,SIZE,MODEL,SERIAL,FSTYPE,MOUNTPOINTS
ls -l /dev/disk/by-id/
ip -br link
lspci -nnk
```

Back up anything still needed from the old erebonia installation. Confirm the
installation disk and the physical NIC before running disko or an installer.
The host uses the same storage pattern as thebeyond: an EFI boot partition,
a LUKS-encrypted XFS partition mounted at `/persist`, and a temporary RAM-backed
root. `/nix`, SSH identity, DHCP leases/server identity, resolver state, and the
root console password persist across reboots. Automatic unlocking reads
`/boot/secrets/disk.key` from the EFI partition, so power-loss recovery does not
depend on another host or a working network. Because that key is on the same
disk in an unencrypted partition, this does not protect against theft of the
whole disk or machine.

The onboard PCI Ethernet NIC is renamed `uplink` by a networkd link rule.
Verify its udev `ID_PATH` starts with `pci-` and that there is only one matching
physical Ethernet NIC:

```sh
udevadm info --query=property --path=/sys/class/net/YOUR_ETHERNET_INTERFACE
```

If the device has multiple matching PCI Ethernet NICs, narrow the link rule in
`hosts/arteria` to the observed path or permanent MAC before installation.
USB Ethernet is not required. No untagged address or DHCP client is configured
on `uplink`; an ordinary untagged laptop cable will not reach the running host.

Build the host from the repository:

```sh
nix build .#nixosConfigurations.arteria.config.system.build.toplevel
```

Use the repository deployment wrapper from an operator machine with the
passage store and deployment dependencies available. Boot the NUC into an SSH-
accessible installer first. Confirm the selected disk with `lsblk` on the NUC;
if necessary, change the disk passed to the shared profile in
`hosts/arteria/disk.nix` to the verified `/dev/disk/by-id/` path.

The following command **erases the selected disk**:

```sh
./scripts/deploy-nixos-anywhere.sh arteria root@10.97.11.220
```

Replace the target with the installer's current address. The wrapper selects
its `tmpfs` profile, provisions the LUKS key and persistent host identity,
stores recovery key material in passage, and installs the system without
rebooting. Review the generated public-key/certificate and `.sops.yaml` changes
before committing them; do not commit private keys. Arteria does not currently
require host-specific sops secrets.

Before the first reboot, set a root console password on the installed system
from the installer (locally, or in an interactive SSH session):

```sh
sudo nixos-enter --root /mnt -c '
  umask 077
  install -d -m 700 /persist/secrets
  passwd && getent shadow root | cut -d: -f2 > /persist/secrets/root-password
'
```

The hash in `/persist/secrets/root-password` restores the console password on
each boot or activation. An initial missing-password-file warning during the
wrapper's install is expected until this step is complete. To change the
password later, run `passwd` and refresh that file with
`getent shadow root | cut -d: -f2 > /persist/secrets/root-password` as root with
`umask 077`; otherwise the previous hash returns at the next activation.
SSH password authentication remains disabled; remote administration uses
public keys or certificates. Do not reuse erebonia's old VM-host configuration or storage
mounts. Keep the installed gateway's trunk isolated until BT8GW is disconnected:
arteria claims its gateway addresses as soon as the installed system boots.
Then reboot with console access available and confirm `ip -br link` shows
`uplink`.

Verify automatic unlock after a cold boot, confirm `/` is tmpfs and `/persist`
is XFS on `/dev/mapper/cryptroot`, and check that the console password, SSH host
identity, and DHCP state survive another reboot. Retain the passage recovery
key independently of arteria. This layout change requires reinstalling an
existing plain-ext4 arteria; a normal NixOS rebuild does not repartition disks.

## One Ethernet port, several networks

Connect arteria to a tagged switch port. Linux creates one VLAN interface per
office network, so the same wire carries downstream networks and upstream
transit without mixing their Layer-2 broadcast domains.

| VLAN | Purpose                             | Arteria IPv4 address |
| ---- | ----------------------------------- | -------------------- |
| 11   | Office management                   | `10.97.11.1/24`      |
| 12   | Office network-equipment management | `10.97.12.1/24`      |
| 20   | Trusted clients                     | `10.97.20.1/24`      |
| 21   | Lab                                 | `10.97.21.1/24`      |
| 50   | Applications                        | `10.97.50.1/24`      |
| 51   | Isolated dev-machine cluster        | `10.97.51.1/24`      |
| 255  | Transit to thebeyond                | `10.255.255.2/30`    |

IPv6 addresses are derived from the central registry, including its group-1
ULA prefixes. The transit default gateways are `10.255.255.1` and
`fdc6:55f2:0a5e:ffff::1`. The registry's `bt8gw` address-space key remains to keep
addresses stable; it no longer implies that the gateway hardware is a BT8.

IPv4 DHCP runs on VLANs 20, 21, 50, and 51, with the existing sixteen dev-slot
MAC/IP reservations on VLAN 51. VLANs 11 and 12 use static IPv4 addresses.
IPv6 RA/DNS runs on all six office VLANs; APP/50 uses stateful DHCPv6 as recorded
in the gateway reference, while the others use SLAAC. Confirm the live network's
IPv6 expectations before cutover. Arteria's SSH accepts the configured operator
keys from management, trusted, lab, and the operator tailnet.

## Internal DNS on both sides of the mesh

Arteria serves the same flake-generated local records as phantasma. Both consume
`lib/common/data/dns.nix`, which derives host A/AAAA records and service aliases
from `lib/common/data/network.nix`. This includes both `.internal` and
`.internal.mutantmell.net`, the public split-horizon aliases under
`mutantmell.net`, and the `pages.internal` apex and arbitrary child names.
Excluded hosts remain excluded. Unknown names inside the two internal zones
return a local negative answer; they are never forwarded to the other resolver.

The office DNS path is:

```text
client → Arteria gateway port 53 (kresd)
         → local registry records/policies: answer without upstream connectivity
         → other names: thebeyond transit DNS → phantasma (Unbound)
```

Arteria uses router6's existing kresd server, with no additional DNS daemon or
backend port. Router6 renders `dns.localRecords` as exact-name or subtree answer
policies, followed by `dns.localZones` negative-answer policies, ahead of
upstream/failover rules. Known names with unconfigured record types return
NODATA, not NXDOMAIN. Phantasma renders the same shared model as Unbound zones.
Existing gateway DNS addresses,
DHCP/RA advertisements, DNS firewall admission, and upstream DNSSEC validation
remain in place. Arteria does not become an independent Internet-recursive
resolver. Internet lookups still need the upstream path; local DNS working
during a mesh outage does not imply Internet connectivity or remote services
are available.

Deploying arteria updates office records without a thebeyond/phantasma deploy.
Phantasma retains its own copy, so deploy both from the same registry revision
when changing records used on both sides. During a staggered deployment the
answers may differ, and cached positive/negative answers can outlast the
update. Neither resolver performs dynamic DHCP DNS registration; adding that
later requires an explicit synchronization design.

After deployment, compare representative A and AAAA answers through each
side's gateway listener from an authorized client. For example:

```sh
dig @10.97.11.1 arteria.internal A
dig @10.97.11.1 arteria.internal.mutantmell.net AAAA
dig @10.97.11.1 forgejo.internal A
dig @10.97.11.1 new-user.pages.internal A
dig @10.97.11.1 missing.internal A
dig @10.91.10.1 arteria.internal A
```

Use an appropriate local gateway address for your client VLAN; access to every
gateway address is not granted to every zone. Phantasma itself intentionally
accepts queries only from thebeyond and loopback, so do not query its
`10.91.10.10` listener directly from an office client. Local records should
still resolve after the upstream path fails; unknown internal names should
return `NXDOMAIN`. The gateway integration test verifies this after clearing
kresd's disk cache and stopping its simulated upstream resolver.

## Gateway policy to review

This profile translates the documented intended flows into router6 policy;
it is not a dump of the live fw4 rules. In particular, it replaces the old
documented broad APP-to-management and transit-to-APP accepts with explicit
service flows. Verify application behavior before accepting the cutover.

| Source          | Permitted destinations                                                        |
| --------------- | ----------------------------------------------------------------------------- |
| Management      | Trusted, APP, netmgmt, and transit                                            |
| Trusted         | Management, lab, APP, netmgmt, and transit                                    |
| Lab             | Management, APP, cluster, and transit                                         |
| APP             | Transit; basel TCP 443; tharbad TCP 3100/8427; oracion to messeldam TCP 3890  |
| Cluster         | Creil TCP 22/443; zeiss/saint-arkh TCP 443; public Internet over transit      |
| Netmgmt         | Gateway DNS and ping; no forwarded egress                                     |
| DMZ via transit | Basel TCP 443; tharbad TCP 3100/8427; creil TCP 22/443; zeiss/oracion TCP 443 |

Thebeyond continues to enforce its own policy on transit traffic. A permission
on arteria does not bypass that upstream firewall. Established replies are
allowed. Cluster transit rejects private IPv4 and ULA/link-local IPv6 targets,
preventing the default route from bypassing local isolation. The retired
`saint-arkh → roer` rule in historical notes is not reproduced: roer is not a
current registry host. If a still-used flow is missing, resolve it explicitly
before deployment rather than opening a whole zone pair.

VLANs 10, 30, 31, 40, 41, and 100 remain owned by thebeyond. Arteria does not
need interfaces for them. Keep them on the OpenWrt-to-switch trunk wherever
there are local consumers. Gaming/IoT SSIDs and Ethernet access ports still
attach to their respective VLANs; moving the gateway does not flatten them.

The NUC's gigabit link carries aggregate routed traffic. Traffic between VLANs
may cross that wire in both directions; traffic within a VLAN normally stays
on the switch. Do not expect the temporary gateway to provide 10 Gb/s routing.

## Direct Tailscale from guest WiFi

Guest WiFi can reach Arteria's encrypted UDP listener at `10.97.60.1:41641`.
Thebeyond permits this one IPv4 flow from `brGUEST` (`10.91.30.0/24`) through
`brTRANSIT`. The shared untrusted zone also includes ADU, GAME and IOT, which
do not inherit the exception. Keep transit addresses and homelab subnets
inaccessible directly from guest clients. Tailscale grants and the separate
tunnel firewall still control access after authentication.

Arteria declares `router6.topology.vpn0` with `kind = "dummy"` to hold the
shared VPN service address. The address and guest return route remain in
place when Tailscale is disabled. Arteria then closes its UDP 41641 input
exception. Thebeyond retains its forwarding rule. Each additional VPN
listener needs explicit firewall rules on both gateways.

Dummy interfaces have no firewall zone, VLANs or
bridge membership. Filter packets on the interface they arrive through.
Thebeyond's existing `10.97.0.0/16` route covers this /32. Keep it out of
Tailscale subnet advertisements. Arteria accepts UDP on `uplink.255` only for the service
address and listener port. The guest route prefers the service address for
locally generated replies. Otherwise Linux can send replies from the transit
address and thebeyond drops them because they miss the original conntrack
entry. This source preference also affects other local sockets that do not
select their own source address when sending to guests.

### Verification and rollback

1. Before deployment record the phone's direct or relay status on WiFi and
   cellular. Keep independent management access to both gateways.
2. Apply Arteria first. Check the following after boot and after a restart.

   ```sh
   ip -4 addr show dev vpn0
   ip -4 route get 10.91.30.5
   ip -4 route get 10.91.40.5
   ss -lunp | grep 41641
   nft list chain inet filter input
   ```

   Expect `10.97.60.1/32` on `vpn0` and `via 10.255.255.1 dev uplink.255 src 10.97.60.1`
   for the guest. The IoT lookup should still use `src 10.255.255.2`.

3. Apply thebeyond and inspect `nft list chain inet filter forward`. From a
   guest WiFi tailnet client run `tailscale ping arteria` or check the mobile
   peer status. Allow time for an initial relay to upgrade. Expect a direct
   path via `10.97.60.1:41641`. If it stays relayed, check both directions
   with `tcpdump -ni uplink.255 udp port 41641` on Arteria. Verify authorized
   SSH and split DNS, guest isolation with Tailscale off, and roaming to
   cellular and back.
4. To roll back to a generation predating the shared VPN endpoint,
   restore thebeyond's previous generation first to stop new
   guest connections. Then restore Arteria's previous generation. Existing
   tracked flows may persist until expiry.

   A live rollback can leave `vpn0` behind when networkd removes its
   configuration. On Arteria, inspect `ip -d link show dev vpn0` and
   `networkctl status vpn0` if the interface still exists. Only if it is the
   dummy created for this endpoint and the restored generation no longer
   manages it, run `sudo networkctl delete vpn0`. If ownership is uncertain,
   reboot into the previous generation instead. Verify the forwarding
   exception on thebeyond and the guest-specific route and service address
   on Arteria are gone.

Run `./scripts/run-checks.sh arteria-guest-vpn arteria-gateway` for the
offline checks. The first uses a wildcard UDP responder to exercise source
selection and both gateway firewalls. Live peer discovery and authentication
require an enrolled device.

## Switch port plan

Choose free ports based on actual wiring. These are roles, not prescribed
physical numbers; existing notes sometimes assume `lan1`, but that is not a
verified inventory.

| Role                     | Tagged VLANs                             | Untagged/PVID                             |
| ------------------------ | ---------------------------------------- | ----------------------------------------- |
| Arteria NIC              | 11, 12, 20, 21, 50, 51, 255              | None; no native client network            |
| Office Flint 2 bridge    | Existing required fabric VLANs, plus 255 | Preserve any verified current requirement |
| VM/server host trunks    | Only VLANs required by that host         | Preserve existing host configuration      |
| Operator recovery laptop | None                                     | 11                                        |
| Wired trusted client     | None                                     | 20                                        |
| Gaming console           | None                                     | 41, if the console uses the gaming VLAN   |
| Wired IoT device         | None                                     | 40                                        |

Access ports have exactly one untagged/PVID VLAN and no unrelated tagged
memberships. Arteria's trunk must not have a native VLAN that puts untagged
clients into a privileged network. Preserve existing PoE settings and the
switch management interface throughout this change.

VLAN 255 is especially important: older switch examples omit it because transit
previously terminated inside the BT8. Now it must cross the switch from the
OpenWrt bridge to arteria. End-user ports must not be members of VLAN 255.

## Managing the OpenWrt switch through LuCI

These instructions assume the GS1900-10HP runs OpenWrt. If it runs Zyxel OEM
firmware, use its VLAN membership/PVID controls instead; do not paste UCI
commands into it. Identify the installed firmware before proceeding.

1. Identify the switch before logging in. Arseille is the NETGEAR GS108Tv3,
   distinct from this GS1900-10HP; do not use its address as the GS1900 address.
   The registry currently places Arseille at `10.91.10.12` on VLAN 10, with
   reclassification deferred. Historical `10.97.12.12` notes are not the current
   registry placement. Neither switch has a device configuration in the current
   OpenWrt outputs; verify the actual management access on site.
2. Under **System → Backup / Flash Firmware**, download a configuration backup.
   Save it privately outside the repository. Keep local console access to the
   NUC and a separate working connection to the switch.
3. Record the current physical peers, bridge, management interface, VLAN table,
   and PoE configuration. Useful read-only commands on the switch are:

   ```sh
   ubus call system board
   ip -br address
   uci show network
   bridge vlan show
   ip route show
   ```

4. Open **Network → Interfaces → Devices**, configure the existing bridge
   (`switch` or `br-lan`), and open **Bridge VLAN filtering**. Keep its name and
   existing membership. If this firmware uses a different switch model/menu,
   stop and adapt the instructions to the observed device configuration.
5. Add the arteria port as **tagged** in rows 11, 12, 20, 21, 50, 51, and 255.
   Remove untagged/PVID membership from that port. Preserve existing host ports
   and the currently working management path.
6. Add VLAN 255 as tagged on the office OpenWrt uplink too. Preserve the other
   fabric VLANs needed by existing clients. The switch does not run BATMAN:
   this uplink must carry conventional 802.1Q frames, not BATMAN encapsulation.
7. Make a spare operator port **untagged + primary/PVID** on VLAN 11. Remove its
   membership in other VLANs. This reaches arteria without the wireless link.
   If the switch itself is managed on another VLAN, retain a second access port
   on that VLAN for direct switch recovery.
8. Keep the **Local** checkbox enabled for the switch's existing management
   VLAN. Transit and forwarding-only VLANs do not need local termination on
   the switch CPU. Do not add a switch IP, DHCP server, or router advertisement
   on VLAN 255.
9. Use **Save & Apply** with LuCI's confirmation/rollback mechanism. Confirm
   from a second session that the old switch management path still works.
   Re-read `bridge vlan show` and verify membership before connecting arteria.

Switch management remains independent of the gateway hostname. If it currently
uses VLAN 12 with gateway `10.97.12.1`, that address moves to arteria. If it uses
VLAN 10 with gateway `10.91.10.1`, keep that arrangement for this cutover; direct
access from a laptop on a VLAN-10 access port with `10.91.10.2/24` avoids any
cross-gateway firewall dependency. Cross-VLAN access to the old VLAN-10 switch
address is not guaranteed by thebeyond's existing firewall. Do not change the
switch IP, registry entry, or default route as an incidental fix.

## OpenWrt bridge requirements

The office Flint 2 must expose a normal tagged Ethernet trunk to the
switch. For each VLAN with a wired consumer, bridge its `bat0.<vid>` interface
to the corresponding tagged Ethernet/bridge-VLAN interface. In particular,
`bat0.255` must reach switch VLAN 255. Arteria's seven VLANs must reach the switch
while arteria owns their gateway addresses. The Flint 2 must not run gateway
DHCP/DHCPv6/RA services on those bridged networks.

The planned path is:

```text
arteria -- tagged Ethernet/switch -- Flint 2
                                      |
                               5 GHz 802.11s/BATMAN
                                      |
                                  bt8bridge -- existing wired fabric -- thebeyond
```

The NUC's Ethernet trunk can also connect directly to a configured Flint 2
trunk port; the switch port plan applies wherever the office switch joins
that same tagged fabric. Arteria always receives ordinary 802.1Q Ethernet.

Configure matching mesh ID, encryption credentials, 5 GHz channel/channel
width, and BATMAN routing algorithm on the Flint 2 and `bt8bridge`. A matching
SSID alone does not establish a BATMAN path. On both endpoints, explicitly set
`option mesh_fwding '0'` on the 802.11s `wifi-iface` section. This disables
native 802.11s forwarding so BATMAN is the forwarding layer. Attach the mesh
interface through a `batadv_hardif` network whose master is the intended BATMAN
device (normally `bat0`); do not bridge the raw mesh interface directly to LAN.
The manually configured Flint 2 does not inherit these settings from the
repository's generated OpenWrt profiles.

After applying the wireless configuration, verify on both endpoints:

```sh
iw dev
# Replace MESH_INTERFACE with the actual 802.11s interface shown above.
iw dev MESH_INTERFACE get mesh_param mesh_fwding
batctl meshif bat0 interface
batctl meshif bat0 neighbors
```

The live mesh-forwarding parameter must be `0`, the mesh interface must appear
as an active BATMAN hard interface, and BATMAN must discover the peer. Substitute
the chosen BATMAN device name if it is not `bat0`. A wireless mesh peer alone
does not prove that BATMAN is carrying traffic.

On `bt8bridge`, ensure the new mesh reaches the existing BATMAN fabric and
VLAN 255's wired path to thebeyond.
If using a separate BATMAN interface for the new mesh, explicitly connect the
required VLANs into the existing wired fabric and avoid duplicate L2 paths.

Intermediate BATMAN nodes need no per-VLAN termination. The conversion to a
normal Ethernet trunk happens at the office node, not in the switch or NUC.
Prepare the Flint 2 and the new mesh on `bt8bridge` before the cutover, keeping
arteria's gateway/DHCP/RA interfaces isolated until BT8GW is disconnected.
Retain the old mesh configuration for rollback.

## Gateway cutover

1. Back up the BT8 gateway configuration. Capture its current DHCP reservations,
   advertised DNS/IPv6 settings, and effective firewall policy privately. Check
   the arteria configuration against these before changing ownership. The old
   as-built notes do not capture every live rule, so an evaluated flake is not
   proof of equivalent production behavior.
2. Install/test arteria on an isolated switch or disconnected trunk. It claims
   the same gateway addresses and serves DHCP/RA; do not connect it to live
   office VLANs while BT8-gateway still owns those roles.
3. Prepare switch trunks and recovery ports. Prove switch access from its direct
   management port. Put the operator laptop on VLAN 11 with `10.97.11.2/24` for
   direct arteria access during cutover; no DNS or default route is needed.
4. Disconnect `bt8gw` completely from the live fabric. Power it off or disable
   its mesh radio as well as disconnecting Ethernet: an active wireless link
   could still advertise its old gateway addresses and DHCP/RA services.
   Keep its saved configuration intact for rollback.
5. Bring up the Flint 2's new 5 GHz mesh link to `bt8bridge`, verify BATMAN
   neighbor/originator visibility, and connect arteria's trunk through the
   Flint 2/switch tagged fabric. Verify direct SSH at `10.97.11.1`, then transit
   and local routing. The Flint 2 provides L2 transport; arteria is the only
   office gateway/DHCP/RA owner.
6. Renew client leases or reconnect them so obsolete DNS/RA state does not mask
   a problem. Check both IPv4 and IPv6. Some live OpenWrt details are being
   replaced by explicit desired policy, not copied blindly.
7. Reboot arteria with local console access, confirm recovery, then retain the
   BT8 backup and previous arrangement until the new gateway has proved stable.

On arteria:

```sh
networkctl status uplink
ip -br address
ip route show
ip -6 route show
ping -c 3 10.255.255.1
ping -6 -c 3 fdc6:55f2:0a5e:ffff::1
systemctl --failed
nft list ruleset
```

From representative clients, verify DHCP, internal DNS, permitted application
flows, Internet access, and forbidden cross-zone flows. In particular, a
VLAN-51 dev machine must reach creil on 22/443 and zeiss on 443 while being
denied other application hosts and management/trusted/lab/netmgmt networks.
Verify office administration, monitoring, and any VPN ingress actually used.
IPv6 must enforce the same isolation as IPv4. Check gaming/IoT VLAN isolation
independently; those networks still use thebeyond as their gateway.

If transit fails, inspect switch VLAN 255 and the OpenWrt `bat0.255` bridge
before changing routes. Thebeyond already routes the office address space via
`10.255.255.2` and `fdc6:55f2:0a5e:ffff::2`; its nexthops remain unchanged.

## Rollback

Disconnect arteria's trunk first, isolate the Flint 2 path if necessary, then
reconnect `bt8gw` using its original mesh and saved configuration. Restore its
gateway/DHCP/RA settings only if they were changed. Verify the original
path before reconnecting clients. Never run both gateway configurations on the
same VLAN simultaneously. Restore the switch backup only if its changes broke
the original path; the new spare arteria/recovery memberships can otherwise
remain unused.

On arteria, use its local console to select the previous NixOS generation or
run `nixos-rebuild switch --rollback`. Remote rollback cannot repair missing
switch VLAN membership. Future gateway updates should retain a working local
console/recovery port and be separate from OpenWrt firmware or mesh changes.

## Backhaul validation

Use 5 GHz for the initial Flint 2-to-BT8Bridge backhaul. WiFi 7 client support,
6 GHz backhaul, and multi-link backhaul are separate capabilities; do not infer
mesh reliability from a device's WiFi generation or AP-mode feature list.
OpenWrt's [802.11s documentation](https://openwrt.org/docs/guide-user/network/wifi/mesh/802-11s)
makes working mesh support dependent on the hardware and driver.

Closed doors may weaken an already marginal wireless path. Six GHz experiences
greater attenuation through obstacles, although its free-space propagation
difference from 5 GHz is modest. This is a possible contributor to the
apartment's reported problems, not a confirmed diagnosis. See
[Cisco's 6 GHz deployment guidance](https://www.cisco.com/c/en/us/td/docs/wireless/controller/9800/technical-reference/c9800-best-practices.html).

Compare local throughput, packet loss, and latency with doors open and closed.
Use a client wired to the remote node to isolate backhaul performance from the
client WiFi link. Keep node placement fixed when comparing bands. Validate the
mesh at its intended positions before purchasing additional APs or depending
on a 6 GHz backhaul.

## Selected OpenWISP management; deployment gated

OpenWISP is selected for OpenWrt image and configuration management. Deployment is gated until calvard has a separate trusted infrastructure k3s
cluster and the gateway and mesh are stable. It is not deployed or required by
this profile; do not deploy it in erebonia's CI/development cluster. Its device
management credentials belong in the trusted infrastructure environment, with
explicitly permitted access to AP management addresses. Cluster bootstrap,
network policy, and OpenWISP deployment are future work.
Keep the controller footprint and maintenance appropriate to two or three APs and a switch; this sizing constraint does not reopen the selected management direction.
Keep direct SSH/LuCI access and operator recovery independent of the controller.

### Separate firmware from configuration

Build a pinned upstream OpenWrt sysupgrade image per hardware model with the
required packages: hardware drivers/firmware, `kmod-batman-adv`, `batctl-full`,
a mesh-capable `wpad` variant, and `openwisp-config` if enrolling the device.
Include the monitoring agent if used. The resulting image can be shared by
devices of that model; full per-device SSID/VLAN/mesh configuration does not
need to be embedded in every firmware build.

The OpenWISP agent still needs a controller URL, registration credentials,
certificate trust, and network connectivity. Provision these during initial
Ethernet enrollment, then let OpenWISP apply the operational mesh, SSID, VLAN,
and management configuration. A mesh-only device cannot fetch its first mesh
configuration over a mesh it has not joined. Factory resets and upgrades that
cannot preserve compatible configuration require the bootstrap path again.
See [agent setup](https://openwisp.io/docs/26.09/openwrt-config-agent/user/quickstart.html)
and [registration](https://openwisp.io/docs/26.09/openwrt-config-agent/user/automatic-registration.html).

Define which settings OpenWISP owns before enrolling a device. Avoid competing
flake scripts and controller templates overwriting the same settings. Retain
recovery configurations and image/package definitions in Git, with secrets
outside plaintext repository files. Prove operation with the controller offline
and manual management with the agent disabled during the pilot.

OpenWISP applies configuration and can restore a backup when its connectivity
test fails. The default test checks controller reachability; it does not prove
BATMAN transit, every VLAN, or client isolation. Add appropriate operational
checks where needed. Configuration rollback does not provide firmware rollback.
See [configuration testing](https://openwisp.io/docs/26.09/openwrt-config-agent/user/settings.html).

### Updates across critical network devices

OpenWISP uploads an image before starting sysupgrade, then waits and retries
connecting after the device reboots. A temporary outage is expected. Preserve
the compatible local mesh/management configuration during routine upgrades and
include every required package in the replacement image. Each node must be able
to rejoin the network without first fetching configuration from the controller.
Verify those properties with a single-device trial before routine rollouts.
See [upgrader options](https://github.com/openwisp/openwisp-firmware-upgrader/blob/master/openwisp_firmware_upgrader/upgraders/openwrt.py)
and [reconnection settings](https://openwisp.io/docs/26.09/firmware-upgrader/user/settings.html).

Use explicit single-device upgrades at this scale:

1. Upgrade peripheral APs individually; verify mesh membership, management,
   client connectivity, and VLAN isolation before proceeding.
2. Upgrade the Flint 2 and BT8Bridge separately. Each is critical to the office
   path; accept a maintenance outage and verify recovery before the next update.
3. Upgrade the switch in a separate window, accounting for management paths and
   any APs it powers. Keep direct recovery access available.

The documented [batch upgrade workflow](https://openwisp.io/docs/26.09/firmware-upgrader/user/quickstart.html)
allows device selection and grouping; do not assume it orders upgrades around
mesh dependencies or waits for all affected clients to recover. Controller
workers must remain running even if their network path to a device disappears.
Keep the controller's own cluster updates separate from network-device updates.

If a device does not return, OpenWISP can report failure but cannot repair the
broken management path remotely. Use wired/console recovery or the device's
supported recovery procedure; do not assume automatic firmware rollback.
[Upgrade status documentation](https://openwisp.io/docs/26.09/firmware-upgrader/user/upgrade-status.html)
describes post-flash failures and recovery investigation.
