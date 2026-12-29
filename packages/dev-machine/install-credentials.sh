# shellcheck shell=bash
# Called by the operator after DevPod setup. Only stdin carries secrets.
set -euo pipefail
umask 077
action=$1
workspace=$2
repo=$3
dir=/dev/shm/dev-machine
[[ $(stat -f -c %T /dev/shm) == tmpfs && $TEA_CONFIG_HOME == "$dir/tea" ]]
mkdir -p "$dir"
[[ ! -L $dir && -O $dir ]]
chmod 700 "$dir"
[[ $(realpath -m "${XDG_CONFIG_HOME:-$HOME/.config}/tea") == "$TEA_CONFIG_HOME" ]]
[[ ! -e $HOME/.tea/tea.yml ]]

clear_credentials() {
  rm -rf -- "$dir/tea" "$dir/woodpecker.header" "$dir/server"
  mkdir -m 700 "$dir/tea"
}

clear_credentials
if [[ $action == clear ]]; then
  exit 0
fi

cd "/workspaces/$workspace"
[[ -d .git ]]
origin=$(git config --local --get remote.origin.url)
case "$origin" in
"https://forgejo.internal/$repo" | "https://forgejo.internal/$repo.git" | "forgejo@forgejo.internal:$repo.git" | "ssh://forgejo@forgejo.internal/$repo.git") ;;
*)
  echo 'Credential grant does not match workspace origin' >&2; exit 1
  ;;
esac
[[ $action != check ]] || exit 0
[[ $action == install ]]
trap clear_credentials ERR
payload=$(cat)
field() { jq -er --arg key "$1" '.[$key]' <<<"$payload"; }
user=$(field user)
git config --global user.name "$(field name)"
git config --global user.email "$(field email)"
git remote set-url origin "https://forgejo.internal/$repo.git"
git remote set-url --push origin no_push_to_origin
git remote remove fork 2>/dev/null || true
git remote add fork "https://forgejo.internal/$user/${repo##*/}.git"
token=$(field forgejo)
[[ -n $token ]]
GITEA_SERVER_TOKEN="$token" tea login add --name forgejo.internal --url "$(field url)" --git-credentials >/dev/null
tea login default forgejo.internal >/dev/null
tea whoami >/dev/null
woodpecker=$(field woodpecker)
if [[ -n $woodpecker ]]; then
  [[ $woodpecker != *$'\n'* && $woodpecker != *$'\r'* ]]
  printf 'Authorization: Bearer %s\n' "$woodpecker" >"$dir/woodpecker.header"
  field server >"$dir/server"
fi
