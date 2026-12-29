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

Each enrolled cluster uses a separate PQ age identity installed directly
on the bootstrap host. Keep this identity outside SOPS, independent of the
host key. Flux decrypts Kubernetes Secrets from Git with the cluster identity.
Restrict the Flux namespace, controllers and datastore backups. SOPS protects
Git contents, while Kubernetes stores decrypted Secrets and the cluster key.

### Enroll an existing Erebonia

Run on the operator workstation from a checkout with this support. Use
a writable Passage store, Linux tmpfs at `/dev/shm`, age with `-pq`, SOPS
with PQ support and jq. Verify the host SSH key before using `--target`.

```bash
./scripts/setup-flux-secrets.sh erebonia --target root@erebonia.internal
git add .sops.yaml
git diff --cached -- .sops.yaml
```

There are no plaintext fields to fill in. The script generates or reuses
`clusters/erebonia/age.key` in Passage. The SSH step verifies the hostname
and persistent mount, then installs the key directly as root at
`/persist/var/lib/sops-flux/age.key`, mode 0400 inside a 0700 directory. Repeating
the command checks the same key. Omitting `--target` prepares only the
Passage backup and public registry.

The helper verifies the cluster recipient against `&flux_erebonia` in
`.sops.yaml` or registers it on first enrollment. The rule for
`hosts/erebonia/kubernetes/**/secrets/*.sops.yaml` encrypts `data` and `stringData`
to the admin and cluster. Keep sensitive values out of metadata, which
stays visible to Kustomize. Verify the effective rule for the workload's
actual path, especially if another creation rule matches a subdirectory.

Enable delivery on the bootstrap server by setting the private key path
as in [Erebonia’s host configuration](../hosts/erebonia/k3s/default.nix).

```nix
services.flux.sops.ageKeyFile = "/persist/var/lib/sops-flux/age.key";
```

Publish the reviewed registry, select the merged revision in the wrapper
flake and run `nixos-rebuild switch` on Erebonia. Leave the host identity at
`/persist/var/lib/sops-nix/key.txt` unchanged. The bootstrap unit reads only
the configured key file. Run onboarding before the first switch because a
different valid PQ key can be published if the Secret is absent. Once the
Operator namespace exists, the unit creates `flux-system/sops-age` if missing
and verifies the stored Secret against the file. It retries failures and checks every 15 minutes. A successful
oneshot can appear inactive.

```bash
systemctl show flux-sops-age.service -p Result -p ExecMainStatus
kubectl -n flux-system get secret sops-age -o json | jq -e '.type == "Opaque" and (.data | keys == ["identity.agekey"])'
```

### Enroll a workload

Create an encrypted Kubernetes Secret with the `.sops.yaml` suffix inside
the workload package’s `secrets/` directory, for example
`hosts/erebonia/kubernetes/workloads/woodpecker-agent/secrets/agent.sops.yaml`.
Use `sops edit` or pipe a Secret from a trusted source
to `sops encrypt --filename-override "$destination" --input-type yaml --output-type yaml /dev/stdin`
so SOPS selects the workload rule. Save only ciphertext in the checkout.
Include it in the native package. Grant the publisher access to the named
workload Secret in its destination namespace. Keep `spec.serviceAccountName`
on the owning Flux Kustomization in `flux-system` and add the following field.

```yaml
spec:
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

Keep decryption selection in trusted infrastructure. The controller reads
the bootstrap key. Check that the publisher cannot read it directly. For
example, this command should print `no` for the Woodpecker worker publisher.

```bash
kubectl -n flux-system auth can-i get secret/sops-age \
  --as=system:serviceaccount:flux-system:publish-woodpecker-worker
```

Run `./scripts/run-checks.sh kubernetes-ownership` before publishing. It
checks workload Secret payloads and recipient metadata, renders the packages,
and uses public keys to test SOPS rule selection. It cannot authenticate
ciphertext or verify that a private key works. Confirm the owning
Kustomization reconciles the intended revision after deployment.

### Transfer Woodpecker credentials to Flux

Keep the current shared token. Leave the Saint-Arkh server, its Forgejo
credentials and the Flux identity unchanged. The Kubernetes agent takes the
token directly. The new KubeVirt worker receives only an `agent.env` file on a
read-only Secret disk. Systemd reads this file as root before starting the
unprivileged agent. Local CI jobs still share the agent's user and trust boundary.

#### Populate both encrypted files before merge

Run from the PR checkout on Edith with the admin SOPS identity and verified
root SSH access to Erebonia. Both files use `stringData`, so `sops edit`
shows readable values. The agent takes the plain token and the worker takes
a single `WOODPECKER_AGENT_SECRET=<token>` line with a final newline.
The substitution opt-out keeps literal dollar expressions intact. The commands
below preserve the agent token exactly. Only the worker strips trailing line
feeds before writing the environment line. Leave shell tracing off. The old cloud-init Secret
is unnecessary for the copy.

```bash
(
  set -euo pipefail
  root=hosts/erebonia/kubernetes/workloads
  agent=$root/woodpecker-agent/secrets/agent.sops.yaml
  worker=$root/woodpecker-worker/secrets/agent.sops.yaml
  ssh root@erebonia.internal k3s kubectl -n woodpecker-system get secret woodpecker-agent-secret -o json |
    jq -ec '.data.WOODPECKER_AGENT_SECRET | @base64d |
      select(sub("\n+$"; "") | length > 0 and (test("[\r\n]") | not))' |
    sops set --value-stdin "$agent" '["stringData"]["WOODPECKER_AGENT_SECRET"]'
  sops decrypt --output-type json "$agent" |
    jq -ec '.stringData.WOODPECKER_AGENT_SECRET | sub("\n+$"; "") |
      "WOODPECKER_AGENT_SECRET=\(.)\n"' |
    sops set --value-stdin "$worker" '["stringData"]["agent.env"]'
)
```

Verify the two files against the live agent. Expect `true` before committing
the two ciphertext files and merging. CI cannot verify their contents.

```bash
(
  set -euo pipefail
  root=hosts/erebonia/kubernetes/workloads
  {
    ssh root@erebonia.internal k3s kubectl -n woodpecker-system get secret woodpecker-agent-secret -o json
    sops decrypt --output-type json "$root/woodpecker-agent/secrets/agent.sops.yaml"
    sops decrypt --output-type json "$root/woodpecker-worker/secrets/agent.sops.yaml"
  } | jq -se '(.[0].data.WOODPECKER_AGENT_SECRET | @base64d) as $token |
    ($token | sub("\n+$"; "")) as $line |
    length == 3 and ($line | length > 0) and
    .[1].stringData == {"WOODPECKER_AGENT_SECRET": $token} and
    ($token | @base64) == .[0].data.WOODPECKER_AGENT_SECRET and
    .[2].stringData == {"agent.env": "WOODPECKER_AGENT_SECRET=\($line)\n"}'
)
```

#### Switch and replace the worker

Stage the merged revision with the wrapper flake and `nixos-rebuild build`.
Pause scheduling and **drain both backends** before `nixos-rebuild switch`.
The new image triggers a k3s restart and the old guest requires cloud-init.
After switching, confirm both roots are Ready at the merged revision and the
Secrets carry their respective Kustomization labels. Check the VM template
references the new Secret and the new disk image before replacing the running
instance. Run these commands on Erebonia.

```bash
kubectl -n flux-system get kustomizations woodpecker-agent woodpecker-worker
kubectl -n woodpecker-system get secret woodpecker-agent-secret -L kustomize.toolkit.fluxcd.io/name
kubectl -n woodpecker-ci-workers get secret woodpecker-ci-worker-secret -L kustomize.toolkit.fluxcd.io/name
kubectl -n woodpecker-ci-workers get vm woodpecker-ci-worker -o json |
  jq '.spec.template.spec.volumes'
```

If the old instance still runs, replace only the drained worker VMI. This
discards its scratch disk. KubeVirt recreates it from the updated VM.

```bash
kubectl -n woodpecker-ci-workers delete vmi woodpecker-ci-worker
kubectl -n woodpecker-ci-workers get vmi -w
```

Require Ready, the new Secret volume on the VMI, agent registration on
Saint-Arkh and a successful [manual pipeline on both backends](ci-handoff.md#rollout).
If adoption fails, keep the lanes drained, preserve the old Secret, and
repair the image, Secret or Flux root before another replacement.

Once both lanes pass and the old guest is retired, delete the unreferenced
Secret on Erebonia with `kubectl -n woodpecker-ci-workers delete secret woodpecker-ci-worker-cloud-init`.
Because the host no longer publishes it, older generations need that Secret
restored to boot the previous worker image. On the workstation remove only the
obsolete host copy in a follow-up commit with
`sops unset hosts/erebonia/secrets/k3s-ca.yaml '["woodpecker-agent-secret"]'`.
Keep the CA keys and server token. Removal does not erase Git history.
For a new credential follow the [rotation procedure](ci-handoff.md#later-rotations).

### Recovery and verification

Rerunning the helper checks the existing identity and refuses to replace a
different key. If the Passage entry is missing, restore it from backup before
proceeding. Preserve the cluster identity independently when replacing a node.
To repair a lost key on a running host, rerun the same `--target` command
and restart `flux-sops-age.service`. If the Kubernetes Secret is missing,
restarting the unit recreates it from the verified host identity.

The unit rejects a conflicting Secret. Check its type and key names using
the command above, identify the other writer and verify the host identity
against the reviewed recipient before replacing anything. A failed check
leaves the existing Secret available to Flux. Treat unexpected identities
as a reason to investigate access to the namespace. Before rotating, plan
recipient changes and re-encryption of every affected workload.
Disabling the service leaves the Kubernetes Secret and host key in place.

Run `./scripts/run-checks.sh flux-sops-onboarding kubernetes-ownership flux-bootstrap-guards`
and `nix build .#flux-sops` for disposable onboarding and VM decryption tests.
