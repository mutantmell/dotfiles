# AGENTS.md

This file is the model-neutral operating guide for AI coding agents working in this repository. `CLAUDE.md` exists only as a Claude-specific compatibility pointer; keep shared workflow guidance here.

## Repository Shape

This is a Nix flake for a homelab fleet: NixOS hosts, a router module, microVM/Incus guests, OpenWrt fleet operations, deployment scripts, and a locked-down KubeVirt dev-machine environment for AI-assisted development.

Important directories:

- `modules/` - reusable NixOS modules. Top-level modules should stay extractable and avoid project-specific host assumptions.
- `modules/common/` - project-specific coordination modules shared across hosts.
- `lib/common/data/network.nix` - network registry and host/address source of truth.
- `hosts/` - concrete host and guest configurations.
- `modules/flux/kubernetes/` owns the bootstrap objects and trusted entry point. Keep registration in `modules/flux/`. Put cluster administration under `hosts/<host>/kubernetes/infrastructure/`, scoped packages under its sibling `workloads/`, and only reusable native packages in top-level `kubernetes/`. Run `./scripts/run-checks.sh kubernetes-ownership flux-bootstrap-guards` for ownership changes. Follow the [three-layer convention](docs/design/cluster-ownership.md#three-layer-repository-layout).
- `tests/modules/` - NixOS VM integration tests.
- `tests/lib/` - pure Nix evaluation tests.
- `docs/` - current operator-facing documentation.
- `llm-notes/` - migration disposition and the operator raw-question scratchpad.
- Work tracking, future designs and current focus belong in `mutantmell-net/dotfiles` issues and milestones. See [the tracking workflow](docs/work-tracking.md) for lifecycle rules and the historical notes migration mapping, and `docs/README.md` for operator guidance.

## Work Tracking

Follow [the tracking workflow](docs/work-tracking.md) when starting, handing off or
completing work. Select ready issues within the single `Current:` milestone unless
the operator directs otherwise; check owners, PRs and recent handoffs first. Keep
status, ownership, branch/PR links, next action and acceptance evidence current.
The shared `cc` account is not an exclusive claim on work.

Routine bounded issue creation and maintenance is authorized. Preserve requirements
when splitting tasks; ask for an operator decision before dropping requirements,
changing architecture or moving work between focus milestones unless already
authorized. Keep outside-focus findings outside the active milestone. Close issues
only with verified acceptance or an established disposition; a merge does not prove
deployment or operator acceptance. Agents may implement operator-approved milestone
creation, edits, membership and focus-title changes. The operator owns deferred-work
review and confirms milestone completion and the next focus. Leave the project
board unused pending supported stable tooling.

## Build And Test Commands

Use the repo runner instead of `nix flake check`. This flake has many NixOS evaluations, and a single `nix flake check` process can accumulate enough memory to be OOM-killed.

```bash
# Format all Nix files through treefmt/alejandra.
nix fmt

# Preferred agent preflight.
./scripts/agent-preflight.sh --quick
./scripts/agent-preflight.sh --full

# Run all checks in separate Nix processes.
./scripts/run-checks.sh
./scripts/run-checks.sh -j4

# Run specific checks.
./scripts/run-checks.sh router6-firewall network-registry
nix build .#checks.x86_64-linux.<name>

# Run pure Nix eval tests directly.
nix-instantiate --eval --strict tests/lib/<file>.nix

# Run a VM test interactively.
nix build .#checks.x86_64-linux.<name>.driverInteractive
./result/bin/nixos-test-driver
```

Guest setup commands:

```bash
./scripts/setup-guest.sh <parent-hostname> <guest-name> --target root@<host-ip>
./scripts/setup-guest.sh <parent-hostname> <guest-name> --output-dir <dir>
```

## Dev-Machine Expectations

The dev-machine runs the agent in a devcontainer inside a KubeVirt VM. The VM is the primary security boundary; the inner container still keeps defense-in-depth settings where practical.

Expected capabilities:

- `/dev/kvm` is available in the devcontainer for NixOS VM tests.
- Nix sandboxing is enabled inside the devcontainer.
- Codex/bubblewrap command sandboxing should work. The devcontainer runs through rootful Podman, bind-mounts the VM host `/nix`, and uses the VM host nix-daemon for sandboxed and uid-range builds.
- `kubectl`, `virtctl`, `devpod`, and registry push tools stay on the operator side, not inside the agent container.

Smoke test after dev-machine image/runtime changes:

```bash
./scripts/dev-machine-smoke.sh
```

## Submitting Changes With Tea Fork PRs

This repo uses a Forgejo fork-and-pull workflow from the locked-down dev machine. Do not push directly to upstream `main`. The dev machine uses the scoped `cc` credentials injected by `dev-machine up`: `tea` for Forgejo PR operations, HTTPS git credentials for pushing to `cc/<repo>`, and a Woodpecker token for reading CI pipeline details.

Committing and opening a PR is the default workflow for a coherent unit of work. Work on a topic branch, push that branch to the `fork` remote, then create a PR from `cc:<branch>` to upstream `main`.

```bash
tea login

git switch -c <topic-branch>
# edit, test, commit
git push fork HEAD:<topic-branch>

tea pr create --repo <upstream-owner>/dotfiles --head cc:<topic-branch> --base main
```

The upstream is `mutantmell-net/dotfiles` following the organization transfer. The agent helpers derive the repository from the `origin`
fetch URL. `DOTFILES_FORGEJO_REPO=OWNER/REPO`
overrides helper discovery. See [the transfer checklist](docs/forgejo-org-transfer.md).
The GitHub mirror remains `mutantmell/dotfiles`; the bot fork remains `cc/dotfiles`.

Rules:

- One PR per task is the baseline; reuse the same `topic` for iterations.
- Keep upstream `origin` as fetch-only or no-push; push branches to `fork`.
- Use `tea pr create --head cc:<branch> --base main` explicitly so `tea` does not try to open `main -> main`.
- Prefer `agent-pr-create --title ... --body-file ...` inside dev-machines when opening PRs; it wraps the same explicit head/base workflow while avoiding shell newline escaping issues in Markdown bodies.
- Run `./scripts/agent-preflight.sh --quick` or the relevant targeted checks before opening/updating a PR. Use `--full` when touching shared modules, test infrastructure, network policy, deployment scripts, or dev-machine images.
- Check PR status with `agent-pr-status <pr-number>` when available.
- When CI fails, use `agent-ci-status --pr <pr-number>` and `agent-ci-logs --pr <pr-number> --tail 160` when available; these use the private Woodpecker credential provisioned by the operator, select the right Woodpecker step ID, and decode log lines.
- When a PR changes CI runner resources/images and CI behavior at the same time, keep the behavior compatible with the currently deployed runner. The resource change will not exist for the PR's own CI run until after merge and deployment.
- Routine Forgejo tracking maintenance follows the authority above. Other irreversible or outward-facing actions beyond opening/updating a PR still need human confirmation.

AGit remains available only as a fallback if the fork-and-pull path is broken:

```bash
git push origin HEAD:refs/for/main -o topic="<topic>" -o title="<title>"
git push origin HEAD:refs/for/main -o topic="<topic>" -o force-push=true
```

## Architecture Notes

Flake helpers:

- `lib.mk-nixos` builds full NixOS systems with overlays, sops-nix, impermanence, and common modules.
- `lib.mk-microvm` builds microVM guests with common modules.
- `lib.mk-incus-vm` and `lib.mk-incus-container` build Incus guests.
- Overlays expose custom packages as `pkgs.mmell.*` and shared helpers as `pkgs.mmell.lib.*`.

Network registry pattern:

```nix
net = pkgs.mmell.lib.data.network;
inherit (net.forHost "hostname") host zone;
```

Router zone model:

```nix
router6.zones.<name> = {
  icmpEcho = "enable" | "disable";
  accessTo = [ "other-zone" ];
  forwardRules.<target-zone> = [];
  inputRules = [];
};
```

Primary hosts:

- `thebeyond` - router, microVM host, impermanence, disko.
- `liberl` - NAS, ZFS/NFS, microVM host.
- `erebonia` - microVM and KubeVirt host running k3s.

## Testing Patterns

- Pass `system = "x86_64-linux"` explicitly in test configs; `builtins.currentSystem` is unavailable in pure flake eval.
- For forward-chain connectivity tests, use `ping` to avoid background listener process issues.
- Background processes in VM tests need redirected output: `cmd >/dev/null 2>&1 &`.
- Use `nc -z` for input-chain tests against running services.
- VM test machines should import `tests/lib/test-minimal-base.nix` to keep closures small.

## Secrets

Secrets are encrypted with sops-nix and age. Secret files live under `hosts/*/secrets/` and decrypt to `/run/secrets/`. Age keys live outside the repo in `.keys/` or operator secret storage. Never commit private keys or decrypted secrets.
