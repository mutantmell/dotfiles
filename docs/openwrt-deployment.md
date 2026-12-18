# Deploying prebuilt OpenWrt firmware

[OpenWrt fleet operations](openwrt-operations.md) covers device capture, firmware
qualification, recovery and the staged OpenWISP rollout.

Use a verified sysupgrade image for the exact device model and hardware revision.
Confirm independent recovery access before starting. The deployer connects as
root and prompts before uploading the image.

```bash
nix run .#openwrt-deployer -- DEVICE_IP /path/to/sysupgrade-image
```

The deployer performs a clean upgrade with `sysupgrade -n`. Only the allowlisted
Dropbear host keys are carried forward. The new image must provide the UCI
configuration, authorized client keys, and credentials needed after reboot.

The same command supports noninteractive deployment when the image supplies a
build ID in `/etc/mmell-build-id`:

```bash
nix run .#openwrt-deployer -- 10.97.10.10 ./sysupgrade.bin \
  --ci \
  --known-hosts ./openwrt-known-hosts \
  --ssh-key ./deploy-key \
  --ssh-port 22 \
  --expected-sha256 0123456789abcdef... \
  --expected-hostname bobcat \
  --expected-build-id 0123456789abcdef... \
  --verify-command 'fw4 check' \
  --json
```

`--ci` is deliberately separate from `--force`. It disables interactive SSH
authentication and requires a caller-provided `known_hosts` file with strict
checking plus an expected artifact SHA-256. The tool verifies that digest both
before and after upload, serializes deployments to a target on the local runner,
validates the image with `sysupgrade -T`, confirms that sysupgrade started,
performs a clean desired-state upgrade (`sysupgrade -n`), proves that the kernel
boot ID changed, and then runs identity and health checks. CI mode requires the
hostname, build ID, and at least one health check in addition to trust and digest
inputs.
Before upgrading, the deployer creates an on-device archive containing only
regular, non-symlink Dropbear Ed25519, ECDSA, and RSA host-key files from an
explicit allowlist. `sysupgrade` restores that narrow archive while discarding
all other writable configuration. Host private keys never leave the device;
authorized client keys, UCI state, and credentials come from the new image.
Distinct exit codes identify digest (3), lock (4), upgrade (5), offline (6),
online (7), identity (8), and health-check (9) failures.
