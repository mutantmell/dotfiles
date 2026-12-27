# Move cert-manager to Flux on Erebonia

For the existing cluster, use **select staging → retire the k3s writers →
activate staging → verify admission → adopt**. NixOS leaves sequencing to the
operator. **Do not run a normal switch to the branch tip.** Keep the
pilot running throughout.

| Generation | Commit     | What changes                                                                                                       |
| ---------- | ---------- | ------------------------------------------------------------------------------------------------------------------ |
| Stage      | `e28feccb` | Drop the old chart and issuer inputs. Supply [RBAC and admission](../kubernetes/bootstrap/erebonia/platform.yaml). |
| Adopt      | `9414ddc5` | Add only the [cert-manager and issuer roots](../kubernetes/bootstrap/erebonia/roots.yaml).                         |

Use these [PR #396](https://forgejo.internal/mutantmell-net/dotfiles/pulls/396)
commits even if newer documentation is available. For a
[blank cluster or disposable rehearsal](operations/cert-manager-checks.md#other-installations)
use the separate instructions. If interrupted, [assess ownership before resuming](operations/cert-manager-recovery.md).

## 1. Prepare both systems

Run as root in Bash on Erebonia from `/etc/nixos`. Keep this
shell open. Run commands separately and stop on errors. Have Git, Nix,
jq, Helm and cmctl available. Use a console
independent of Kubernetes, retain this guide off-host and save dev-machine
work elsewhere. A host reboot or guest recreation can lose ephemeral scratch.

After merge, fetch upstream and build both clean commits with independent
GC roots. Keep the worktrees and result links until recovery inputs are
secured. The directory below must be new and outside the checkout.

```bash
STAGED_REV=e28feccbb24a70830e95c1c4a75d4f8f501bbdbd
ADOPTION_REV=9414ddc5f2d3e13134d4baa4457bfc9dfcd84b19
work=/persist/cert-manager-cutover
(
  set -euo pipefail
  mkdir -m 700 "$work"
  git fetch https://forgejo.internal/mutantmell-net/dotfiles.git refs/heads/main
  for rev in "$STAGED_REV" "$ADOPTION_REV"; do
    git merge-base --is-ancestor "$rev" FETCH_HEAD
    git worktree add --detach "$work/$rev" "$rev"
    (
      cd "$work/$rev"
      nix flake metadata --json | jq -e --arg rev "$rev" '.revision == $rev'
      nix build .#nixosConfigurations.erebonia.config.system.build.toplevel \
        --out-link "$work/system-$rev"
    )
  done
  git diff --exit-code "$STAGED_REV" "$ADOPTION_REV" -- kubernetes \
    ':(glob)**/.sourceignore' ':(glob)**/.gitattributes'
)
```

```bash
STAGED_SYSTEM=$(readlink -e "$work/system-$STAGED_REV")
ADOPTION_SYSTEM=$(readlink -e "$work/system-$ADOPTION_REV")
cd "$work/$STAGED_REV"
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
```

After a reboot, restore `STAGED_REV`, `ADOPTION_REV` and `work`, repeat only
the second block and return to the checkout for the current phase.

Complete the [preflight and guest baseline](operations/cert-manager-checks.md#before-cutover).
Freeze unrelated changes and automatic updates before taking the final
backup. Require operator approval, a tested off-host restore, verified
artifacts and healthy consumers.

## 2. Select staging for the next boot

This changes the boot default immediately. Keep the running system in
place for retirement. Confirm the default entry points to `$STAGED_SYSTEM`
and there is no conflicting one-shot selection. Check both profile and menu
even after a failed rebuild.

```bash
(
  set -euo pipefail
  test "$(git rev-parse HEAD)" = "${STAGED_REV:?}"
  dirty=$(git status --porcelain)
  test -z "$dirty"
  test -x "${STAGED_SYSTEM:?}/bin/switch-to-configuration"
  nixos-rebuild boot --flake .#erebonia
  test /nix/var/nix/profiles/system -ef "$STAGED_SYSTEM"
  bootctl status
  bootctl list
)
```

## 3. Retire the two k3s writers once

From the **operator workstation**, in the reviewed checkout containing
[the SSH command](../scripts/retire-cert-manager.sh), run the check. After
verifying the backup and staging boot entry, explicitly approve retirement
with the second command. It repeats preflight before making changes.

```bash
./scripts/retire-cert-manager.sh
./scripts/retire-cert-manager.sh --apply
```

The command stops before activating staging. Keep the temporary Kubernetes
guard in place. On failure or disconnection **stop** and inspect
[retirement state](operations/cert-manager-retirement.md) before resuming.
Never boot a legacy generation or rerun its tmpfiles after retirement.

## 4. Activate staging in place

Preview first. Stop on any unexpected operation, especially a restart of
k3s, networking, storage, VM or container services. If downtime is approved
instead, reboot into the selected generation and verify the booted and
running closures. This alternative applies to both activations.

```bash
test /nix/var/nix/profiles/system -ef "${STAGED_SYSTEM:?}" &&
  "$STAGED_SYSTEM/bin/switch-to-configuration" dry-activate
```

After reviewing the preview, activate the already selected closure.
`test` changes the running system. The boot default set above persists.

```bash
test /nix/var/nix/profiles/system -ef "${STAGED_SYSTEM:?}" &&
  "$STAGED_SYSTEM/bin/switch-to-configuration" test &&
  test /run/current-system -ef "$STAGED_SYSTEM"
```

Recheck [guest continuity](operations/cert-manager-checks.md#guest-continuity),
legacy writer absence and unchanged release health. **Stop here until the
[staging checks](operations/cert-manager-checks.md#staging-checks) pass.**
The two roots must still be absent. Do not restart k3s to force publication.

## 5. Adopt the release and issuer

After approval, select the adoption commit. An unexpected reboot can now
publish both roots. Verify the menu again against `$ADOPTION_SYSTEM`.

```bash
cd "$work/$ADOPTION_REV"
(
  set -euo pipefail
  test /run/current-system -ef "${STAGED_SYSTEM:?}"
  test "$(git rev-parse HEAD)" = "${ADOPTION_REV:?}"
  dirty=$(git status --porcelain)
  test -z "$dirty"
  test -x "${ADOPTION_SYSTEM:?}/bin/switch-to-configuration"
  nixos-rebuild boot --flake .#erebonia
  test /nix/var/nix/profiles/system -ef "$ADOPTION_SYSTEM"
  bootctl status
  bootctl list
)
```

Preview adoption and apply the same restart checks as for staging.

```bash
test /nix/var/nix/profiles/system -ef "${ADOPTION_SYSTEM:?}" &&
  "$ADOPTION_SYSTEM/bin/switch-to-configuration" dry-activate
```

Only after a successful review, activate adoption.

```bash
test /nix/var/nix/profiles/system -ef "${ADOPTION_SYSTEM:?}" &&
  "$ADOPTION_SYSTEM/bin/switch-to-configuration" test &&
  test /run/current-system -ef "$ADOPTION_SYSTEM"
```

## 6. Verify and schedule the reboot

Run the [acceptance checks](operations/cert-manager-checks.md#acceptance).
Require both roots Ready at `$ADOPTION_REV`, an upgrade in the original
Helm history, stable identities, successful issuance and renewal, and
working guests. Record results and any pending reboot in [#387](https://forgejo.internal/mutantmell-net/dotfiles/issues/387).
If anything fails, [recover under Flux](operations/cert-manager-recovery.md).

Keep the guard until guest interruption is acceptable. At the scheduled
window save work off-host again, confirm the default still selects the
adopted generation and repeat the checks. With approval remove the guard
from the adoption checkout, then reboot into that same generation.

```sh
k3s kubectl delete -f docs/operations/retire-cert-manager.yaml
```

Verify the booted closure, absent legacy writers, Git reconciliation,
identities, consumers and renewal again. Obtain operator acceptance before
lifting the freeze. The detached worktrees leave `/etc/nixos` unchanged.
Before any later rebuild there, select a reviewed Flux-owned revision.
Use reviewed roll-forward changes for repairs.
