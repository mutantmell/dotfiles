#!/usr/bin/env bash
# One-shot SSH handoff for #387. Only --apply can change the cluster.
set -euo pipefail
usage() {
  echo "Usage: $0 <host> --check|--apply|--verify" >&2
  exit 2
}

target=${1:-}
[[ -n $target && $target != -* && $target != *[[:space:]]* ]] || usage
[[ $target == *@* ]] || target=root@$target
(($# == 2)) || usage
mode=$2
case "$mode" in
--check | --apply | --verify) ;;
*) usage ;;
esac

bundle=$(mktemp)
trap 'rm -f "$bundle"' EXIT
tar -C "$(dirname "$0")/lib" -cf "$bundle" migrate-cert-manager.sh retire-cert-manager.sh
digest=$(sha256sum <"$bundle")
# Verify the complete input before running any script. Fixed mode and digest
# are the only interpolated remote arguments. Never forward workstation keys.
ssh -T -o ForwardAgent=no -- "$target" "set -- ${digest%% *} $mode
"'
  set -eu
  test "$(id -u)" = 0 && test "$(hostname -s)" = erebonia || exit 1
  test /var/lib/rancher/k3s -ef /persist/k3s
  umask 077
  tmp=$(mktemp -d /run/migrate-cert-manager.XXXXXXXX)
  trap "rm -rf -- $tmp" EXIT
  cat >"$tmp/bundle"
  echo "$1  $tmp/bundle" | sha256sum -c -
  tar -C "$tmp" -xf "$tmp/bundle"
  cd /etc/nixos
  stage=e28feccbb24a70830e95c1c4a75d4f8f501bbdbd
  nix shell --inputs-from "git+file:///etc/nixos?rev=$stage"     nixpkgs#jq nixpkgs#kubernetes-helm nixpkgs#yq-go nixpkgs#cmctl     -c bash "$tmp/migrate-cert-manager.sh" "$2" "$stage"
' <"$bundle"
