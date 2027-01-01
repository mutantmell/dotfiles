# BPI-R4 pilot

The BE14 provides three WPA3-SAE test SSIDs (`r4-pilot-2g`, `r4-pilot-5g`,
and `r4-pilot-6g`) and optional 5 GHz SAE 802.11s backhaul. Track pilot
acceptance in [issue #309](https://forgejo.internal/mutantmell-net/dotfiles/issues/309).

## Image and recovery

On an ARM-capable builder, build the image with:

```bash
nix build .#nixosConfigurations.bpi-r4-pilot.config.system.build.sdImage
```

The result is `result/sd-image/bpi-r4-pilot.img.zst`. Flash the decompressed disk
image to a verified spare microSD, then select SD boot and attach 3.3 V serial
at 115200 baud. Keep a separate boot-tested vendor recovery card. The image has
a 1 GiB tmpfs root and an 8 GiB ext4 partition for `/persist`, the Nix store,
and extlinux generations. If more space is needed for updates, grow the final
partition and its filesystem offline.

## Copper ports

| Linux name | Role                                     | Connection               |
| ---------- | ---------------------------------------- | ------------------------ |
| `wan`      | BATMAN V hard interface, MTU 1536        | thebeyond's BATMAN port  |
| `lan1`     | Tagged VLAN trunk                        | Arteria's switch         |
| `lan2`     | Unused                                   | Leave disconnected       |
| `lan3`     | Isolated SSH recovery, `192.168.77.1/24` | Direct laptop connection |

For the first boot, connect only `lan3`. The SD device tree has no `lan4`.
Verify the jack mapping with `ip -br link` as you connect one cable at a time.
Use the same image at either site and connect the appropriate uplink.
The `wan` jack carries BATMAN frames even on the wired-only image.

Set a static address such as `192.168.77.2/24` on the attached computer and
use the repository's deploy key or an admin certificate. A root console password hash is
optional and can be supplied offline via `/persist/secrets/root-password`.
The default `lan1` trunk expects tagged Ethernet. Verify port names and
switch VLAN membership before connecting it to production. The test SSIDs
use the guest VLAN. For a wired bench uplink, add `"untrusted"` to
`transitVlans` in `hosts/bpi-r4-pilot/network.nix` and allow the guest VLAN
on the switch port. Provide DHCP and RA on the client VLAN upstream.

## Kernel and BE14 checks

The pilot pins the MT7996 firmware, keeps unused clocks enabled and reserves
256 MiB of contiguous memory (CMA). It enables verbose console logging,
loads MMC, PCIe and NVMe drivers early and loads the Ethernet driver before
SFP probing. The board boots from microSD. NVMe is optional. The kernel enables
`NL80211_TESTMODE` as an experimental workaround for reported radio lockups.
Keep the serial log during boot and collect these checks as root:

```bash
cat /proc/cmdline
grep '^Cma' /proc/meminfo
lspci -nnk
iw phy
iw reg get
modprobe --show-depends sfp
modprobe --show-depends mt7996e
cat /sys/module/mt7996e/parameters/wed_enable
journalctl -b -k | grep -Ei 'mt7996|mtk.*wed|firmware|ramoops|pcie|mmc|cma'
journalctl -b -u systemd-pstore
```

Expect `clk_ignore_unused cma=256M mt7996e.wed_enable=1` on the command
line and `Y` in the module parameter. This confirms the request for Wireless
Ethernet Dispatch (WED). The driver can continue if attachment fails. Check
for MTK WED WO firmware messages and inspect the rings with debugfs mounted:

```bash
for ring in /sys/kernel/debug/wed*/{txinfo,rxinfo}; do
  [ -r "$ring" ] || continue
  echo "$ring"
  cat "$ring"
done
```

On this kernel an unattached WED engine can return empty output. After
enabling the test SSIDs, compare nonempty ring data before and during a
bidirectional client transfer. Record any stalls, firmware resets and
throughput alongside the serial logs. A wired-only boot cannot establish
Wi-Fi throughput or BATMAN acceleration. For a controlled comparison,
change only `mt7996e.wed_enable=1` to `mt7996e.wed_enable=0` in the pilot
configuration and boot the rebuilt generation. Keep the same firmware,
channels and client positions.

## Provision the SOPS identity

After flashing the base image, mount its ext4 partition labeled
`BPI-R4-PERSIST` on a trusted operator workstation. Verify that the mount
belongs to the pilot card. Generate a dedicated host identity, back it up to
Passage, and install it before the first boot. Run these commands as the
operator, using `sudo` only for writes to the mounted card.

```bash
(
  set -eu
  umask 077
  card=/mnt/bpi-r4-persist  # Verified mount point of the SD partition.
  test "$(findmnt --mountpoint "$card" --noheadings --output LABEL)" = BPI-R4-PERSIST
  sudo test ! -e "$card/var/lib/sops-nix/key.txt"
  key_dir=$(mktemp -d "${XDG_RUNTIME_DIR:?}/bpi-r4-age.XXXXXX")
  trap 'rm -f "$key_dir/age.key"; rmdir "$key_dir"' EXIT

  age-keygen -pq -o "$key_dir/age.key"
  passage insert -m hosts/bpi-r4-pilot/age.key < "$key_dir/age.key"
  sudo install -d -m 0700 -o root -g root "$card/var/lib/sops-nix"
  sudo install -m 0400 -o root -g root \
    "$key_dir/age.key" "$card/var/lib/sops-nix/key.txt"
  age-keygen -y "$key_dir/age.key"
)
```

Use the printed public recipient and the admin recipient to encrypt
`wireless.sops.yaml`. Follow the [repository SOPS conventions](secrets.md)
for the recipient rule. For a reflash, restore the same identity from
`passage show hosts/bpi-r4-pilot/age.key` into a private temporary file and
install it at the same path. Use a different identity for each board. Unmount
the card before removing it.

At runtime, SOPS reads `/persist/var/lib/sops-nix/key.txt` directly. Keep
the private identity off the builder and out of the flake and Nix store.
An SD card containing the identity and encrypted secrets grants access to
those secrets to anyone who can read the card. Treat a lost card as a
credential compromise and rotate the affected wireless passphrases.

## Wireless settings and secrets

Save the wireless settings outside the checkout as `/path/to/wireless.nix`.
Use the installation country and match the primary channel and mesh ID to
the peer for live transit.

```nix
{
  countryCode = "GB";
  meshId = "bench-mesh";
  meshChannel = 36;
  secretsFile = ./wireless.sops.yaml;
}
```

Omit `meshId` for AP-only testing. Choose a permitted 5 GHz primary channel
from 36, 40, 44, or 48. The AP and mesh share that HE80 channel.

On the base image, use `iw phy` to check that the BE14 is `phy0` and lists
2.4, 5, and 6 GHz. Set `wiphyIndex` in `wireless.nix` if the index differs.

The SOPS-encrypted YAML needs `bpi-r4-client-password` for the three test
SSIDs and `bpi-r4-mesh-password` when mesh is configured. Both values are
single-line passphrases. Use the existing peer's SAE passphrase for
interoperability.

From the repository root, build with the wireless configuration:

```bash
nix build --impure --expr '
  let
    flake = builtins.getFlake ("path:" + toString ./.);
    pilot = flake.nixosConfigurations.bpi-r4-pilot.extendModules {
      modules = [
        (import ./hosts/bpi-r4-pilot/radio.nix (import /path/to/wireless.nix))
        {
          nixpkgs.hostPlatform = "aarch64-linux";
          nixpkgs.buildPlatform = "x86_64-linux";
        }
      ];
    };
  in pilot.config.system.build.sdImage
'
```

The platform settings cross-build from x86_64. Omit that module on a native
ARM builder. Omit the radio module to cross-build the wired-only base image.

For an existing SD card, replace `pilot.config.system.build.sdImage` with
`pilot.config.system.build.toplevel` in that command. Then copy the closure
and activate it from the connected recovery laptop:

```bash
system_path=$(readlink -f result)
nix copy --to ssh-ng://root@192.168.77.1 "$system_path"
ssh root@192.168.77.1 \
  "nix-env --profile /nix/var/nix/profiles/system --set '$system_path' &&
   '$system_path/bin/switch-to-configuration' switch"
```

After activating the wireless generation, check
`systemctl status sops-install-secrets.service` on the R4.

## BATMAN validation

Check that `batctl meshif bat0 interface` lists `wan` and that
`ip link show wan` reports MTU 1536. An unplugged link can be inactive.
With wireless mesh enabled, `r4-mesh` joins the same `bat0` with the same
MTU and native 802.11s forwarding disabled. Ordinary tagged
Ethernet on the trunk is bridged per VLAN to `bat0`, including Arteria's
transit VLAN 255. Keep only one path between the same bridge domains during
the swap. Verify the mesh peer, BATMAN neighbor, VLAN membership and traffic
before using the R4 for live transit.

```bash
iw dev r4-mesh get mesh_param mesh_fwding
iw dev r4-mesh station dump
batctl meshif bat0 interface
batctl meshif bat0 neighbors
bridge link
```

See [Arteria gateway](arteria-gateway.md) for transit and recovery procedures.
