#!/usr/bin/env bash
# Shared with the disposable cert-manager adoption test. Invoke through
# scripts/retire-cert-manager.sh, which verifies the production target.
set -euo pipefail
shopt -s inherit_errexit
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
mode=$1
guard=$2
desired=$3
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
manifest=$server/manifests/cert-manager.yaml
archive=$server/static/charts/cert-manager.tgz
hc=helmcharts.helm.cattle.io
binding=clusterrolebinding/helm-kube-system-cert-manager
job=job/helm-install-cert-manager

# Match the actual symlink against the running generation's tmpfiles input.
original_link() {
  local expected
  expected=$(awk -v path="'$1'" '$2==path {print $7}' /run/current-system/etc/tmpfiles.d/10-k3s.conf)
  test -L "$1" && test "$1" -ef "$expected" && readlink -e "$1"
}
addon_uid() {
  ks get addon/"$1" -o json | jq -er --arg source "$2" '
    select(.spec.source==$source and .metadata.deletionTimestamp==null and
      (.metadata.finalizers|length)==0) | .metadata.uid'
}
binding_uid() {
  k get "$binding" -o json | jq -er '
    select(.metadata.deletionTimestamp==null and
      .metadata.annotations["objectset.rio.cattle.io/owner-name"]=="cert-manager" and
      .roleRef.name=="cluster-admin" and
      .subjects==[{kind:"ServiceAccount",namespace:"kube-system",name:"helm-cert-manager"}]) |
    .metadata.uid'
}
history() {
  helm history cert-manager -n cert-manager --max 256 -o json |
    jq -ceS 'if length>0 and .[-1].status=="deployed" and .[-1].chart=="cert-manager-v1.20.2"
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
  current_identity=$(identity)
  test "$current_history" = "$baseline"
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
  ks get jobs,pods -o json | jq -e 'all(.items[]; .metadata.name | test("^helm-(install|delete)-cert-manager")|not)' >/dev/null
}
deny() {
  local answer
  if answer=$(ks "$@" --dry-run=server 2>&1); then return 1; fi
  grep -F 'cert-manager migration guard' <<<"$answer"
}

echo "Checking running inputs, staged profile, legacy writers and release health"
test -r "$guard"
profile=/nix/var/nix/profiles/system
staged=$profile/etc/tmpfiles.d/10-k3s.conf
grep -Fq '/manifests/flux-platform.yaml' "$staged"
awk '/(stepca-clusterissuer|cert-manager|flux-platform-roots)\.yaml|cert-manager\.tgz/ {exit 1}' "$staged"
test "$profile/etc/systemd/system/k3s.service" -ef /run/current-system/etc/systemd/system/k3s.service
original_issuer=$(original_link "$issuer")
original=$(original_link "$manifest")
original_archive=$(original_link "$archive")
echo "d2a50bd44a09d838c2576a8f3dfca1524597c7393cf8d82ab3ec8a465b9eeb79  $archive" | sha256sum -c -
issuer_uid=$(addon_uid stepca-clusterissuer "$issuer")
chart_addon_uid=$(addon_uid cert-manager "$manifest")
grant_uid=$(binding_uid)
intended=$(yq -o=json '.spec.acme' "$desired")
k get clusterissuer/step-ca -o json | jq -e --argjson expected "$intended" '
  .metadata.annotations["objectset.rio.cattle.io/owner-name"]=="stepca-clusterissuer" and
  .spec.acme.server==$expected.server and .spec.acme.caBundle==$expected.caBundle and
  .spec.acme.privateKeySecretRef==$expected.privateKeySecretRef and
  .spec.acme.solvers==$expected.solvers' >/dev/null
chart_spec=$(yq -o=json '.items[0].spec' "$original")
chart_uid=$(ks get "$hc" cert-manager -o json | jq -er --argjson expected "$chart_spec" '
  select(.metadata.deletionTimestamp==null and
    .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]==null and
    .spec.chart==$expected.chart and .spec.targetNamespace=="cert-manager" and
    .spec.valuesContent==$expected.valuesContent and
    .metadata.finalizers==["wrangler.cattle.io/on-helm-chart-remove"]) | .metadata.uid')
absent validatingadmissionpolicy/hold-cert-manager validatingadmissionpolicybinding/hold-cert-manager
k create -f "$guard" --dry-run=server >/dev/null
absent -n flux-system kustomization/cert-manager kustomization/issuers
absent -n flux-platform helmrelease/cert-manager
absent -n kube-system job/helm-delete-cert-manager helmchartconfigs.helm.cattle.io/cert-manager
installer=$(ks get "$job" --ignore-not-found -o name)
if [[ -n $installer ]]; then
  ks get "$job" -o json | jq -e '.status.succeeded==1 and (.status.active // 0)==0' >/dev/null
fi
ks get pods -o json | jq -e 'all(.items[];
  (.metadata.name|test("^helm-(install|delete)-cert-manager")|not) or
  ((.metadata.name|startswith("helm-install-cert-manager-")) and .status.phase=="Succeeded"))' >/dev/null
baseline=$(history)
account=$(identity)
verify_release
echo "Preflight passed. HelmChart $chart_uid, deployed revision $(jq '.[-1].revision' <<<"$baseline")"
if [[ $mode == --check ]]; then exit 0; fi

phase="issuer retirement"
echo "Retiring the issuer AddOn with orphan propagation"
test "$issuer_uid" = "$(addon_uid stepca-clusterissuer "$issuer")"
test "$(original_link "$issuer")" = "$original_issuer"
unlink "$issuer"
ks delete addon/stepca-clusterissuer --cascade=orphan --timeout=60s
verify_release

phase="chart quiescence"
echo "Quiescing the k3s HelmChart and installing the temporary admission guard"
test "$(original_link "$manifest")" = "$original"
unlink "$manifest"
quiesce=$(jq -cn --arg uid "$chart_uid" '{
  metadata:{uid:$uid,annotations:{"helmcharts.helm.cattle.io/unmanaged":"true"}},
  spec:{failurePolicy:"abort"}}')
ks patch "$hc" cert-manager --type=merge -p "$quiesce"
k create -f "$guard"
k wait --for=jsonpath='{.status.observedGeneration}'=1 validatingadmissionpolicy/hold-cert-manager --timeout=60s
k get validatingadmissionpolicy hold-cert-manager -o json | jq -e '(.status.typeChecking.expressionWarnings|length)==0' >/dev/null
ks get "$hc" cert-manager -o json | jq -e --arg uid "$chart_uid" '
  .metadata.uid==$uid and .metadata.deletionTimestamp==null and
  .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]=="true" and .spec.failurePolicy=="abort"' >/dev/null
if [[ -n $installer ]]; then ks delete "$job" --cascade=foreground --timeout=60s; fi
inactive
deny annotate "$hc" cert-manager helmcharts.helm.cattle.io/unmanaged-
deny create job helm-install-cert-manager --image=invalid
deny create job helm-delete-cert-manager --image=invalid
verify_release

phase="guarded chart retirement"
echo "Retiring the chart writer without uninstalling the release"
ks delete "$hc" cert-manager --wait=false
inactive
patch=$(ks get "$hc" cert-manager -o json | jq -ec --arg uid "$chart_uid" '
  select(.metadata.uid==$uid and .metadata.deletionTimestamp!=null
    and .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]=="true"
    and .spec.failurePolicy=="abort"
    and .metadata.finalizers==["wrangler.cattle.io/on-helm-chart-remove"]) |
  [{op:"test",path:"/metadata/uid",value:$uid},
   {op:"test",path:"/metadata/resourceVersion",value:.metadata.resourceVersion},
   {op:"test",path:"/metadata/finalizers/0",value:.metadata.finalizers[0]},
   {op:"remove",path:"/metadata/finalizers/0"}]')
ks patch "$hc" cert-manager --type=json -p "$patch"
ks wait --for=delete "$hc/cert-manager" sa/helm-cert-manager --timeout=60s
inactive
deny create -f "$original"

phase="residual cleanup"
test "$grant_uid" = "$(binding_uid)"
test "$chart_addon_uid" = "$(addon_uid cert-manager "$manifest")"
k delete "$binding" --timeout=60s
ks delete addon/cert-manager --timeout=60s
absent -n kube-system addon/stepca-clusterissuer addon/cert-manager "$hc/cert-manager" \
  sa/helm-cert-manager secret/chart-values-cert-manager configmap/chart-content-cert-manager
absent "$binding"
verify_release
test "$(original_link "$archive")" = "$original_archive"
unlink "$archive"
echo "Legacy writers retired. The release, ACME identity and history are intact. Leave the guard in place and activate staging."
