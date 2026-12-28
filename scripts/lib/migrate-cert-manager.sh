#!/usr/bin/env bash
# Run from the temporary bundle delivered by scripts/migrate-cert-manager.sh.
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
server=/var/lib/rancher/k3s/server
roots=$server/manifests/flux-platform-roots.yaml
marker=$roots.skip
bootstrap=hosts/erebonia/kubernetes/infrastructure
release=cert-manager-rendered.yaml

k() { k3s kubectl "$@"; }
flux() { k -n flux-system "$@"; }
pub() { k -n flux-platform "$@"; }
stop() {
  echo "STOP  $*" >&2; exit 1
}

unpublished() {
  local found
  found=$(k -n kube-system get addon/flux-platform-roots --ignore-not-found -o name)
  [[ -z $found ]] || stop "k3s already published the platform roots"
  found=$(flux get kustomization/cert-manager kustomization/issuers --ignore-not-found -o name)
  [[ -z $found ]] || stop "Flux roots already exist"
  found=$(pub get helmrelease/cert-manager --ignore-not-found -o name)
  [[ -z $found ]] || stop "Flux already has a cert-manager release"
}

held() {
  [[ -f $marker && ! -L $marker ]] || stop "Missing k3s skip marker"
  cmp "$bootstrap/roots.yaml" "$roots" || stop "Expected platform roots not installed"
  cmp "$bootstrap/platform.yaml" "$server/manifests/flux-platform.yaml" ||
    stop "Expected platform policy not installed"
  unpublished
}

# Verify the active bindings and exercise both allowed and forbidden publication.
admission() {
  local publisher=system:serviceaccount:flux-system:publish-platform reply
  k get validatingadmissionpolicybinding publish-platform isolate-platform >/dev/null
  k get validatingadmissionpolicy publish-platform isolate-platform -o json |
    jq -e '(.items|length)==2 and all(.items[];
      .status.observedGeneration==.metadata.generation and
      (.status.typeChecking.expressionWarnings|length)==0)' >/dev/null ||
    stop "Platform admission policies are not ready"
  k kustomize hosts/erebonia/kubernetes/workloads/cert-manager |
    yq -e 'select(.kind == "HelmRelease" and .metadata.name == "cert-manager" and .spec.serviceAccountName == "install-platform")' >"$release"
  pub --as="$publisher" create --dry-run=server -f "$release"
  if reply=$(sed 's/serviceAccountName: install-platform/serviceAccountName: other/' "$release" |
    pub --as="$publisher" create --dry-run=server -f - 2>&1); then
    stop "Publisher could change the installer"
  fi
  [[ $reply == *publish-platform*denied* ]] || stop "Unexpected admission response: $reply"
  if reply=$(pub create --dry-run=server -f - 2>&1 <<'YAML'
apiVersion: v1
kind: Pod
metadata: {name: probe}
spec:
  serviceAccountName: install-platform
  securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: probe
      image: registry.k8s.io/pause:3.10
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
YAML
  ); then
    stop "Pod could use the installer account"
  fi
  [[ $reply == *isolate-platform*denied* ]] || stop "Unexpected admission response: $reply"
}

# Compare the original issuer and the ACME account without retaining key material.
identity() {
  k get clusterissuer/step-ca -o json | jq -er '.metadata.uid, .status.acme.uri'
  k -n cert-manager get secret/step-ca-acme-account-key -o json |
    jq -er '.metadata.uid, (.data["tls.key"] // error("no ACME key"))' | sha256sum
}

verify() {
  local root
  for root in cert-manager issuers; do
    flux wait --for=create "kustomization/$root" --timeout=2m
    flux wait --for=condition=Ready "kustomization/$root" --timeout=10m
  done
  pub wait --for=condition=Ready helmrelease/cert-manager --timeout=2m
  k wait --for=condition=Ready clusterissuer/step-ca --timeout=2m
  helm history cert-manager -n cert-manager -o json |
    jq -e --argjson previous "$revision" '
      any(.[]; .revision==$previous) and .[-1].revision>$previous and .[-1].status=="deployed"' >/dev/null ||
    stop "Expected an upgrade in the original Helm history"
  identity >after
  cmp before after || stop "Issuer or ACME account changed"
  cmctl check api --wait=90s
  echo "Flux adopted cert-manager and the issuer. Leave the temporary guard installed."
}

case "$1" in
--prepare)
  [[ ! -e $marker && ! -L $marker && ! -e $roots && ! -L $roots ]] ||
    stop "Roots or marker already present. Inspect before continuing"
  unpublished
  k -n kube-system get addon/stepca-clusterissuer addon/cert-manager helmcharts.helm.cattle.io/cert-manager
  k get clusterissuer/step-ca
  (
    set -C
    : >"$marker"
  )
  echo "Publication held. Deploy normally, then run --apply."
  ;;
--apply)
  held
  admission
  flux wait --for=condition=Ready gitrepository/nixos --timeout=2m
  flux get gitrepository/nixos -o json |
    jq -e '.metadata.generation as $g | .spec.suspend!=true and
      any(.status.conditions[]?; .type=="Ready" and .status=="True" and .observedGeneration==$g)' >/dev/null ||
    stop "Flux has not reconciled the current source"
  revision=$(helm history cert-manager -n cert-manager -o json | jq -er '.[-1].revision')
  identity >before
  k kustomize hosts/erebonia/kubernetes/workloads/issuers |
    yq -e 'select(.kind == "ClusterIssuer" and .metadata.name == "step-ca")' >issuer-rendered.yaml
  bash scripts/lib/retire-helmchart.sh --apply docs/operations/retire-cert-manager.yaml issuer-rendered.yaml
  held
  unlink "$marker"
  verify
  ;;
*) exit 2 ;;
esac
