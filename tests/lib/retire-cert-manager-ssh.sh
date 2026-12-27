#!/usr/bin/env bash
# Execute the real launcher and its remote command without a network or a cluster.
set -euo pipefail
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
mkdir "$sandbox"/{system,k3s,run,stage}
launcher=$1
export sandbox expected_worker=$2
export stage=e28feccbb24a70830e95c1c4a75d4f8f501bbdbd

# The command runs in a child Bash just as it does over SSH. Redirect its
# absolute paths into the sandbox and intercept Nix before it runs the worker.
ssh() {
  set -eu
  [[ "$1 $2 $3 $4 $5" == "-T -o ForwardAgent=no -- $host" ]]
  local remote=$6
  remote=${remote//\/etc\/nixos/$sandbox/stage}
  remote=${remote//\/persist\/cert-manager-cutover/$sandbox/checkouts}
  remote=${remote//\/nix\/var\/nix\/profiles\/system/$sandbox/system}
  remote=${remote//\/persist\/k3s/$sandbox/k3s}
  remote=${remote//\/var\/lib\/rancher\/k3s/$sandbox/k3s}
  remote=${remote//\/run\/retire-cert-manager/$sandbox/run/retire-cert-manager}
  if [[ ${test_truncate:-no} == yes ]]; then
    head -c 40 | bash -c "$remote"
  else
    bash -c "$remote"
  fi
}
id() { echo "${test_uid:-0}"; }
hostname() { echo "${test_hostname:-erebonia}"; }
git() {
  case "$1" in
  rev-parse) echo "${test_revision:-$stage}" ;;
  status) echo "${test_dirty:-}" ;;
  *) return 1 ;;
  esac
}
nix() {
  if [[ $1 == path-info ]]; then
    echo "${test_selected:-$sandbox/system}"
    return
  fi
  [[ $1 == shell && ${8} == bash ]]
  cmp "${9}" "$expected_worker"
  [[ ${11} == docs/operations/retire-cert-manager.yaml ]]
  [[ ${12} == kubernetes/clusters/erebonia/issuers/step-ca.yaml ]]
  echo "${10}" >"$sandbox/invoked"
}
export -f ssh id hostname git nix

export host=root@erebonia
bash "$launcher" erebonia
test "$(cat "$sandbox/invoked")" = --check
export host=root@test-alias
bash "$launcher" "$host" --apply
test "$(cat "$sandbox/invoked")" = --apply
rm "$sandbox/invoked"
export host=root@erebonia
for bad_host in "" --apply --target; do
  if bash "$launcher" "$bad_host" --apply; then exit 1; fi
done
if bash "$launcher" --apply || bash "$launcher" erebonia --check --apply; then exit 1; fi
test ! -e "$sandbox/invoked"
for failure in test_hostname=wrong test_uid=1000 test_dirty=changed test_revision=wrong test_selected=wrong test_truncate=yes; do
  if env "$failure" bash "$launcher" erebonia --apply; then
    echo "Launcher accepted $failure" >&2
    exit 1
  fi
  test ! -e "$sandbox/invoked"
done
test -z "$(ls -A "$sandbox/run")"
