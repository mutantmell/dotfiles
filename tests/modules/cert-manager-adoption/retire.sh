#!/usr/bin/env bash
# Disposable VM only. Follow docs/cert-manager-handoff.md in the same order.
set -euo pipefail
test "$(cat /etc/phase)" = legacy
test "$(cat /nix/var/nix/profiles/system/etc/phase)" = stage
k() { k3s kubectl "$@"; }
ks() { k -n kube-system "$@"; }

server=/var/lib/rancher/k3s/server
issuer=$server/manifests/stepca-clusterissuer.yaml
manifest=$server/manifests/cert-manager.yaml
archive=$server/static/charts/cert-manager.tgz
hc=helmcharts.helm.cattle.io
binding=clusterrolebinding/helm-kube-system-cert-manager
verify_addon() {
  ks get addon/"$1" -o json | jq -er --arg source "$2" '
    select(.spec.source==$source and .metadata.deletionTimestamp==null and
      (.metadata.finalizers|length)==0) | .metadata.uid'
}
test "$issuer" -ef /var/lib/proof/kubernetes/clusters/erebonia/issuers/step-ca.yaml
issuer_uid=$(verify_addon stepca-clusterissuer "$issuer")
k get clusterissuer/step-ca -o json | jq -e --argjson intended "$(yq -o=json '.spec' "$issuer")" '
  .metadata.deletionTimestamp==null and (.metadata.finalizers|length)==0 and
  .metadata.annotations["objectset.rio.cattle.io/owner-name"]=="stepca-clusterissuer" and
  .spec.acme.server==$intended.acme.server and .spec.acme.caBundle==$intended.acme.caBundle and
  .spec.acme.privateKeySecretRef==$intended.acme.privateKeySecretRef and
  .spec.acme.solvers==$intended.acme.solvers'
test "$issuer_uid" = "$(verify_addon stepca-clusterissuer "$issuer")"
unlink "$issuer"
ks delete addon/stepca-clusterissuer --cascade=orphan

original=$(readlink -f "$manifest")
original_archive=$(readlink -f "$archive")
[[ $original == /nix/store/* && $original_archive == /nix/store/* ]]
cmp "$archive" /etc/chart.tgz
addon_uid=$(verify_addon cert-manager "$manifest")
binding_uid=$(k get "$binding" -o jsonpath='{.metadata.uid}')
CHART_UID=$(ks get "$hc" cert-manager -o json | jq -er '
  select(.metadata.deletionTimestamp==null and
    .metadata.finalizers==["wrangler.cattle.io/on-helm-chart-remove"]) | .metadata.uid')
test -z "$(ks get job/helm-delete-cert-manager helmchartconfigs.helm.cattle.io/cert-manager --ignore-not-found -o name)"
ks get job/helm-install-cert-manager -o json | jq -e '.status.succeeded==1 and (.status.active // 0)==0'
unlink "$manifest"
ks patch "$hc" cert-manager --type=merge \
  -p '{"metadata":{"annotations":{"helmcharts.helm.cattle.io/unmanaged":"true"}},"spec":{"failurePolicy":"abort"}}'
k create -f /etc/guard.yaml
k wait --for=jsonpath='{.status.observedGeneration}'=1 validatingadmissionpolicy/hold-cert-manager --timeout=60s
k get validatingadmissionpolicy hold-cert-manager -o json | jq -e '(.status.typeChecking.expressionWarnings|length)==0'
ks get "$hc" cert-manager -o json | jq -e --arg uid "$CHART_UID" '
  .metadata.uid==$uid and .metadata.deletionTimestamp==null and
  .metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]=="true" and .spec.failurePolicy=="abort"'
ks delete job/helm-install-cert-manager --cascade=foreground
deny() {
  if ks "$@" --dry-run=server >/tmp/answer 2>&1; then return 1; fi
  grep -F 'cert-manager migration guard' /tmp/answer
}
inactive() {
  ks get jobs,pods -o json | jq -e 'all(.items[]; .metadata.name | test("^helm-(install|delete)-cert-manager")|not)'
}
inactive
deny annotate "$hc" cert-manager helmcharts.helm.cattle.io/unmanaged-
deny create job helm-install-cert-manager --image=invalid
deny create job helm-delete-cert-manager --image=invalid
helm history cert-manager -n cert-manager -o json | jq -e 'length==1 and .[0].status=="deployed"'
ks delete "$hc" cert-manager --wait=false
inactive
patch=$(ks get "$hc" cert-manager -o json | jq -ec --arg uid "${CHART_UID:?}" '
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
k get "$binding" -o json | jq -e --arg uid "$binding_uid" '
  .metadata.uid==$uid and .metadata.annotations["objectset.rio.cattle.io/owner-name"]=="cert-manager" and
  .roleRef.name=="cluster-admin" and .subjects==[{kind:"ServiceAccount",namespace:"kube-system",name:"helm-cert-manager"}]'
test "$addon_uid" = "$(verify_addon cert-manager "$manifest")"
k delete "$binding"
ks delete addon/cert-manager
helm history cert-manager -n cert-manager -o json | jq -e 'length==1 and .[0].status=="deployed"'
test -L "$archive"
test "$(readlink -f "$archive")" = "$original_archive"
unlink "$archive"
