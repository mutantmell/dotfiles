#!/usr/bin/env bash
# Bundle only the selected handoff inputs. Run from a reviewed workstation checkout.
set -euo pipefail
usage() {
  echo "Usage: $0 <host> --prepare|--network|--apply" >&2
  exit 2
}

worker=$1
shift
case $worker in
ci)
  inputs=(docs/operations/retire-kyverno.yaml scripts/check-woodpecker-admission.sh)
  ;;
cert-manager)
  inputs=(docs/operations/retire-cert-manager.yaml hosts/erebonia/kubernetes/infrastructure/{platform,roots}.yaml
    kubernetes/bases/cert-manager/{kustomization,chart,release}.yaml
    hosts/erebonia/kubernetes/workloads/{cert-manager/kustomization,issuers/{kustomization,step-ca}}.yaml)
  ;;
virtualization)
  inputs=(docs/operations/retire-multus.yaml hosts/erebonia/kubernetes/infrastructure/{platform,virtualization,network-roots,compute-roots}.yaml
    hosts/erebonia/kubernetes/workloads/multus/{release,kustomization}.yaml scripts/lib/{kubevirt-current,device-allocatable}.jq
    kubernetes/bases/kubevirt-operator/{images,kubevirt-operator,kustomization}.yaml
    hosts/erebonia/kubernetes/workloads/{kubevirt-operator,kubevirt}/kustomization.yaml hosts/erebonia/kubernetes/workloads/kubevirt/kubevirt.yaml)
  ;;
*) usage ;;
esac
target=${1:-}
[[ -n $target && $target != -* && $target != *[[:space:]]* ]] || usage
[[ $target == *@* ]] || target=root@$target
(($# == 2)) || usage
mode=$2
case "$mode" in
--prepare | --network | --apply | --agent | --worker) ;;
*) usage ;;
esac

bundle=$(mktemp)
trap 'rm -f "$bundle"' EXIT
tar -C "$(dirname "$0")/../.." -cf "$bundle" \
  "scripts/lib/migrate-$worker.sh" scripts/lib/retire-helmchart.sh "${inputs[@]}"
digest=$(sha256sum <"$bundle")
# Verify the complete input before running any script. Fixed worker, mode and digest
# are the only interpolated remote arguments. Never forward workstation keys.
ssh -T -o ForwardAgent=no -- "$target" "set -- ${digest%% *} $mode $worker
"'
  set -eu
  test "$(id -u)" = 0 && test "$(hostname -s)" = erebonia || exit 1
  test /var/lib/rancher/k3s -ef /persist/k3s
  umask 077
  tmp=$(mktemp -d /run/migrate-$3.XXXXXXXX)
  trap "rm -rf -- $tmp" EXIT
  cat >"$tmp/bundle"
  echo "$1  $tmp/bundle" | sha256sum -c -
  tar -C "$tmp" -xf "$tmp/bundle"
  cd "$tmp"
  if test "$2" = --prepare; then
    bash "scripts/lib/migrate-$3.sh" "$2"
  else
    # Standalone tools from the rehearsed nixpkgs. No host flake evaluation.
    tools=github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6
    nix shell "$tools#jq" "$tools#kubernetes-helm" "$tools#yq-go" "$tools#cmctl" \
      -c bash "scripts/lib/migrate-$3.sh" "$2"
  fi
' <"$bundle"
