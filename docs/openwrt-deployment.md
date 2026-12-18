# Deploying prebuilt OpenWrt firmware

[OpenWrt fleet operations](openwrt-operations.md) covers device capture, firmware
qualification, recovery and the staged OpenWISP rollout.

The standalone SSH deployer takes a local sysupgrade image. Use a verified image
for the exact device model and hardware revision, and confirm independent recovery
access before starting. The deployer checks image compatibility with
`sysupgrade -T` and asks for confirmation before upgrading.

```bash
nix run .#openwrt-deployer -- root@DEVICE_IP /path/to/sysupgrade-image
```

Pass `--expected-sha256` with the digest from a trusted artifact record to verify
the local file before upload. Use `--expected-hostname` to verify the device
identity after reboot. Run the package without arguments to display its options.
