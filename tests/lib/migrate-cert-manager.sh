#!/usr/bin/env bash
# Exercise the actual SSH bundle from a workstation with no host Git checkout.
set -euo pipefail
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export sandbox repo=$1 host=root@erebonia.internal
launcher=$repo/scripts/migrate-cert-manager.sh
manifests=$sandbox/k3s/server/manifests
marker=$manifests/flux-platform-roots.yaml.skip
mkdir -p "$manifests" "$sandbox/run"

ssh() {
  [[ $5 == "$host" ]]
  local remote=$6
  remote=${remote//\/persist\/k3s/$sandbox/k3s}
  remote=${remote//\/var\/lib\/rancher\/k3s/$sandbox/k3s}
  remote=${remote//\/run\/migrate-/$sandbox/run/migrate-}
  if [[ ${truncate:-no} == yes ]]; then
    head -c 40 | bash -c "$remote"
  else
    bash -c "$remote"
  fi
}
id() { echo 0; }
hostname() { echo erebonia; }
git() { exit 1; }
# Redirect the remote worker's k3s data directory after verifying the bundle.
tar() {
  command tar "$@"
  if [[ $3 == -xf ]]; then
    if [[ -e $2/scripts/lib/migrate-virtualization.sh ]]; then
      for path in scripts/lib/{migrate-virtualization,retire-helmchart}.sh docs/operations/retire-multus.yaml \
        hosts/erebonia/kubernetes/infrastructure/{platform,virtualization,network-roots,compute-roots}.yaml hosts/erebonia/kubernetes/workloads/multus/{release,kustomization}.yaml \
        scripts/lib/{kubevirt-current,device-allocatable}.jq kubernetes/bases/kubevirt-operator/{images,kubevirt-operator,kustomization}.yaml \
        hosts/erebonia/kubernetes/workloads/{kubevirt-operator,kubevirt}/kustomization.yaml hosts/erebonia/kubernetes/workloads/kubevirt/kubevirt.yaml; do
        cmp "$2/$path" "$repo/$path"
      done
      sed -i "s@/var/lib/rancher/k3s@$sandbox/k3s@g" "$2/scripts/lib/migrate-virtualization.sh"
      return
    fi
    cmp "$2/scripts/lib/migrate-cert-manager.sh" "$repo/scripts/lib/migrate-cert-manager.sh"
    sed -i "s@/var/lib/rancher/k3s@$sandbox/k3s@g" "$2/scripts/lib/migrate-cert-manager.sh"
  fi
}
nix() {
  if [[ -e scripts/lib/migrate-virtualization.sh ]]; then
    [[ $1 == shell && $2 == github:NixOS/nixpkgs/*#jq && $9 != --prepare ]]
    "${@:7}"
    return
  fi
  [[ $1 == shell && $2 == github:NixOS/nixpkgs/*#jq && $9 == --apply ]]
  for path in scripts/lib/retire-helmchart.sh docs/operations/retire-cert-manager.yaml \
    kubernetes/bases/cert-manager/{kustomization,chart,release}.yaml \
    hosts/erebonia/kubernetes/workloads/{cert-manager/kustomization,issuers/{kustomization,step-ca}}.yaml \
    hosts/erebonia/kubernetes/infrastructure/{roots,platform}.yaml; do
    cmp "$path" "$repo/$path"
  done
  # The destructive worker is covered in the VM. Simulate its outcomes here.
  unlink scripts/lib/retire-helmchart.sh
  cat >scripts/lib/retire-helmchart.sh <<'SH'
set -eu
test -f "$sandbox/k3s/server/manifests/flux-platform-roots.yaml.skip"
test -z "${fail:-}"
touch "$sandbox/retired"
SH
  "${@:7}"
}
k3s() {
  case "$*" in
  "kubectl kustomize "*) kustomize build "$3" ;;
  *"create --dry-run=server -f cert-manager-rendered.yaml") grep -q 'serviceAccountName: install-platform' cert-manager-rendered.yaml ;;
  *--ignore-not-found*) echo "${published:-}" ;;
  *"get addon/stepca-clusterissuer"*) test -z "${missing:-}" ;;
  *"get validatingadmissionpolicy "*) echo '{"items":[{},{}]}' ;;
  *"get gitrepository/nixos"*) echo '{"metadata":{"generation":2},"status":{"conditions":[{"type":"Ready","status":"True","observedGeneration":'"${observed:-2}"'}]}}' ;;
  *"create --dry-run=server -f -")
    if grep -q 'serviceAccountName: other'; then echo "publish-platform denied"; else echo "isolate-platform denied"; fi
    return 1
    ;;
  *"get clusterissuer/step-ca -o json"*) echo '{"metadata":{"uid":"issuer"},"status":{"acme":{"uri":"uri"}}}' ;;
  *"get secret/step-ca-acme-account-key"*) echo '{"metadata":{"uid":"key"},"data":{"tls.key":"test"}}' ;;
  esac
}
helm() {
  if [[ -e $sandbox/retired ]]; then echo '[{"revision":1},{"revision":2,"status":"deployed"}]'; else echo '[{"revision":1}]'; fi
}
cmctl() { test -f "$sandbox/retired" && test ! -e "$sandbox/k3s/server/manifests/flux-platform-roots.yaml.skip"; }
export -f ssh id hostname git tar nix k3s helm cmctl

reject() {
  if "$@"; then
    echo "Unexpected success: $*" >&2
    exit 1
  fi
}
reject bash "$launcher" --apply
reject bash "$launcher" "" --apply
reject bash "$launcher" "$host" --verify
reject bash "$launcher" "$host" --prepare --apply
reject env truncate=yes bash "$launcher" "$host" --prepare
reject env published=yes bash "$launcher" "$host" --prepare
reject env missing=yes bash "$launcher" "$host" --prepare
test ! -e "$marker"
bash "$launcher" erebonia.internal --prepare
test -f "$marker"
reject bash "$launcher" "$host" --prepare
reject bash "$launcher" "$host" --apply
export host=root@alias
for name in platform roots; do
  file=flux-platform
  if [[ $name == roots ]]; then file=flux-platform-roots; fi
  cp "$repo/hosts/erebonia/kubernetes/infrastructure/$name.yaml" "$manifests/$file.yaml"
done
reject env published=yes bash "$launcher" "$host" --apply
reject env observed=1 bash "$launcher" "$host" --apply
reject env fail=yes bash "$launcher" "$host" --apply
test -f "$marker"
test ! -e "$sandbox/retired"
bash "$launcher" "$host" --apply
test -f "$sandbox/retired"
test ! -e "$marker"
reject bash "$launcher" "$host" --apply

# The second migration uses the same transport and independent tools. Hold
# both roots even if the deployment has not installed the new inputs yet.
launcher=$repo/scripts/migrate-virtualization.sh
reject bash "$launcher" "$host" --verify
reject bash "$launcher" "$host" --prepare
for name in multus dev-machines-namespace macvtap-cni cluster-vlan51-nad kubevirt-operator kubevirt-cr; do
  ln -s "$launcher" "$manifests/$name.yaml"
done
reject env published=yes bash "$launcher" "$host" --prepare
reject env truncate=yes bash "$launcher" "$host" --prepare
bash "$launcher" "$host" --prepare
reject bash "$launcher" "$host" --prepare
reject bash "$launcher" "$host" --network
reject bash "$launcher" "$host" --apply
for group in network compute; do
  test -f "$manifests/flux-$group-roots.yaml.skip"
done

# Both KVM and macvtap report Kubernetes device quantities.
for count in 1 1000 1k 2Ki 0 -1 null invalid; do
  result=$(jq -n --arg count "$count" '{items:[{}, {status:{allocatable:{kvm:$count}}}]}' |
    jq --arg resource kvm -f "$repo/scripts/lib/device-allocatable.jq")
  case "$count" in
  1 | 1000 | 1k | 2Ki) test "$result" = true ;;
  *) test "$result" = false ;;
  esac
done
