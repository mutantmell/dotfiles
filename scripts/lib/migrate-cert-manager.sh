#!/usr/bin/env bash
# Runs on Erebonia inside the pinned tool shell. The SSH launcher supplies
# the reviewed stage revision. Nothing here gets installed on the host.
set -Eeuo pipefail
shopt -s inherit_errexit
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
umask 077
profile=/nix/var/nix/profiles/system
state=/persist/cert-manager-rollout
tmp=$(dirname "$0")
phase=preflight
trap 'echo "Stopped during $phase at line $LINENO. Inspect the profile, boot entry and live writers before continuing." >&2' ERR

k() { k3s kubectl --request-timeout=30s "$@"; }
flux() { k -n flux-system "$@"; }
pub() { k -n flux-platform "$@"; }
cm() { k -n cert-manager "$@"; }
pass() { echo "PASS  $*"; }
stop() {
  echo "STOP  $*" >&2; exit 1
}

prepare() {
  # Pin local Git objects without changing the checkout used by later rebuilds.
  test "$(git symbolic-ref --short HEAD)" = main
  local dirty rev name ref
  dirty=$(git status --porcelain)
  [[ -z $dirty ]] || stop "Use a clean /etc/nixos on updated main"
  git merge-base --is-ancestor "$stage_rev" "$adopt_rev"
  git merge-base --is-ancestor "$adopt_rev" HEAD
  git diff --exit-code "$stage_rev" "$adopt_rev" -- kubernetes ':(glob)**/.sourceignore' ':(glob)**/.gitattributes'
  for name in stage adopt; do
    if [[ $name == stage ]]; then rev=$stage_rev; else rev=$adopt_rev; fi
    ref="git+file:///etc/nixos?rev=$rev"
    nix flake metadata --json "$ref" | jq -e --arg rev "$rev" '.revision==$rev' >/dev/null
    if [[ $mode != --verify ]]; then
      nix build "$ref#nixosConfigurations.erebonia.config.system.build.toplevel" --out-link "$state/$name"
    fi
    test "$state/$name" -ef "$(nix path-info "$ref#nixosConfigurations.erebonia.config.system.build.toplevel")"
  done
  git show "$stage_rev:docs/operations/retire-cert-manager.yaml" >"$tmp/guard"
  git show "$stage_rev:kubernetes/clusters/erebonia/issuers/step-ca.yaml" >"$tmp/issuer"
  git show "$stage_rev:kubernetes/bases/cert-manager/release.yaml" >"$tmp/release"
}

preview() {
  local plan
  test /run/current-system/kernel -ef "$1/kernel"
  test /run/current-system/etc/systemd/system/k3s.service -ef "$1/etc/systemd/system/k3s.service"
  plan=$(LC_ALL=C SYSTEMD_COLORS=0 "$1/bin/switch-to-configuration" dry-activate 2>&1)
  printf '%s\n' "$plan"
  # Only the observed tmpfiles actions and D-Bus reload are expected.
  awk '
    /^would activate the configuration\.\.\.$/ {seen=1;next}
    /^would (stop|start|restart) the following units: systemd-tmpfiles-resetup\.service$/ {next}
    /^would reload the following units: dbus(-broker)?\.service$/ {next}
    /would / {bad=1}
    END {exit (!seen || bad)}
  ' <<<"$plan" || stop "Unexpected activation plan"
}

boot_default() {
  test "$profile" -ef "$1"
  local entry_file
  for entry_file in /sys/firmware/efi/efivars/LoaderEntryOneShot-*; do
    [[ ! -e $entry_file ]] || stop "Conflicting one-shot boot entry"
  done
  bootctl list --json=short | jq -e --arg init "init=$1/init" '
    [.[]|select(.isDefault)] | length==1 and
    (.[0].cmdline | split(" ") | map(select(startswith("init="))))==[$init]' >/dev/null
}
arm() {
  (
    umask 022
    nix-env --profile "$profile" --set "$1"
    "$1/bin/switch-to-configuration" boot
  )
  boot_default "$1"
  pass "Selected boot entry $1"
}
activate() {
  boot_default "$1"
  preview "$1"
  (
    umask 022
    "$1/bin/switch-to-configuration" test
  )
  test /run/current-system -ef "$1"
  boot_default "$1"
  compare_continuity
}

# Record only public identities and a one-way digest of the ACME Secret.
guests() {
  k -n dev-machines get vmi -o json | jq -ceS '
    if all(.items[]; .status.phase=="Running" and .metadata.deletionTimestamp==null and
       (.status.activePods|length)>0)
    then [.items[]|[.metadata.name,.metadata.uid,.status.nodeName,.status.activePods]] | sort
    else error("dev-machine not running") end'
}
continuity() {
  cat /proc/sys/kernel/random/boot_id
  systemctl is-active k3s
  systemctl show k3s -p MainPID -p InvocationID
  guests
}
compare_continuity() {
  continuity >"$tmp/current"
  cmp "$state/baseline/continuity" "$tmp/current" || stop "Host, k3s or dev-machine changed"
  pass "Host, k3s and dev-machine instance identities unchanged"
}
identity() {
  k get clusterissuer/step-ca -o json | jq -ceS '
    .metadata.generation as $g |
    select(.metadata.deletionTimestamp==null and .status.acme.uri!=null and
      any(.status.conditions[]; .type=="Ready" and .status=="True" and .observedGeneration==$g)) |
    [.metadata.uid,.status.acme.uri,.spec.acme]'
  cm get secret/step-ca-acme-account-key -o json |
    jq -er '.metadata.uid, (.data["tls.key"] // error("missing account key"))' | sha256sum
  k get certificates.cert-manager.io -A -o json | jq -ce '
    if all(.items[]; .metadata.generation as $g | .metadata.deletionTimestamp==null and
      any(.status.conditions[]; .type=="Ready" and .status=="True" and .observedGeneration==$g))
    then [.items[]|[.metadata.namespace,.metadata.name,.metadata.uid,.spec.secretName]]|sort
    else error("unhealthy certificate") end'
}
compare_identity() {
  identity >"$tmp/identity"
  cmp "$state/baseline/identity" "$tmp/identity" || stop "Issuer, account or certificates changed"
  cmctl check api --wait=90s
  pass "Issuer, ACME key, certificates and webhook"
}
history() {
  helm history cert-manager -n cert-manager --max 256 -o json |
    jq -er 'select(.[-1].status=="deployed")|.[-1].revision'
}

history_uid() {
  cm get "secret/sh.helm.release.v1.cert-manager.v$1" -o json | jq -er '.metadata.uid'
}
compare_history() {
  local previous
  previous=$(<"$state/baseline/revision")
  if [[ $1 == upgrade ]]; then
    test "$(history)" -gt "$previous"
  else
    test "$(history)" -eq "$previous"
  fi
  test "$(history_uid "$previous")" = "$(<"$state/baseline/history-uid")"
}

# Retry only observations while controllers converge. Never retry a mutation.
await_ready() {
  echo "Checking $*"
  local deadline=$((SECONDS + 600))
  until "$@"; do
    ((SECONDS < deadline)) || stop "Timed out waiting for $*"
    sleep 5
  done
}
ready() {
  jq -e --arg test "$1" --arg rev "${2:-}" --argjson count "${3:-0}" '
    .metadata.generation as $g | .spec.suspend!=true and
    any(.status.conditions[]?; .type=="Ready" and .status=="True" and .observedGeneration==$g) and
    (if $test=="source" then
       .spec.url=="https://forgejo.internal/mutantmell-net/dotfiles.git" and
       .spec.ref=={commit:$rev} and .status.artifact.revision==("sha1:"+$rev)
     elif $test=="root" then
       .status.lastAppliedRevision==("sha1:"+$rev) and (.status.inventory.entries|length)==$count
     elif $test=="chart" then
       .status.artifact.digest=="sha256:d2a50bd44a09d838c2576a8f3dfca1524597c7393cf8d82ab3ec8a465b9eeb79"
     else true end)' >/dev/null
}
source_ready() { flux get gitrepository/nixos -o json | ready source "$1"; }
root_ready() { flux get "kustomization/$1" -o json | ready root "$2" "$3"; }
chart_ready() { pub get ocirepository/cert-manager-v1-20-2 -o json | ready chart; }
release_ready() { pub get helmrelease/cert-manager -o json | ready release; }
running_images() {
  local images
  images=$(yq -o=json '.spec.values' "$tmp/release")
  cm get pods -o json | jq -e --argjson values "$images" '
    [.items[] | select(.metadata.deletionTimestamp==null and .status.phase=="Running") |
      .status.containerStatuses[]? | select(.ready) | .imageID] as $ids |
    {controller:$values.image,webhook:$values.webhook.image,cainjector:$values.cainjector.image} |
    to_entries | all(.[]; . as $pin |
      ($ids | index("quay.io/jetstack/cert-manager-"+$pin.key+"@"+$pin.value.digest)) != null)' >/dev/null
}
denied() {
  local policy=$1 reply
  shift
  if reply=$(pub "$@" --dry-run=server 2>&1); then stop "Admission allowed $*"; fi
  [[ $reply == *ValidatingAdmissionPolicy*"$policy"*denied* ]] || stop "Unexpected denial: $reply"
}
policy_ready() {
  k get validatingadmissionpolicy publish-platform isolate-platform -o json |
    jq -e '(.items|length)==2 and all(.items[];
      .status.observedGeneration==.metadata.generation and
      (.status.typeChecking.expressionWarnings|length)==0)' >/dev/null
}
forbid() {
  local reply
  reply=$(k --as="system:serviceaccount:flux-system:$id" auth can-i "$@" || true)
  [[ $reply == no ]] || stop "Expected denial for $id $*"
}
admission() {
  await_ready policy_ready
  k get validatingadmissionpolicybinding publish-platform isolate-platform >/dev/null
  local id
  for id in nixos publish-platform publish-issuers; do
    forbid impersonate serviceaccounts/install-platform -n flux-platform
    forbid create serviceaccounts/install-platform --subresource=token -n flux-platform
    forbid patch gitrepositories/nixos -n flux-system
    forbid patch kustomizations/cert-manager -n flux-system
    forbid create kustomizations -n flux-system
    forbid patch validatingadmissionpolicies/publish-platform
    if [[ $id != publish-platform ]]; then
      forbid create helmreleases -n flux-platform
      forbid patch ocirepositories -n flux-platform
    fi
  done
  if [[ $1 == stage ]]; then
    local publisher=system:serviceaccount:flux-system:publish-platform remaining
    remaining=$(flux get kustomization/cert-manager kustomization/issuers --ignore-not-found -o name)
    test -z "$remaining"
    pub --as="$publisher" create --dry-run=server -f "$tmp/release"
    sed 's/serviceAccountName: install-platform/serviceAccountName: other/' "$tmp/release" |
      denied publish-platform --as="$publisher" create -f -
  else
    local field
    for field in serviceAccountName releaseName storageNamespace targetNamespace; do
      denied publish-platform patch helmrelease cert-manager --type=merge -p "{\"spec\":{\"$field\":\"other\"}}"
    done
    pub patch helmrelease cert-manager --dry-run=server --type=merge -p '{"spec":{"suspend":true}}'
  fi
  denied isolate-platform create -f - <<'YAML'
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
  pass "Publication and installer isolation"
}
retired() {
  local server=/var/lib/rancher/k3s/server file found
  for file in "$server"/manifests/{stepca-clusterissuer,cert-manager}.yaml "$server"/static/charts/cert-manager.tgz; do
    [[ ! -L $file && ! -e $file ]]
  done
  found=$(k -n kube-system get addon/stepca-clusterissuer addon/cert-manager helmcharts.helm.cattle.io/cert-manager \
    job/helm-install-cert-manager job/helm-delete-cert-manager sa/helm-cert-manager \
    clusterrolebinding/helm-kube-system-cert-manager --ignore-not-found -o name)
  test -z "$found"
  k get validatingadmissionpolicy/hold-cert-manager validatingadmissionpolicybinding/hold-cert-manager >/dev/null
  pass "Legacy writers absent and guard retained"
}
verify() {
  phase="verification"
  test /run/current-system -ef "$adopt"
  boot_default "$adopt"
  retired
  await_ready source_ready "$adopt_rev"
  await_ready root_ready nixos "$adopt_rev" 1
  await_ready chart_ready
  await_ready release_ready
  await_ready root_ready cert-manager "$adopt_rev" 2
  await_ready root_ready issuers "$adopt_rev" 1
  await_ready running_images
  pass "Git and both roots Ready at $adopt_rev with the pinned chart"
  admission adopt
  compare_history upgrade
  pass "Deployed upgrade in original Helm history"
  compare_identity
  compare_continuity
  echo "In-place checks passed. Verify guest access, scratch, issuance and renewal. Reboot verification pending."
}
rollout() {
  if [[ $mode != --check && ! -d $state/baseline ]]; then stop "No baseline. Run --check first"; fi
  if [[ $mode == --verify ]]; then
    verify; return
  fi

  test /run/current-system -ef "$profile"
  preview "$stage"
  preview "$adopt"
  if [[ $mode == --apply ]]; then
    test "$profile" -ef "$(<"$state/baseline/original")"
  fi
  local worker=(bash "$tmp/retire-cert-manager.sh")
  "${worker[@]}" --check "$tmp/guard" "$tmp/issuer" "$stage"
  if [[ $mode == --check ]]; then
    # Publish a complete baseline only after all checks pass.
    local next
    next=$(mktemp -d "$state/evidence.XXXXXXXX")
    readlink -e /run/current-system >"$next/original"
    continuity >"$next/continuity"
    identity >"$next/identity"
    history >"$next/revision"
    history_uid "$(<"$next/revision")" >"$next/history-uid"
    cmctl check api --wait=90s
    ln -sfnT "$next" "$state/baseline"
    pass "Baseline recorded. No activation or retirement performed"
    return
  fi
  [[ $mode == --apply ]] || stop "Unknown operation"
  compare_continuity
  compare_identity
  compare_history unchanged
  phase="arming staging"
  arm "$stage"
  phase="guarded retirement"
  "${worker[@]}" --apply "$tmp/guard" "$tmp/issuer"
  retired
  phase="activating staging"
  activate "$stage"
  retired
  await_ready source_ready "$stage_rev"
  await_ready root_ready nixos "$stage_rev" 1
  admission stage
  compare_identity
  compare_history unchanged
  retired
  compare_continuity
  phase="arming adoption"
  arm "$adopt"
  phase="activating adoption"
  activate "$adopt"
  verify
}

main() {
  mode=$1
  stage_rev=$2
  adopt_rev=9414ddc5f2d3e13134d4baa4457bfc9dfcd84b19
  mkdir -p "$state"
  test "$(stat -c %u:%a "$state")" = 0:700
  exec 8<"$state"
  flock -n 8 || stop "Another rollout is running"
  prepare
  stage=$(readlink -e "$state/stage")
  adopt=$(readlink -e "$state/adopt")
  rollout
}
main "$@"
