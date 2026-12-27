#!/usr/bin/env bash
# One-shot SSH handoff for #387. Only --apply can change the cluster.
set -euo pipefail
target=root@erebonia
if [[ ${1:-} == --target ]]; then
  target=${2:?expected SSH destination}
  shift 2
fi
case "${1:-}:$#" in
--check:1 | --apply:1 | --verify:1) ;;
*)
  echo "Usage: $0 [--target root@erebonia] --check|--apply|--verify" >&2; exit 2
  ;;
esac

bundle=$(mktemp)
trap 'rm -f "$bundle"' EXIT
tar -C "$(dirname "$0")/lib" -cf "$bundle" migrate-cert-manager.sh retire-cert-manager.sh
digest=$(sha256sum <"$bundle")
# Verify the complete input before running any script. Fixed mode and digest
# are the only interpolated remote arguments. Never forward workstation keys.
ssh -T -o ForwardAgent=no -- "$target" "set -- ${digest%% *} $1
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
