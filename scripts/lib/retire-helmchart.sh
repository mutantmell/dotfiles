#!/usr/bin/env bash
# Shared guarded retirement. Accept only the two rehearsed release shapes.
set -euo pipefail
shopt -s inherit_errexit
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
mode=$1
guard=$2
desired=$3
if [[ $desired == --multus ]]; then
  name=multus
  target=kube-system
  chart=rke2-multus-v4.2.411
  root=flux-network-roots
  digest=f99f7c2e930b97820702ece4bf55418563c2fab6b1b42f5494e8894d81d91202
else
  name=cert-manager
  target=cert-manager
  chart=cert-manager-v1.20.2
  root=flux-platform-roots
  digest=d2a50bd44a09d838c2576a8f3dfca1524597c7393cf8d82ab3ec8a465b9eeb79
fi
case "$mode" in --check | --apply) ;; *) exit 2 ;; esac
exec 9</var/lib/rancher/k3s/server/manifests
flock -n 9 || {
  echo "Another retirement is running" >&2
  exit 1
}

phase="preflight"
trap 'echo "Stopped during $phase (line $LINENO). Inspect current state before continuing." >&2' ERR
k() { k3s kubectl "$@"; }
ks() { k -n kube-system "$@"; }
server=/var/lib/rancher/k3s/server
issuer=$server/manifests/stepca-clusterissuer.yaml
manifest=$server/manifests/$name.yaml
archive=$server/static/charts/$name.tgz
hc=helmcharts.helm.cattle.io
binding=clusterrolebinding/helm-kube-system-$name
job=job/helm-install-$name

# Resolve only the three expected k3s links. The AddOn checksums and the
# pinned chart digest below authenticate the bytes before any unlink.
original_link() {
  [[ -L $1 && -f $1 ]] || {
    echo "Missing legacy file link: $1" >&2
    return 1
  }
  readlink -e "$1"
}
addon_uid() {
  local digest
  digest=$(sha256sum <"$3")
  ks get addon/"$1" -o json | jq -er --arg source "$2" --arg checksum "${digest%% *}" --arg gvk "$4" '
    select(.spec.source==$source and .spec.checksum==$checksum and
      .metadata.annotations["addon.k3s.cattle.io/gvks"]==$gvk and
      .metadata.deletionTimestamp==null and (.metadata.finalizers|length)==0) | .metadata.uid'
}
# k3s tracks AddOn children by objectset annotations, not just ownerReferences.
# Each reviewed AddOn declares exactly one kind. Check that kind cluster-wide.
addon_inventory() {
  k get "$1" -A -o json | jq -e --arg parent "$2" --arg uid "$3" --argjson expected "$4" '
    [.items[] | .metadata |
      select((.annotations["objectset.rio.cattle.io/owner-gvk"]=="k3s.cattle.io/v1, Kind=Addon" and
        .annotations["objectset.rio.cattle.io/owner-namespace"]=="kube-system" and
        .annotations["objectset.rio.cattle.io/owner-name"]==$parent) or
        any(.ownerReferences[]?; .uid==$uid)) | [.namespace,.name]] == $expected or
      error("unexpected AddOn inventory for " + $parent)' >/dev/null
}
installer_uid() {
  local live
  live=$(ks get "$job" --ignore-not-found -o json)
  if [[ -z $live ]]; then return; fi
  jq -er --arg name "$name" --arg chart "$chart_uid" '
    if .metadata.deletionTimestamp==null and
      (.metadata.ownerReferences | length)==1 and
      (.metadata.ownerReferences[0] | .apiVersion=="helm.cattle.io/v1" and
        .kind=="HelmChart" and .name==$name and .uid==$chart) and
      .spec.template.spec.serviceAccountName==("helm-"+$name) and
      .status.succeeded==1 and (.status.active // 0)==0 and (.status.terminating // 0)==0 and
      any(.status.conditions[]?; .type=="Complete" and .status=="True")
    then .metadata.uid else error("unexpected installer ownership or status") end' <<<"$live"
}
binding_uid() {
  k get "$binding" -o json | jq -er --arg name "$name" '
    select(.metadata.deletionTimestamp==null and
      .metadata.annotations["objectset.rio.cattle.io/owner-name"]==$name and
      .metadata.annotations["objectset.rio.cattle.io/owner-gvk"]=="helm.cattle.io/v1, Kind=HelmChart" and
      .metadata.annotations["objectset.rio.cattle.io/owner-namespace"]=="kube-system" and
      .roleRef.name=="cluster-admin" and
      .subjects==[{kind:"ServiceAccount",namespace:"kube-system",name:("helm-"+$name)}]) |
    .metadata.uid'
}
history() {
  helm history "$name" -n "$target" --max 256 -o json |
    jq -ceS --arg chart "$chart" 'if length>0 and .[-1].status=="deployed" and .[-1].chart==$chart
      then . else error("unexpected Helm revision: " + (.[-1] | {revision,chart,status} | tostring)) end'
}
identity() {
  k get clusterissuer/step-ca -o json | jq -ceS '
    select(.metadata.deletionTimestamp==null and (.metadata.finalizers|length)==0 and
      any(.status.conditions[]; .type=="Ready" and .status=="True")) |
    [.metadata.uid,.spec.acme,.status.acme.uri]'
  # Never print private material or pass it on command lines.
  k -n cert-manager get secret/step-ca-acme-account-key -o json |
    jq -er '.metadata.uid, (.data["tls.key"] // error("missing ACME key"))' | sha256sum
}
verify_release() {
  local current_history current_identity
  current_history=$(history)
  test "$current_history" = "$baseline"
  if [[ $name == multus ]]; then
    ks rollout status daemonset/multus --timeout=90s
    return
  fi
  current_identity=$(identity)
  test "$current_identity" = "$account"
  k -n cert-manager wait --for=condition=Available --timeout=30s \
    deployment/cert-manager deployment/cert-manager-webhook deployment/cert-manager-cainjector
}
absent() {
  local found
  found=$(k get "$@" --ignore-not-found -o name)
  if [[ -n $found ]]; then
    echo "Unexpected resources: $found" >&2
    return 1
  fi
}
inactive() {
  ks get jobs,pods -o json | jq -e --arg name "$name" 'all(.items[]; .metadata.name | test("^helm-(install|delete)-"+$name)|not)' >/dev/null
}
deny() {
  local answer
  if answer=$(ks "$@" --dry-run=server 2>&1); then return 1; fi
  grep -F "$name migration guard" <<<"$answer"
}

echo "Checking legacy inputs, writers and release health"
test -r "$guard"
marker=$server/manifests/$root.yaml.skip
absent -n kube-system "addon/$root"
original=$(original_link "$manifest")
original_archive=$(original_link "$archive")
echo "$digest  $archive" | sha256sum -c -
chart_addon=("$name" "$manifest" "$original" 'helm.cattle.io/v1, Kind=HelmChart')
chart_addon_uid=$(addon_uid "${chart_addon[@]}")
addon_inventory "$hc" "$name" "$chart_addon_uid" "[[\"kube-system\",\"$name\"]]"
grant_uid=$(binding_uid)
if [[ $name == cert-manager ]]; then
  original_issuer=$(original_link "$issuer")
  issuer_addon=(stepca-clusterissuer "$issuer" "$original_issuer" 'cert-manager.io/v1, Kind=ClusterIssuer')
  issuer_uid=$(addon_uid "${issuer_addon[@]}")
  addon_inventory clusterissuers.cert-manager.io stepca-clusterissuer "$issuer_uid" '[[null,"step-ca"]]'
  intended=$(yq -o=json '.spec.acme' "$desired")
  k get clusterissuer/step-ca -o json | jq -e --argjson expected "$intended" '
  .metadata.annotations["objectset.rio.cattle.io/owner-name"]=="stepca-clusterissuer" and
  .spec.acme.server==$expected.server and .spec.acme.caBundle==$expected.caBundle and
  .spec.acme.privateKeySecretRef==$expected.privateKeySecretRef and
  .spec.acme.solvers==$expected.solvers' >/dev/null
  absent -n flux-system kustomization/issuers
  account=$(identity)
fi
# Only the two observed k3s defaults may augment the pinned manifest.
# Full equality rejects set, valuesSecrets, chartContent and future overrides.
chart_spec=$(yq -o=json '.items[0].spec' "$original" | jq -ce --arg target "$target" '
  select((keys==["bootstrap","chart","createNamespace","targetNamespace","valuesContent"]) and
    .targetNamespace==$target and .createNamespace==($target!="kube-system") and .bootstrap==false) |
  . + {driver:"secret",failurePolicy:"reinstall"}')
chart_uid=$(ks get "$hc" $name -o json | jq -er --argjson expected "$chart_spec" '
  if .metadata.deletionTimestamp==null and
    .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]==null and
    .spec==$expected and
    .metadata.finalizers==["wrangler.cattle.io/on-helm-chart-remove"]
  then .metadata.uid else error("unexpected HelmChart spec or state") end')
absent validatingadmissionpolicy/hold-$name validatingadmissionpolicybinding/hold-$name
k create -f "$guard" --dry-run=server >/dev/null
absent -n flux-system "kustomization/$name"
absent -n flux-platform helmrelease/$name
absent -n kube-system job/helm-delete-$name helmchartconfigs.helm.cattle.io/$name
installer=$(installer_uid)
ks get pods -o json | jq -e --arg name "$name" 'all(.items[];
  (.metadata.name|test("^helm-(install|delete)-"+$name)|not) or
  ((.metadata.name|startswith("helm-install-"+$name+"-")) and .status.phase=="Succeeded"))' >/dev/null
baseline=$(history)
verify_release
echo "Preflight passed. HelmChart $chart_uid, deployed revision $(jq '.[-1].revision' <<<"$baseline")"
if [[ $mode == --check ]]; then exit 0; fi

[[ -f $marker && ! -L $marker ]] || {
  echo "Refusing retirement without the k3s skip marker" >&2
  exit 1
}
if [[ $name == cert-manager ]]; then
  phase="issuer retirement"
  echo "Retiring the issuer AddOn with orphan propagation"
  test "$issuer_uid" = "$(addon_uid "${issuer_addon[@]}")"
  test "$(original_link "$issuer")" = "$original_issuer"
  unlink "$issuer"
  ks delete addon/stepca-clusterissuer --cascade=orphan --timeout=60s
  verify_release

fi
phase="chart quiescence"
echo "Quiescing the k3s HelmChart and installing the temporary admission guard"
test "$(original_link "$manifest")" = "$original"
version=$(ks get "$hc" $name -o json | jq -er --arg uid "$chart_uid" --argjson expected "$chart_spec" '
  select(.metadata.uid==$uid and .metadata.deletionTimestamp==null and .spec==$expected) |
  .metadata.resourceVersion')
quiesce=$(jq -cn --arg uid "$chart_uid" --arg version "$version" '{
  metadata:{uid:$uid,resourceVersion:$version,annotations:{"helmcharts.helm.cattle.io/unmanaged":"true"}},
  spec:{failurePolicy:"abort"}}')
unlink "$manifest"
ks patch "$hc" $name --type=merge -p "$quiesce"
k create -f "$guard"
k wait --for=jsonpath='{.status.observedGeneration}'=1 validatingadmissionpolicy/hold-$name --timeout=60s
k get validatingadmissionpolicy hold-$name -o json | jq -e '(.status.typeChecking.expressionWarnings|length)==0' >/dev/null
ks get "$hc" $name -o json | jq -e --arg uid "$chart_uid" '
  .metadata.uid==$uid and .metadata.deletionTimestamp==null and
  .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]=="true" and .spec.failurePolicy=="abort"' >/dev/null
# Verify admission before deleting the completed Job, so a new installer
# cannot take its name between the final UID check and foreground deletion.
deny create job helm-install-$name --image=invalid
current_installer=$(installer_uid)
test "$current_installer" = "$installer"
if [[ -n $installer ]]; then
  echo "Removing completed installer Job $installer for HelmChart $chart_uid"
  ks delete "$job" --cascade=foreground --timeout=60s
fi
inactive
deny annotate "$hc" $name helmcharts.helm.cattle.io/unmanaged-
deny create job helm-install-$name --image=invalid
deny create job helm-delete-$name --image=invalid
verify_release

phase="guarded chart retirement"
echo "Retiring the chart writer without uninstalling the release"
ks delete "$hc" $name --wait=false
inactive
patch=$(ks get "$hc" $name -o json | jq -ec --arg uid "$chart_uid" '
  select(.metadata.uid==$uid and .metadata.deletionTimestamp!=null
    and .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]=="true"
    and .spec.failurePolicy=="abort"
    and .metadata.finalizers==["wrangler.cattle.io/on-helm-chart-remove"]) |
  [{op:"test",path:"/metadata/uid",value:$uid},
   {op:"test",path:"/metadata/resourceVersion",value:.metadata.resourceVersion},
   {op:"test",path:"/metadata/finalizers/0",value:.metadata.finalizers[0]},
   {op:"remove",path:"/metadata/finalizers/0"}]')
ks patch "$hc" $name --type=json -p "$patch"
ks wait --for=delete "$hc/$name" sa/helm-$name --timeout=60s
inactive
deny create -f "$original"

phase="residual cleanup"
test "$grant_uid" = "$(binding_uid)"
test "$chart_addon_uid" = "$(addon_uid "${chart_addon[@]}")"
addon_inventory "$hc" $name "$chart_addon_uid" '[]'
k delete "$binding" --timeout=60s
ks delete addon/$name --timeout=60s
absent -n kube-system "addon/$name" "$hc/$name" \
  sa/helm-$name secret/chart-values-$name configmap/chart-content-$name
absent "$binding"
verify_release
test "$(original_link "$archive")" = "$original_archive"
unlink "$archive"
echo "Legacy writers retired. The release and history are intact. Leave the guard in place."
