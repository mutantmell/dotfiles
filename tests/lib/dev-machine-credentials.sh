#!/usr/bin/env bash
# Variables are consumed by functions sourced below.
# shellcheck disable=SC2034,SC1090
set -euo pipefail
# No operator files, external services, or real credentials.
export HOME=$PWD/home
mkdir -p "$HOME" workspaces/demo
git init -q workspaces/demo
git -C workspaces/demo remote add origin https://forgejo.internal/org/repo.git
source <(sed '/^cmd="\${1:-}"/,$d' "$DEV_MACHINE_BODY")
CREDENTIAL_REPOS=(org/repo)
[[ $(grant_repo workspaces/demo "") == org/repo ]]
[[ -z $(grant_repo https://forgejo.internal.invalid/org/repo "") ]]
[[ -z $(grant_repo https://forgejo.internal/org/other "") ]]
[[ $(grant_repo forgejo@forgejo.internal:org/other.git org/other) == org/other ]]
if grant_repo workspaces/demo org/wrong; then exit 1; fi

tmp=$(mktemp -d -p /dev/shm)
trap 'rm -rf "$tmp"' EXIT
export TEA_CONFIG_HOME=$tmp/tea XDG_CONFIG_HOME=$HOME/.config
mkdir -p "$XDG_CONFIG_HOME"
ln -s "$TEA_CONFIG_HOME" "$XDG_CONFIG_HOME/tea"
sed "s|/dev/shm/dev-machine|$tmp|g; s|/workspaces/|$PWD/workspaces/|g" "$INSTALLER" >installer
tea() {
  if [[ $1 == login && $2 == add ]]; then
    [[ $GITEA_SERVER_TOKEN == fake-forgejo && $* == *--git-credentials* ]]
    cat >"$TEA_CONFIG_HOME/config.yml" <<'YAML'
logins:
  - name: forgejo.internal
    user: cc
    url: https://forgejo.internal
    token: fake-forgejo
    default: true
YAML
    command tea login helper setup
  fi
}
export -f tea
export DEVPOD_HOME=$PWD/devpod
devpod context create work
lock_devpod_context
devpod context options --output json | jq -e '
  .SSH_INJECT_GIT_CREDENTIALS.value == "false" and
  .SSH_INJECT_DOCKER_CREDENTIALS.value == "false" and
  .SSH_ADD_PRIVATE_KEYS.value == "false" and
  .SSH_AGENT_FORWARDING.value == "false" and
  .GIT_SSH_SIGNATURE_FORWARDING.value == "false" and
  .GPG_AGENT_FORWARDING.value == "false"'

devpod() {
  case "$1" in
  context)
    [[ $2 == set-options && $3 == -o && $context_ok == yes ]]; return
    ;;
  up)
    [[ ! -e $TEA_CONFIG_HOME/config.yml && ! -e "$tmp/woodpecker.header" ]] || exit 1
    [[ $* == *"--dotfiles https://forgejo.internal/mutantmell/agents.git"* ]] || exit 1
    touch setup
    return
    ;;
  ssh)
    touch connected; return
    ;;
  list) ;;
  *) return 1 ;;
  esac
  echo '[{"id":"demo","provider":{"name":"dm-demo"},"uid":"0123456789abcdef"}]'
}
container=$(printf '%064d' 1)
ssh_dev() {
  [[ $1 == demo && $2 == host ]] || return 1
  case "$3" in
  true) return 0 ;;
  'podman-rootful ps --no-trunc -q --filter label=dev.containers.id') echo "$container" ;;
  'podman-rootful ps --no-trunc -q --filter label=dev.containers.id=0123456789abcdef') echo "$container" ;;
  *'dev-machine-install-credentials clear'*) [[ ${clear_ok:-yes} == yes ]] && bash installer clear _ _ ;;
  *'/bin/dev-machine-install-credentials '*)
    [[ $3 != *fake-* ]] || return 1
    bash -c "bash installer ${3#*dev-machine-install-credentials }"
    ;;
  *) return 1 ;;
  esac
}
FORGEJO_TOKEN_FILE=$PWD/forgejo
WOODPECKER_TOKEN_FILE=$PWD/woodpecker
FORGEJO_API=https://forgejo.internal/api/v1
WOODPECKER_SERVER=https://woodpecker.internal
FORGEJO_USER=cc
COMMIT_NAME=operator
COMMIT_EMAIL=test@example.invalid
echo fake-forgejo >forgejo
echo fake-woodpecker >woodpecker
provision_credentials demo host org/repo
[[ -s $TEA_CONFIG_HOME/config.yml ]]
git config --global --get-all credential.https://forgejo.internal.helper | grep -qxF '!tea login helper'
printf 'protocol=https\nhost=forgejo.internal\n\n' | command tea login helper get | grep -qx 'password=fake-forgejo'
[[ $(stat -c %a "$tmp/woodpecker.header") == 600 ]]
grep -qx 'Authorization: Bearer fake-woodpecker' "$tmp/woodpecker.header"
[[ $(git -C workspaces/demo remote get-url fork) == https://forgejo.internal/cc/repo.git ]]
[[ $(git -C workspaces/demo remote get-url --push origin) == no_push_to_origin ]]
provision_credentials demo host ""
[[ ! -e $TEA_CONFIG_HOME/config.yml && ! -e "$tmp/woodpecker.header" ]]
if provision_credentials demo host org/wrong; then exit 1; fi
container="$container"$'\n'"$container"
if provision_credentials demo host org/repo; then exit 1; fi
[[ ! -e $TEA_CONFIG_HOME/config.yml ]]

# Drive the actual up/refresh/recovery paths without a cluster.
container=$(printf '%064d' 1)
STATE=$PWD/state
mkdir -p "$STATE/demo"
DEFAULT_MEMORY=8Gi DEFAULT_CPU=4 DEFAULT_DISK=50Gi BASE_IMAGE=unused
NAMESPACE=dev-machines AGENTS_DOTFILES_ENABLE=true AGENTS_DOTFILES_SCRIPT=install.sh
AGENTS_DOTFILES_URL=ssh://forgejo@forgejo.internal/mutantmell/agents.git
resolve_agents_manifest() { :; }
dm_login() { :; }
slot_of_vm() { echo dev-1; }
host_for_slot() { echo host; }
require_login() { :; }
require_agents_dotfiles_access() { :; }
skopeo() { :; }
create_vm() { :; }
kubectl() { :; }
ensure_host_pin() { :; }
configure_ssh_provider() { :; }

context_ok=yes
cmd_up workspaces/demo --name demo
[[ -e $TEA_CONFIG_HOME/config.yml && -e $STATE/demo/credential-grant ]]
rm setup
context_ok=no
if cmd_up workspaces/demo --name demo --no-push-cred; then exit 1; fi
[[ ! -e setup && ! -e $STATE/demo/credential-grant && -e $STATE/demo/credential-pending ]]
if cmd_ssh demo --recover; then exit 1; fi
[[ ! -e connected && ! -e setup ]]
context_ok=yes
clear_ok=no
if cmd_refresh demo; then exit 1; fi
[[ ! -e setup && -e $STATE/demo/credential-pending ]]
clear_ok=yes
cmd_refresh demo
[[ -e setup && ! -e $STATE/demo/credential-pending && ! -e $TEA_CONFIG_HOME/config.yml ]]
cmd_up workspaces/demo --name demo
cmd_up workspaces/demo --name demo --no-push-cred
[[ ! -e $TEA_CONFIG_HOME/config.yml && ! -e $STATE/demo/credential-grant ]]
cmd_up workspaces/demo --name demo
cmd_ssh demo --recover
[[ -e connected && ! -e $TEA_CONFIG_HOME/config.yml && ! -e $STATE/demo/credential-grant ]]

# Refresh may only reinstate a currently valid grant, after setup.
cmd_up workspaces/demo --name demo
cmd_refresh demo
[[ -s $TEA_CONFIG_HOME/config.yml && -s "$tmp/woodpecker.header" ]]
CREDENTIAL_REPOS=()
cmd_refresh demo
[[ ! -e $TEA_CONFIG_HOME/config.yml && ! -e "$tmp/woodpecker.header" ]]
[[ ! -e $STATE/demo/credential-grant ]]
CREDENTIAL_REPOS=(org/repo)
cmd_refresh demo
[[ ! -e $TEA_CONFIG_HOME/config.yml && ! -e "$tmp/woodpecker.header" ]]
