#!/usr/bin/env bash
# One-time operator command. Run from a reviewed operator checkout after
# selecting staging for boot. See docs/cert-manager-handoff.md.
set -euo pipefail

target=root@erebonia
mode=--check
while (($#)); do
  case "$1" in
  --target)
    target=${2:?expected SSH destination}; shift 2
    ;;
  --apply | --check)
    mode=$1; shift
    ;;
  *)
    echo "Usage: $0 [--target root@erebonia] [--check|--apply]" >&2; exit 2
    ;;
  esac
done

worker=$(dirname "$0")/lib/retire-cert-manager.sh
digest=$(sha256sum <"$worker")
# Buffer and verify the complete script before evaluating any of it. Only the
# digest and a fixed mode cross the remote shell's argument boundary.
ssh -T -o ForwardAgent=no -- "$target" "set -- ${digest%% *} $mode
"'
  set -eu
  echo "Checking Erebonia and the selected staging system"
  test "$(id -u)" = 0
  test "$(hostname -s)" = erebonia
  stage=e28feccbb24a70830e95c1c4a75d4f8f501bbdbd
  cd /etc/nixos
  if test "$(git rev-parse HEAD)" != "$stage"; then
    cd "/persist/cert-manager-cutover/$stage"
  fi
  test "$(git rev-parse HEAD)" = "$stage"
  dirty=$(git status --porcelain)
  test -z "$dirty" || { echo "Staging checkout must be clean" >&2; exit 1; }
  expected=$(nix path-info .#nixosConfigurations.erebonia.config.system.build.toplevel)
  test /nix/var/nix/profiles/system -ef "$expected" || {
    echo "Select the staging generation for boot first" >&2
    exit 1
  }
  test /var/lib/rancher/k3s -ef /persist/k3s
  umask 077
  tmp=$(mktemp -d /run/retire-cert-manager.XXXXXXXX)
  trap "rm -rf -- $tmp" EXIT
  cat >"$tmp/worker"
  echo "$1  $tmp/worker" | sha256sum -c -
  nix shell --inputs-from . nixpkgs#jq nixpkgs#kubernetes-helm nixpkgs#yq-go \
    -c bash "$tmp/worker" "$2" docs/operations/retire-cert-manager.yaml \
    kubernetes/clusters/erebonia/issuers/step-ca.yaml
' <"$worker"
