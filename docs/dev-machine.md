# Dev Machine

The dev-machine is an ephemeral KubeVirt VM that runs a DevPod-managed devcontainer for AI-assisted development. The VM is the primary security boundary; the inner container still keeps defense-in-depth settings where they do not break the workflow.

## Lifecycle

Operator-side commands are provided by the standalone `dev-machine` package. Home Manager's `programs.dev-machine` module installs that package and writes `$XDG_CONFIG_HOME/dev-machine/config.json`. These commands run on the operator workstation, not inside the agent devcontainer.

```bash
# Create or recreate a dev-machine for a repo. Omitting the repo uses the current checkout's origin.
dev-machine up [<repo-url-or-path>] [--name <name>]

# Attach to the running devcontainer.
dev-machine ssh <name>

# Pull one file or directory into the current directory without exposing
# workstation credentials to the devcontainer. Existing destinations are not
# overwritten; use --output-dir to select another existing directory.
dev-machine pull <name> /workspaces/<repo>/<path>
dev-machine pull <name> /workspaces/<repo>/<path> --output-dir <directory>

# Recreate only the devcontainer on the existing VM. Use after devcontainer.json-only changes.
dev-machine refresh <name>

# Open the VM serial console.
dev-machine console <name>

# Recover a wedged but still-running VM/devcontainer and back up the worktree first.
dev-machine rescue <name>

# Tear down the workspace and VM.
dev-machine down <name>

# Rebuild and publish the base VM image.
dev-machine publish-base
```

### Automatic SSH host key verification

On first use and after a VM instance replacement, the launcher reads
`/etc/ssh/ssh_host_ed25519_key.pub` through the QEMU guest agent. It uses
the operator’s Kubernetes login to select the running virt-launcher pod
owned by the instance and run `virsh qemu-agent-command` in its compute
container. This requires pod list and exec access. The launcher rechecks
the instance UID and slot before saving the pin. No console step is needed.

If enrollment fails, check that the guest agent is connected, the launcher
is running and your Kubernetes login has pod exec access. Retry
`dev-machine up` with the original arguments. The launcher keeps an existing
pin on failure and never falls back to trusting a key from the network.

The launcher configures a local DevPod command provider so workspace setup
and credential delivery use the same strict OpenSSH options. The stock SSH
provider sets `StrictHostKeyChecking=no` before its extra flags, and OpenSSH
uses the first value. The launcher pins the key in local state and checks
the VMI UID and slot before reuse. Run `dev-machine up` once for existing
machines to update their DevPod SSH provider. An unexpected key change on the
same instance still stops SSH. Investigate before recreating the machine.

## Runtime Contract

Inside the devcontainer, agents should expect:

- `nix`, `git`, `rg`, `fd`, `jq`, `curl`, `wget`, `python3`, `just`, `treefmt`, `alejandra`, `openssh`, `tea`, Codex, Claude, and OpenCode are available.
- Terminal agent companions include `fzf`, `nixd`, `bash-language-server`, `shellcheck`, and Node.js (`node`, `npm`, `npx`). These provide file selection, Nix/shell diagnostics, and a runtime for JavaScript-based tools such as local MCP servers. MCP servers are configured separately; none are automatically enabled.
- Common shell diagnostics and archive/build helpers are available, including `findmnt`, `ip`, `dig`, `nc`, `ps`, `rsync`, `unzip`, `zstd`, `file`, `which`, `make`, and `pkg-config`.
- Interactive agent work runs as the non-root `agent` user (`uid 1000`, home `/home/agent`).
- The container bind-mounts the VM host `/nix`; agent Nix clients use `NIX_REMOTE=daemon` and talk to the VM host nix-daemon.
- Nix uses a daemon-style policy on the VM host with `build-users-group = nixbld`, `allowed-users = root dev`, and `trusted-users = root`; the container's `agent` uid maps to the VM host's `dev` uid and can build but cannot relax daemon policy as a trusted user.
- `/dev/kvm` is passed through for NixOS VM tests.
- Nix sandboxing is enabled with `/dev/kvm` exposed through `extra-sandbox-paths`; `sandbox-fallback` is disabled so builds fail closed rather than silently running unsandboxed.
- Nix daemon UID allocation is enabled on the VM host (`auto-allocate-uids`, `use-cgroups`, and `uid-range`) so NixOS container tests can run without granting the agent trusted-user status. The devcontainer no longer needs `CAP_SYS_ADMIN`, cgroup namespace sharing, writable `/sys/fs/cgroup`, system-path unmasking, or `--privileged` for Nix builds because sandbox setup happens in the VM host daemon.
- Docker/Podman, DevPod, kubectl, virtctl, and registry credentials are not available inside the agent container.
- Git push and Forgejo PR API access use the `cc` bot user's Forgejo token
  injected by `dev-machine up`. Git uses the native `tea` credential helper
  and the single login under `TEA_CONFIG_HOME=/dev/shm/dev-machine/tea`
  with directory mode `0700`. The target model is for `cc` to push branches to
  its own fork and open PRs against the upstream repo without direct upstream
  push access. When the upstream Forgejo repo is known, `dev-machine up` also
  adds a `fork` git remote pointing at `cc/<repo>`.
- LLM profile setup is injected through DevPod dotfiles when the target repo's `.net.mutantmell/agents.toml` names a dotfiles repository. That repository's installer activates only the plugins and marketplaces the checkout asks for.
- Egress is enforced at bt8gw for VLAN 51, not by Kubernetes NetworkPolicy. The intended policy is WAN plus limited access to `forgejo.internal` for git/registry traffic.

The VM's 60GiB scratch disk backs the mutable runtime state: the base image copies the complete `/nix` tree to scratch at boot, bind-mounts it back over `/nix` before `nix-daemon` starts, and also keeps rootful Podman storage plus `build-dir = /mnt/scratch/nix-builds` on scratch. That build directory is root-owned and not world-writable because Nix rejects insecure configured build roots. Inside the agent devcontainer, `nix config show build-dir` reports the client-side override setting and may be empty; it is not a reliable view of the host daemon's private build root. The root containerDisk stays closure-sized and reproducible; `dev-machine up --disk <size>` is the capacity knob for store growth, build workdirs, and container layers.

## Podman, Seccomp, And Bubblewrap

Codex runs shell commands through bubblewrap. Bubblewrap needs the `pivot_root` syscall to construct its per-command sandbox. Default container seccomp profiles can block that syscall, which causes commands to fail before the shell starts:

```text
bwrap: pivot_root: Operation not permitted
```

The VM uses rootful Podman as DevPod's Docker-driver runtime. DevPod is pointed at the VM's `podman-rootful` wrapper, which talks to `/run/podman/podman.sock`; invoking plain `podman` as `dev` would otherwise create a rootless workspace. The repo's devcontainer keeps Podman's default seccomp profile enabled.

The devcontainer bind-mounts `/nix` from the VM host. Normal shell commands still run inside the non-root `agent` container, but Nix builds execute through the host daemon. `scripts/dev-machine-smoke.sh` verifies seccomp is active, bubblewrap can construct its `pivot_root` sandbox from a non-nested devcontainer shell, and the host-daemon uid-range build path completes.

After changing the base VM image, dev image, or devcontainer runtime args, start a fresh machine or refresh the existing one as appropriate, then run:

```bash
./scripts/dev-machine-smoke.sh
```

A successful smoke test with no skipped checks, run from a normal devcontainer shell rather than Codex's nested command sandbox, confirms the non-root `agent` session, VM-host daemon-backed Nix policy, agent wrapper commands, bubblewrap, Nix sandboxing, UID-range sandbox builds, seccomp, `/dev/kvm` availability, absence of operator/cluster credentials, and the scoped Forgejo HTTPS/tea wiring when credentials were provisioned. A run that reports skipped checks is useful for static/config coverage only; refresh the devcontainer and rerun outside nested command sandboxes before treating runtime changes as validated.

Container-backed NixOS tests are currently a side-by-side proof of concept, not a replacement for the VM tests. Tests that assert firewall or service behavior should be directly comparable, but topology tests that create host-kernel netdevs such as batman-adv, bonds, bridges, and VLANs can still depend on the builder host kernel and loaded modules. Keep the VM variants as the authoritative coverage until those cases have been reviewed on the final dev-machine image.

To also probe the expected bt8gw egress shape from a non-nested shell, run:

```bash
./scripts/dev-machine-smoke.sh --network
```

That optional mode checks WAN HTTPS plus `forgejo.internal` SSH/HTTPS reachability, and verifies a non-creil internal HTTPS target is not reachable. It is intentionally not part of the default smoke path because Codex's per-command sandbox can hide DNS/network access even when the devcontainer itself is correctly configured.

## OpenCode with a local llama-server

Run `opencode` from the repository directory. The executable comes from the
locked `llm-agents` flake input, alongside Claude and Codex. All three agents
and their companion tools are included in both image closures because the
devcontainer uses the VM host's `/nix` store. Roll out both the base VM image
and devcontainer image, then recreate the dev-machine to receive this tooling.

For a local model, merge a provider into
`~/.config/opencode/opencode.json` (create its parent directory if needed).
Replace `PORT` and `MODEL_ALIAS` with the published llama-server port and the
model ID returned by its `/v1/models` endpoint. Match the context limit to
the server allocation; the numbers below are an example:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "model": "north-ambria/MODEL_ALIAS",
  "small_model": "north-ambria/MODEL_ALIAS",
  "provider": {
    "north-ambria": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "north-ambria llama-server",
      "options": {
        "baseURL": "http://north-ambria.internal:PORT/v1"
      },
      "models": {
        "MODEL_ALIAS": {
          "name": "Local Gemma",
          "limit": { "context": 32768, "output": 4096 }
        }
      }
    }
  },
  "permission": { "bash": "ask", "edit": "ask" }
}
```

If the server requires an API key, add
`"apiKey": "{env:LOCAL_LLM_API_KEY}"` under provider `options` and supply that
environment variable privately. Do not put credentials in the image or Git.
See the [OpenCode llama.cpp provider documentation](https://opencode.ai/docs/providers/#llamacpp).

The dev-machine needs a destination/port-scoped bt8gw rule to reach the API;
north-ambria must also publish and permit that port. Image installation does
not grant network access. Model serving, chat templates, and MTP stay on
north-ambria; repository tools execute inside the devcontainer.

The bundled language servers are available for optional OpenCode LSP
configuration. Refer to the [LSP documentation](https://opencode.ai/docs/lsp/)
for enabling diagnostics. Repository checks remain the validation authority;
language-server diagnostics do not replace `agent-preflight` or VM tests.

## Validation

For repo validation inside a dev-machine, use:

```bash
agent-preflight-quick
agent-preflight-full
```

The dev image also exposes thin repo-local wrappers for common agent tasks:

```bash
agent-fmt                         # nix fmt
agent-preflight [--quick|--full]  # ./scripts/agent-preflight.sh
agent-checks [check ...]          # ./scripts/run-checks.sh
agent-build-check <check-name>    # nix build .#checks.x86_64-linux.<check-name>
agent-smoke [--network]           # ./scripts/dev-machine-smoke.sh
agent-pr-create --title ...       # create a fork PR with a Markdown body
agent-pr-status [pr-number]       # PR state and Forgejo CI state
agent-ci-status [--pr N]          # decoded Woodpecker pipeline/step state
agent-ci-logs [--pr N]            # decoded Woodpecker logs, default full-checks
agent-pr-comments <pr-number>     # lifecycle and review comments as JSON
agent-pr-comment <pr-number> ...  # post a concise PR comment through tea
```

These commands locate the dotfiles checkout, change to the repo root, and call the existing scripts or Nix commands. They do not replace the repo validation stack.

For CI-feedback reproduction, `agent-preflight` and `agent-checks` can write the
same compact summary artifact that Woodpecker produces:

```bash
agent-preflight --quick --summary-dir ci-summary
agent-checks --summary-dir ci-summary network-registry
```

This creates `ci-summary/check-summary.json` with the
`dotfiles-ci-summary:v1` schema, including per-check reproduction commands,
pipeline lookup fields, and bounded redacted log tails for failures.

Do not use `nix flake check` for normal validation; this flake's large set of NixOS evaluations can OOM in a single evaluator process. `scripts/run-checks.sh` runs checks as separate `nix build` invocations, and `agent-checks` is the PATH wrapper around it.

The implemented CI feedback loop uses the scoped helpers described here; [single-host delivery](design/fleet-delivery.md) keeps CI advisory and leaves cluster activation with the operator. The PR helper wrappers are intentionally thin. They fail clearly when `tea` has not been configured with a Forgejo login. `agent-pr-create` takes a PR body from `--body-file`, `--body`, or stdin so Markdown descriptions do not depend on shell newline escaping:

```bash
git push fork HEAD:topic-branch
agent-pr-create --title "topic: concise title" --body-file pr-body.md
```

When credentials are present, `agent-pr-status` infers the PR from the current branch when possible, or accepts an explicit PR number. `agent-ci-status` and `agent-ci-logs` use the injected Woodpecker token to find the latest pipeline for a PR, pipeline number, commit, or current `HEAD`, then print decoded pipeline state or logs:

```bash
agent-ci-status --pr 146
agent-ci-logs --pr 146 --tail 120
agent-ci-logs --pipeline 61 --step full-checks --tail 120
```

Detailed CI failure information should come from `agent-ci-logs` and the printed `===== check-summary.json =====` log block, not from sticky Forgejo PR comments by default. When a PR changes CI runner resources or images and also changes CI behavior, the behavior must remain compatible with the currently deployed runner because the new resources are not available until after merge and deployment.

## Credential grants and image rollout

Edith authorizes `mutantmell-net/dotfiles` via `programs.dev-machine.credentialRepos`.
The standalone configuration uses `credentialRepos`, an array of Forgejo
`owner/repository` names that defaults to empty. To approve a different
workspace for its lifetime, explicitly pass `--repo owner/repository` to
`dev-machine up`. It must match both the source and the checkout origin.
Only grant credentials to a trusted **whole workspace**, including its image,
dotfiles and running processes. Project metadata cannot request a grant.
These checks control delivery. The bot's server permissions still determine
which repos it can access.

Before DevPod runs setup or dotfiles again, the launcher withdraws the
previous credentials from the running container. `up --no-push-cred`
leaves both credentials disabled. `refresh` reapplies a successful grant
after recreation, rechecking the allowlist for automatic grants. Recovery
and rescue with revival discard the grant. Run `up` again to restore it.
A stopped container loses its tmpfs credentials.

A failed withdrawal can leave the previous credentials in the running
container. The launcher keeps a local `credential-pending` record, blocks
setup and prevents automatic regrant. Retry `up --no-push-cred` with the
correct DevPod context. If the launcher still cannot confirm cleanup, use
`rescue --no-revive` to preserve work, then retire and recreate the VM.
Removing an allowlist entry cannot revoke copies already made by a workspace.
Revoke the token at its issuer if necessary.

Deploy the updated operator package and Home Manager configuration on Edith.
Rescue work and retire existing VMs before switching images. Run
`dev-machine up --rebuild` from the authorized checkout to publish **both**
the VM and devcontainer images and create a new VM. The VM provides the Nix
store backing the new installer. Old images cannot receive credentials from
the new wrapper. Run `up` before `refresh` to establish SSH trust. Verify
`agent-smoke`, `tea whoami`, `git ls-remote fork` and `agent-ci-status`
before and after refresh. In a disposable workspace with `--no-push-cred`,
check that the login and CI header are absent after refresh too.

## Forgejo API Credentials

`dev-machine up` reads `forgejoTokenFile` from `$XDG_CONFIG_HOME/dev-machine/config.json` and injects that token into the agent devcontainer for both `tea` and HTTPS git pushes.

Use a `cc` token with only the scopes needed for agent PR work: identify the `cc` user, read/write `cc`'s fork, create or update pull requests against upstream repos, and read/comment on pull requests for the helper wrappers. Keep direct upstream write access off the `cc` account when using the fork-and-pull workflow.

Create the `cc` fork before relying on the injected `fork` remote. For this repo, the expected push target is:

```bash
git push fork HEAD:<branch-name>
```

`dev-machine up` normalizes the target checkout's Forgejo remotes to HTTPS:

```text
origin  https://forgejo.internal/<upstream-owner>/dotfiles.git (fetch)
origin  no_push_to_origin                              (push)
fork    https://forgejo.internal/cc/dotfiles.git        (fetch)
fork    https://forgejo.internal/cc/dotfiles.git        (push)
```

Then use `tea` to open a pull request from `cc:<branch-name>` to the current upstream owner’s `main`.

The current upstream is `mutantmell-net/dotfiles`; use `mutantmell-net` for
`<upstream-owner>`. Update older checkouts to that fetch URL while retaining
`no_push_to_origin` and pushing topic branches to `fork`.
`agent-pr-create`, `agent-pr-status`, `agent-pr-comments`, `agent-pr-comment`,
`agent-ci-status --pr`, and `agent-ci-logs --pr` derive the upstream from the `origin` fetch URL. Set
`DOTFILES_FORGEJO_REPO=OWNER/REPO` to override discovery when needed;
`agent-pr-create --repo OWNER/REPO` takes precedence over that environment variable.
The fork remains `cc/dotfiles`, GitHub remains `mutantmell/dotfiles`, and the
image registry and `mutantmell/agents` profile repository are unchanged.
See the [transfer checklist](forgejo-org-transfer.md) for CI and credential checks.

After changing the dev image trust store or the token config, rebuild/publish the dev image and refresh or recreate the devcontainer:

```bash
dev-machine up <repo> --rebuild
# or, after publishing the image separately:
dev-machine refresh <name>
```

Inside the devcontainer, `tea whoami` should report the `cc` account, `git push fork HEAD:<branch-name>` should authenticate over HTTPS, and `agent-smoke` should pass the Forgejo tea login and git credential checks when a credential was provisioned.

## Woodpecker API Credentials

The same grant permits `woodpeckerTokenFile` when configured. The image
installer receives both tokens on stdin through the pinned SSH session.
The CI helpers read a private header file in `/dev/shm/dev-machine` at
request time. No shell profile exports the token. The agent user can read
both credentials. Use a non-admin identity scoped to CI inspection.

## Agent Profile

`dev-machine up` reads the target repo's `.net.mutantmell/agents.toml` before starting DevPod. This repo uses:

```toml
profile = "default"

[dotfiles]
url = "https://forgejo.internal/mutantmell/agents.git"
script = "install.sh"

[plugins]
enable = [
  "mutantmell-dev",
]
```

When `dotfiles.url` is present, the wrapper passes that repository to DevPod as dotfiles:

```bash
devpod up ... --dotfiles https://forgejo.internal/mutantmell/agents.git --dotfiles-script install.sh
```

The agents repository is a catalog and installer, not a checked-in home directory. Each target repo chooses its own profile source, plugins, and marketplaces with `.net.mutantmell/agents.toml`; this repo currently enables the shared `mutantmell-dev` plugin, which provides the Nix flake, NixOS VM test, Forgejo fork-and-pull PR, and dev-machine skills. The manifest is intentionally under a private hidden namespace to avoid colliding with future generic agent standards.

The launcher persists six settings as false in the **active DevPod context**
before setup and SSH sessions. These disable SSH agent forwarding, automatic
private key loading, GPG forwarding, Git SSH signing and injection of Git
and Docker credentials. They also apply to other workspaces in that context.
Use a separate DevPod context if other workspaces need forwarding. A failed
settings write stops the operation.

Use anonymous HTTPS for the shared agents profile. The launcher translates
its previous Forgejo SSH URL in saved workspace state and older manifests.
The agents dotfiles repository must be readable during `devpod up`. That happens
before `dev-machine up` injects the Forgejo token into the devcontainer, so the
agent credential cannot bootstrap access to the profile repository. Keep the
configured agents repository readable through the normal DevPod clone path.
`programs.dev-machine.agentsDotfiles.url` remains available as an
operator-side fallback for repositories that do not yet carry an agents manifest,
but repo-local `dotfiles.url` is the preferred source of truth.

## Recorded security tradeoffs

The base image intentionally defaults to root autologin on the serial console
(`packages/dev-machine-image/configuration.nix`). Console access therefore belongs
to the trusted operator/cluster boundary; revisit this choice before delegating
console access. The inner agent remains a separate non-root user.

Earlier platform work accepted durable agent OAuth credentials and
operator-selected account connectors. Those choices do not guarantee that an
account can never gain additional connected-service access later. Review actual
account/tool configuration when assessing a session. A blanket connector lockout
was explicitly rejected; it is not an outstanding implementation task.

Future inventory, image publication and session improvements are separated in
[the imported issues](work-tracking.md). A browser IDE, a custom
DevPod provider and multi-workspace lifecycle extraction remain deferred until
there is a concrete need.

## Mobile and direct terminal attachment

From a trusted operator device with routed/VPN access to the dev VLAN, use
`tssh --udp dev@dev-N.internal` for a roaming terminal (replace N with the
allocated slot). The VM image provides `tsshd` and permits UDP 61001–61999;
validate the intervening firewall/VPN path rather than exposing these publicly.
Ordinary SSH remains an alternative. Configure operator-side
`programs.dev-machine.sshPubKeys` with the workstation and mobile **public-key
file paths** before creating the VM; keep each private key on its own device.
The wrapper injects those public keys through KubeVirt AccessCredentials.

Interactive `dev` logins automatically invoke `dev-attach`, which finds the
running rootful-Podman devcontainer and attaches to its `zellij` session `main`
(creating the session when absent). Run `dev-attach` manually from the VM shell
if needed. Multiple devices can attach to the same session. If no devcontainer
is running, the helper returns to the VM shell; use the operator's
`dev-machine ssh <name> --recover` or `dev-machine rescue <name>` as appropriate.

This is attachment to an existing machine. Creation, recovery and destruction
remain operator-side `dev-machine` operations; do not copy cluster credentials
or lifecycle tools onto the phone or into the agent container. Test reconnect
and simultaneous attachment after image/key changes, and retain ordinary SSH
as the fallback when UDP is unavailable.

### Kubernetes login from the operator machine

On the operator workstation, `dev-machine` selects the standalone
`~/.kube/erebonia-oidc.yaml` kubeconfig automatically. You can also select it
for direct `kubectl` use. When the cached token expires,
the first cluster command prints an Authelia verification URL. Open it on a
device that can reach Authelia, sign in, and approve only the request you started. The URL
typically carries the code, so the approval page is prefilled. The command then
continues after polling for the result. The dev-machine wrapper runs a visible
login check first so these instructions do not get hidden by a command that
suppresses stderr.

Deploy the Authelia server configuration on messeldam before deploying the
client configuration. The Kubernetes OIDC client allows both the device-code
grant and its existing authorization-code grant with PKCE. If device approval
fails, roll back the operator Home Manager profile to restore the previous
`authcode-keyboard` flow. Token lifetimes and authorization policy are unchanged.

## Retired runtime and startup findings

Current k3s runtime configuration declares runsc and runc-kvm; Kata is absent
from repository-managed hosts/modules and its cleanup draft is retired. Keep
the supported gVisor and KubeVirt paths. The wrapper already injects scoped
tea/HTTPS credentials, checks registry login and publishes a missing base image.
Historical SSH-credential and missing-image logs are not current bug evidence.
The operator has now reproduced a tunnel teardown error after successful
dotfiles installation and normal logout, including two successful SSH attachments.
[The teardown issue](https://forgejo.internal/mutantmell-net/dotfiles/issues/276) is ready for
investigation. Agent forwarding is already disabled by the wrapper; that setting
does not establish a fix. The Docker snapshotter advisory must be assessed against
the intentional Podman runtime, and a successful first image pull is expected.
