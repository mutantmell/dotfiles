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
devpod() {
  echo '[{"id":"demo","provider":{"name":"dm-demo"},"uid":"0123456789abcdef"}]'
}
container=$(printf '%064d' 1)
ssh_dev() {
  [[ $1 == demo && $2 == host ]] || return 1
  case "$3" in
  'podman-rootful ps --no-trunc -q --filter label=dev.containers.id=0123456789abcdef') echo "$container" ;;
  *'dev-machine-install-credentials clear'*) bash installer clear _ _ ;;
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
