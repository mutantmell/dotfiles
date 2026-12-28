#!/usr/bin/env bash
# Run inside the temporary bundle from scripts/migrate-virtualization.sh.
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
dir=/var/lib/rancher/k3s/server/manifests
bootstrap=hosts/erebonia/kubernetes/infrastructure
network=(dev-machines-namespace macvtap-cni cluster-vlan51-nad)
compute=(kubevirt-operator kubevirt-cr)
guard=docs/operations/retire-multus.yaml
k() { k3s kubectl "$@"; }
ks() { k -n kube-system "$@"; }
flux() { k -n flux-system "$@"; }
stop() {
  echo "STOP  $*" >&2; exit 1
}
absent() {
  local found
  found=$(k get "$@" --ignore-not-found -o name)
  [[ -z $found ]] || stop "Unexpected existing resources: $found"
}
unpublished() {
  absent -n kube-system "addon/flux-$1-roots"
  if [[ $1 == network ]]; then
    absent -n flux-system kustomization/multus kustomization/macvtap kustomization/guest-network
    absent -n flux-platform helmrelease/multus
  else
    absent -n flux-system kustomization/kubevirt-operator kustomization/kubevirt
  fi
}
held() {
  local roots=$dir/flux-$1-roots.yaml
  [[ -f $roots.skip && ! -L $roots.skip ]] || stop "Missing $1 skip marker"
  cmp "$bootstrap/$1-roots.yaml" "$roots" || stop "Expected $1 roots not installed"
  unpublished "$1"
}
prepare() {
  local group file name
  for group in network compute; do
    file=$dir/flux-$group-roots.yaml
    [[ ! -e $file && ! -L $file && ! -e $file.skip && ! -L $file.skip ]] || stop "Inspect $file and marker"
    unpublished "$group"
  done
  for name in multus "${network[@]}" "${compute[@]}"; do
    [[ -L $dir/$name.yaml && -f $dir/$name.yaml ]] || stop "Missing legacy $name"
    ks get "addon/$name" -o name
  done
  ks get helmcharts.helm.cattle.io/multus
  k -n kubevirt get kubevirts.kubevirt.io/kubevirt
  (
    set -C
    : >"$dir/flux-network-roots.yaml.skip"
    : >"$dir/flux-compute-roots.yaml.skip"
  )
  echo "Both roots held. Deploy normally, then run --network."
}

# Validate each reviewed input and its live child UIDs before orphaning.
# The Namespace, CRD and KubeVirt CR must survive removal of their AddOns.
children() {
  k get -f "$dir/$1.yaml" -o json |
    jq -ce --arg name "$1" '
      [.items[]?] as $list |
      (if .kind=="List" then $list else [.] end) |
      if length>0 and all(.[];
         .metadata.deletionTimestamp==null and
         .metadata.annotations["objectset.rio.cattle.io/owner-name"]==$name and
         .metadata.annotations["objectset.rio.cattle.io/owner-namespace"]=="kube-system")
      then map(.metadata.uid) | sort else error("unexpected ownership for "+$name) end'
}
addon() {
  local file=$dir/$1.yaml sum
  [[ -L $file && -f $file ]] || stop "Missing legacy link $file"
  sum=$(sha256sum <"$file")
  ks get "addon/$1" -o json | jq -er --arg path "$file" --arg sum "${sum%% *}" '
    select(.spec.source==$path and .spec.checksum==$sum and
      .metadata.deletionTimestamp==null and (.metadata.finalizers|length)==0) | .metadata.uid'
}
inspect() {
  local name
  for name; do
    addon "$name" >"$name.uid"
    children "$name" >"$name.children"
  done
}
orphan() {
  local name file original
  for name; do
    file=$dir/$name.yaml
    original=$(readlink -e "$file")
    test "$(addon "$name")" = "$(<"$name.uid")"
    test "$(children "$name")" = "$(<"$name.children")"
    unlink "$file"
    ks delete "addon/$name" --cascade=orphan --timeout=60s
    k get -f "$original" -o json | jq -ce '
      (if .kind=="List" then .items else [.] end) | map(.metadata.uid) | sort' |
      cmp - "$name.children" || stop "Child changed during $name retirement"
  done
}
ready() {
  flux wait --for=create "kustomization/$1" --timeout=3m
  flux wait --for=condition=Ready "kustomization/$1" --timeout=12m
}
network_health() {
  local root
  for root in multus macvtap guest-network; do ready "$root"; done
  k -n flux-platform wait --for=condition=Ready helmrelease/multus --timeout=2m
  ks rollout status daemonset/multus --timeout=2m
  ks rollout status daemonset/macvtap-cni --timeout=2m
  k -n dev-machines get network-attachment-definitions.k8s.cni.cncf.io/cluster-vlan51 -o json |
    jq -e '.metadata.annotations["k8s.v1.cni.cncf.io/resourceName"]=="macvtap.network.kubevirt.io/vlan51" and
      (.spec.config|fromjson|.type=="macvtap")' >/dev/null
  k get nodes -o json | jq -e --arg resource macvtap.network.kubevirt.io/vlan51 -f scripts/lib/device-allocatable.jq >/dev/null
}
if [[ $1 == --prepare ]]; then
  prepare; exit
fi
held compute
cmp "$bootstrap/virtualization.yaml" "$dir/flux-virtualization.yaml"
cmp "$bootstrap/platform.yaml" "$dir/flux-platform.yaml"
k get validatingadmissionpolicybinding scope-virtualization publish-platform isolate-platform >/dev/null
k get validatingadmissionpolicy scope-virtualization publish-platform isolate-platform -o json |
  jq -e '(.items|length)==3 and all(.items[]; .metadata.generation==.status.observedGeneration and
    (.status.typeChecking.expressionWarnings|length)==0)' >/dev/null || stop "Admission policies not ready"
flux get gitrepository/nixos -o json | jq -e '.metadata.generation as $g | .spec.suspend!=true and
  any(.status.conditions[]?; .type=="Ready" and .status=="True" and .observedGeneration==$g)' >/dev/null ||
  stop "Flux source not ready"
inspect "${compute[@]}"
case "$1" in
--network)
  held network
  ready multus-chart
  flux get helmcharts.source.toolkit.fluxcd.io/multus-v4-2-411 -o json |
    jq -e '.status.artifact.digest=="sha256:f99f7c2e930b97820702ece4bf55418563c2fab6b1b42f5494e8894d81d91202"' >/dev/null ||
    stop "Unexpected Multus chart"
  k -n flux-platform --as=system:serviceaccount:flux-system:publish-platform create \
    --dry-run=server -k hosts/erebonia/kubernetes/workloads/multus
  inspect "${network[@]}"
  revision=$(helm history multus -n kube-system -o json | jq -er '.[-1].revision')
  bash scripts/lib/retire-helmchart.sh --apply "$guard" --multus
  orphan "${network[@]}"
  held network
  unlink "$dir/flux-network-roots.yaml.skip"
  network_health
  helm history multus -n kube-system -o json | jq -e --argjson previous "$revision" '
    any(.[]; .revision==$previous) and .[-1].revision>$previous and .[-1].status=="deployed"' >/dev/null ||
    stop "Expected upgrade in original Multus history"
  k delete -f "$guard"
  echo "Network adopted. Verify guest traffic independently before --apply."
  ;;
--apply)
  [[ ! -e $dir/flux-network-roots.yaml.skip ]] || stop "Run --network first"
  absent -n kube-system addon/multus helmcharts.helm.cattle.io/multus addon/dev-machines-namespace addon/macvtap-cni addon/cluster-vlan51-nad
  absent validatingadmissionpolicy/hold-multus validatingadmissionpolicybinding/hold-multus
  network_health
  # Exercise the same named RBAC grants and admission as the two roots
  # before detaching either writer. Keep the existing objects untouched.
  for inventory in kubevirt-operator kubevirt; do
    k --as=system:serviceaccount:flux-system:publish-kubevirt apply --server-side --force-conflicts --dry-run=server \
      -k "hosts/erebonia/kubernetes/workloads/$inventory"
  done
  images=$(k kustomize hosts/erebonia/kubernetes/workloads/kubevirt-operator |
    yq -e -o=json 'select(.kind == "Deployment" and .metadata.name == "virt-operator") |
      .spec.template.spec.containers[] | select(.name == "virt-operator") | .env')
  orphan "${compute[@]}"
  held compute
  unlink "$dir/flux-compute-roots.yaml.skip"
  ready kubevirt-operator
  ready kubevirt
  k -n kubevirt rollout status deployment/virt-operator --timeout=2m
  deadline=$((SECONDS + 600))
  until k -n kubevirt get kubevirts.kubevirt.io/kubevirt -o json |
    jq -e --argjson images "$images" -f scripts/lib/kubevirt-current.jq >/dev/null; do
    ((SECONDS < deadline)) || stop "KubeVirt has not observed the pinned deployment. Inspect kubevirt/kubevirt status."
    sleep 5
  done
  for workload in deployment/virt-api deployment/virt-controller daemonset/virt-handler; do
    k -n kubevirt rollout status "$workload" --timeout=5m
  done
  k get nodes -o json | jq -e --arg resource devices.kubevirt.io/kvm -f scripts/lib/device-allocatable.jq >/dev/null
  k get virtualmachineinstances.kubevirt.io -A
  echo "KubeVirt adopted. Verify guest traffic and hardware acceleration."
  ;;
*) exit 2 ;;
esac
