#!/usr/bin/env bash
set -euo pipefail
: "${tree:?}" "${registry:?}" "${template:?}"
export STEPPATH=/var/lib/test-ca
if [[ ! -f $STEPPATH/config/ca.json ]]; then
  install -m 700 -d "$STEPPATH"
  openssl rand -hex 24 >"$STEPPATH/password"
  step ca init --name=Rehearsal --dns=10.42.0.1 --address=:9443 --provisioner=admin \
    --password-file="$STEPPATH/password" --acme
fi

mkdir -p /var/lib/proof
cd /var/lib/proof
if [[ ! -e proof.git ]]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout server.key \
    -out ca.crt -subj /CN=proof -addext subjectAltName=IP:10.42.0.1
  chown nginx:nginx server.key
  git init -b main
  git config user.name Test
  git config user.email test@example.org
  git config http.receivepack false
  cp -r "$tree" kubernetes
  chmod -R u+w kubernetes
  # Install the publisher boundary before exercising the real chart.
  infra=kubernetes/infrastructure/erebonia/kustomization.yaml
  yq -i '.resources = ["platform.yaml"] | del(.patches)' "$infra"
  issuer=kubernetes/clusters/erebonia/issuers/step-ca.yaml
  bundle=$(cat "$STEPPATH"/certs/{root_ca,intermediate_ca}.crt | base64 -w0)
  export bundle
  yq -i '.spec.acme.server = "https://10.42.0.1:9443/acme/acme/directory" |
    .spec.acme.caBundle = strenv(bundle)' "$issuer"
  base=kubernetes/bases/cert-manager
  yq -i '.spec.url = "oci://10.42.0.1:5000/cert-manager" | .spec.insecure = true' "$base/chart.yaml"
  test "$(yq '.spec.ref.digest' "$base/chart.yaml")" = "$(cat "$registry/v2/cert-manager/digest")"
  mkdir broken
  digest=$(cat "$registry/v2/broken/digest")
  export digest
  yq '.metadata.name = "broken" | .spec.url = "oci://10.42.0.1:5000/broken" |
    .spec.ref.digest = strenv(digest)' "$base/chart.yaml" >broken/chart.yaml
  yq '.metadata.name = "broken" | .spec.releaseName = "broken" |
    .spec.targetNamespace = "broken" | .spec.storageNamespace = "broken" |
    .spec.chartRef.name = "broken" | del(.spec.values)' "$base/release.yaml" >broken/release.yaml
  cp "$base/kustomization.yaml" broken/
  for version in stage base upgrade; do
    if [[ $version = base ]]; then
      yq '.resources = ["platform.yaml", "roots.yaml"]' "$tree/infrastructure/erebonia/kustomization.yaml" >"$infra"
    elif [[ $version = upgrade ]]; then
      yq -i '.spec.values.replicaCount = 2' "$base/release.yaml"
      yq -i '.metadata.annotations.rehearsal = "upgrade"' "$issuer"
    fi
    git add kubernetes broken
    git commit --allow-empty -m "$version"
    git rev-parse HEAD >"$version"
  done
  mv .git proof.git
fi

# Bind the runtime ACME and Git trust anchors without embedding private keys in Nix.
for selection in stage base upgrade; do
  jq --rawfile ca ca.crt --arg rev "$(cat "$selection")" '
    (.items[] | select(.kind == "Secret").stringData."ca.crt") = $ca |
    (.items[] | select(.kind == "GitRepository").spec.ref.commit) = $rev
  ' "$template" >"/run/root-$selection.json"
done
