#!/usr/bin/env bash
# One-shot SSH handoff for #387. Prepare before switching. Apply after switching.
set -euo pipefail
usage() {
  echo "Usage: $0 <host> --prepare|--apply" >&2
  exit 2
}

target=${1:-}
[[ -n $target && $target != -* && $target != *[[:space:]]* ]] || usage
[[ $target == *@* ]] || target=root@$target
(($# == 2)) || usage
mode=$2
case "$mode" in
--prepare | --apply) ;;
*) usage ;;
esac

bundle=$(mktemp)
trap 'rm -f "$bundle"' EXIT
tar -C "$(dirname "$0")/.." -cf "$bundle" \
  scripts/lib/{migrate,retire}-cert-manager.sh \
  docs/operations/retire-cert-manager.yaml \
  kubernetes/bootstrap/erebonia/{platform,roots}.yaml \
  kubernetes/bases/cert-manager/release.yaml \
  kubernetes/clusters/erebonia/issuers/step-ca.yaml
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
  cd "$tmp"
  if test "$2" = --prepare; then
    bash scripts/lib/migrate-cert-manager.sh "$2"
  else
    # Standalone tools from the rehearsed nixpkgs. No host flake evaluation.
    tools=github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6
    nix shell "$tools#jq" "$tools#kubernetes-helm" "$tools#yq-go" "$tools#cmctl" \
      -c bash scripts/lib/migrate-cert-manager.sh "$2"
  fi
' <"$bundle"
