# Secrets Management

Host secrets are managed with [sops-nix](https://github.com/Mic92/sops-nix). Host secret
files are encrypted with [age](https://age-encryption.org/) and live under
`hosts/*/secrets/` or the corresponding guest directory. Decryption rules are in `.sops.yaml` at the repo root.

Recipients use age's **native hybrid post-quantum** scheme (ML-KEM-768 + X25519,
recipient format `age1pq1…`, identity format `AGE-SECRET-KEY-PQ-1…`). This is
decrypted by stock sops (≥ 3.12, which vendors age ≥ 1.3) with no plugin. See
[`host-identity.md`](host-identity.md) for how the PQC key relates to the host's
(still Ed25519) SSH identity.

---

## How It Works

Each host secrets file is encrypted to **two recipients**:

1. **Admin key** (`admin`) — a personal PQC age identity held off-host, in `passage`
   at `sops/key`. It lets the operator edit any secret from the workstation without
   booting the target host. `sops` loads it at invocation time via
   `home.sessionVariables.SOPS_AGE_KEY_CMD = "passage show sops/key"` (set in
   `home/hosts/edith.nix`) — there is no admin identity file at rest on the
   workstation.
2. **Host key** (`sv_<host>`) — a dedicated PQC age identity generated per host.
   The running system decrypts secrets at boot via sops-nix.

`sops-nix` reads the host's private identity at runtime via `age.keyFile` in each
host's `sops.nix` (it does **not** derive the recipient from the SSH host key — that
coupling was removed in the PQC migration). The identity file path follows a fixed
convention:

| Host type                 | `age.keyFile` path                  | How it gets there                                                                         |
| ------------------------- | ----------------------------------- | ----------------------------------------------------------------------------------------- |
| Bare-metal (impermanence) | `/persist/var/lib/sops-nix/key.txt` | Placed by `deploy-nixos-anywhere.sh` via `--extra-files`; on `/persist` (`neededForBoot`) |
| microVM / Incus guest     | `/static/var/lib/sops-nix/key.txt`  | On the parent at `/persist/guests/<g>/static/…`, exposed via the virtiofs `/static` share |
| arcus (no impermanence)   | `/var/lib/sops-nix/key.txt`         | Persists directly on its normal root filesystem                                           |

Each host's PQC identity is backed up in `passage` at `hosts/<host>/age.key`
(the admin identity's source of truth is `passage:sops/key` itself).

### Generating a host identity

`scripts/deploy-nixos-anywhere.sh` (bare-metal) and `scripts/setup-guest.sh`
(guests) generate the PQC identity automatically:

```bash
age-keygen -pq -o age.key      # private identity (AGE-SECRET-KEY-PQ-1…)
age-keygen -y age.key          # derive the age1pq1… recipient
```

They store it in `passage` and place it at the path above. To re-key an existing
host manually, generate a new identity, replace its `&sv_<host>` recipient value in
`.sops.yaml`, run `sops updatekeys` on that host's secret files, and ship the new
key file.

### Encrypting / editing a secrets file

`.sops.yaml` creation rules control which recipients are used per path. Always let
sops select recipients automatically from `.sops.yaml`:

```bash
# Edit existing:
sops hosts/<host>/secrets/secrets.yaml

# Create new (creation rule must already exist in .sops.yaml):
sops hosts/<host>/secrets/secrets.yaml
```

After changing a recipient in `.sops.yaml`, re-key the affected files:

```bash
sops updatekeys hosts/<host>/secrets/secrets.yaml
```

### Adding a new host

1. Add a `&sv_<host>` anchor and a `creation_rule` for its secrets path to
   `.sops.yaml` (see below). The deploy scripts populate the anchor value with the
   generated recipient.
2. Deploy with `deploy-nixos-anywhere.sh` (bare-metal) or `setup-guest.sh` (guest) —
   the PQC identity is generated, backed up to passage, and placed on the host.
3. Encrypt the secrets file: `sops hosts/<host>/secrets/secrets.yaml`.

---

## Recipient Registry

`.sops.yaml` is the **authoritative registry** of recipients and creation rules —
it is not duplicated here (the PQC recipients are ~600-character `age1pq1…` strings).

- The `keys:` section declares each anchor: `&admin` (the workstation/admin
  identity), one `&sv_<host>` per host and `&flux_<host>` per enrolled cluster.
- Each `creation_rule` maps a secrets path to the authorized admin and host or cluster recipients.

To see the current set:

```bash
grep -E '&(admin|sv_|flux_)' .sops.yaml      # anchors
grep path_regex .sops.yaml             # creation rules
```

A host's per-host secret inventory lives alongside its config (`hosts/<host>/secrets/`
and the `sops.secrets`/`sops.templates` declarations in that host's modules) — those
are the source of truth for _what_ each host decrypts.

---

## Notes

- **Admin key recovery.** The admin PQC identity lives only in `passage:sops/key`
  (no plaintext at rest). Losing it means losing the ability to edit any secret
  off-host; each host can still decrypt its own secrets with its `age.keyFile`
  identity. Treat passage-store availability as load-bearing (it already is for
  PKI CA keys, disk keys, etc.).
- **Lost host identity.** Restore from `passage:hosts/<host>/age.key`, or generate a
  new identity and re-key that host's files (see "Generating a host identity").
- **No mixed-recipient files.** age refuses to encrypt one file to both classical
  X25519 and PQ recipients; every secrets file is fully PQ. This was the invariant
  that made the SSH-key → PQC migration safe.

## Flux cluster identities

Each enrolled cluster uses a separate PQ age identity. The host unlocks
the bootstrap key through sops-nix. Flux decrypts Kubernetes Secrets from Git
with its own identity. The cluster cannot use that identity to decrypt host
files. Keep the Flux namespace, controllers, trusted Kustomizations and
datastore backups restricted. SOPS protects Git contents, while Kubernetes
stores decrypted Secrets and the cluster key.

### Enroll an existing Erebonia

Run on the operator workstation from a checkout with this support. Use
a writable Passage store and the admin SOPS identity as above. This needs
Linux tmpfs at `/dev/shm`, age with `-pq`, SOPS with PQ support, jq and Passage.

```bash
./scripts/setup-flux-secrets.sh erebonia
git add .sops.yaml hosts/erebonia/secrets/flux.yaml
git diff --cached -- .sops.yaml hosts/erebonia/secrets/flux.yaml
```

There are no plaintext fields to fill in. The script generates or reuses
`clusters/erebonia/age.key` in Passage, verifies the admin can decrypt
the result and prepares two files for review.

- `.sops.yaml` registers the public `&flux_erebonia` recipient. The rule for
  `hosts/erebonia/kubernetes/**/*.sops.yaml` encrypts `data` and `stringData`
  to the admin and cluster, leaving metadata visible to Kustomize.
- `hosts/erebonia/secrets/flux.yaml` holds `flux-age-key` encrypted to the
  admin and host. This file enables bootstrap once tracked. For another
  host, wire the file and restart unit as in [Erebonia](../hosts/erebonia/sops.nix).

Publish both files together through review. Select the merged revision
in the wrapper flake and run `nixos-rebuild switch` on Erebonia. Leave
`/persist/var/lib/sops-nix/key.txt` unchanged. No manual key copy is needed.
sops-nix writes `/run/secrets/flux-age-key` mode 0400. The bootstrap unit
publishes it after the Operator namespace exists, retries failed delivery
and checks every 15 minutes. A successful oneshot can appear inactive.

```bash
systemctl show flux-sops-age.service -p Result -p ExecMainStatus
kubectl -n flux-system get secret sops-age -o json | jq -e '.data | keys == ["identity.agekey"]'
```

### Enroll a workload

Create an encrypted Kubernetes Secret with the `.sops.yaml` suffix inside
the workload package. Use `sops edit` or pipe a Secret from a trusted source
to `sops encrypt --filename-override "$destination" --input-type yaml --output-type yaml /dev/stdin`
so SOPS selects the workload rule. Save only ciphertext in the checkout.
Include it in the native package, grant scoped Secret reconciliation and
set the following on the owning Flux Kustomization in `flux-system`.

```yaml
spec:
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

Keep decryption selection in trusted infrastructure. The publisher must
never gain access to the bootstrap Secret. Existing Woodpecker credentials
continue to use their current delivery path until a separate migration.

### Recovery and verification

Rerunning the helper checks the existing identity. If the Passage backup
is missing, restore it before proceeding. With the admin identity, recover
a missing entry from the **existing** encrypted bootstrap file after
confirming the recipient matches the registry. Avoid terminal output of
the private key. Restore the original identity when replacing a node.
Changing the encrypted bootstrap key restarts the unit. Before rotating,
plan recipient changes and re-encryption of every affected workload.
Disabling the service leaves the Kubernetes Secret in place.

Run `./scripts/run-checks.sh flux-sops-onboarding kubernetes-ownership flux-bootstrap-guards`
and `nix build .#flux-sops` for disposable onboarding and VM decryption tests.
