#!/usr/bin/env bash
# One drain, two independently resumable transfers. Keep ordinary builds
# paused externally, including the VM lane which never creates build pods.
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
dir=/var/lib/rancher/k3s/server/manifests
guard=docs/operations/retire-kyverno.yaml
hc=helmcharts.helm.cattle.io/kyverno
k() { k3s kubectl "$@"; }
ks() { k -n kube-system "$@"; }
flux() { k -n flux-system "$@"; }
stop() {
  echo "STOP  $*" >&2; exit 1
}
exec 9<"$dir"
flock -n 9 || stop "Another migration is running"

ready() {
  flux wait --for=create "kustomization/$1" --timeout=3m
  flux wait --for=condition=Ready "kustomization/$1" --timeout=11m
}
release() {
  rm -f "$dir/flux-$1-root.yaml.skip"
  ready "$1"
}
retire() {
  # A switch may already have removed the old link. Keep the children in
  # place, including every policy, namespace, service account and Secret.
  rm -f "$dir/$1.yaml"
  ks delete "addon/$1" --cascade=orphan --ignore-not-found --timeout=1m
}
history() {
  helm history kyverno -n kyverno -o json |
    jq -er '.[-1] | select(.chart=="kyverno-3.8.1" and .status=="deployed") | .revision'
}
retire_chart() {
  local chart result deadline
  chart=$(ks get "$hc" --ignore-not-found -o json)
  if [[ -n $chart ]]; then
    jq -e '.spec.targetNamespace=="kyverno" and
      .metadata.finalizers==["wrangler.cattle.io/on-helm-chart-remove"]' <<<"$chart" >/dev/null
    rm -f "$dir/kyverno.yaml"
    if ! jq -e '.metadata.annotations["helmcharts.helm.cattle.io/unmanaged"]=="true" and
      .spec.failurePolicy=="abort"' <<<"$chart" >/dev/null; then
      ks patch "$hc" --type=merge -p '{"metadata":{"annotations":{"helmcharts.helm.cattle.io/unmanaged":"true"}},"spec":{"failurePolicy":"abort"}}'
    fi
    k apply -f "$guard"
    k wait --for=jsonpath='{.status.observedGeneration}'=1 --timeout=60s \
      validatingadmissionpolicy/hold-kyverno validatingadmissionpolicy/drain-woodpecker
    # The completed installer still occupies its name. Probe the delete job
    # first so AlreadyExists cannot mask a guard that is still propagating.
    deadline=$((SECONDS + 60))
    while true; do
      result=$(ks create job helm-delete-kyverno --image=invalid --dry-run=server 2>&1) || true
      if grep -Fq 'kyverno migration guard' <<<"$result"; then break; fi
      ((SECONDS < deadline)) || stop "$result"
      sleep 1
    done
    ks get jobs,pods -o json | jq -e '
      all(.items[] | select(.metadata.name | test("^helm-(install|delete)-kyverno($|-)"));
        if .kind=="Job" then .status.succeeded==1 else .status.phase=="Succeeded" end)' >/dev/null ||
      stop "A Kyverno installer is still active"
    ks delete job/helm-install-kyverno --cascade=foreground --ignore-not-found --timeout=60s
    result=$(ks create job helm-install-kyverno --image=invalid --dry-run=server 2>&1) && stop "Kyverno guard did not deny installation"
    grep -Fq 'kyverno migration guard' <<<"$result" || stop "$result"
    ks delete "$hc" --wait=false
    # Remove only this HelmChart's uninstall hook, under the job guard.
    ks patch "$hc" --type=json -p "$(jq -c '[
      {op:"test",path:"/metadata/uid",value:.metadata.uid},
      {op:"test",path:"/metadata/annotations/helmcharts.helm.cattle.io~1unmanaged",value:"true"},
      {op:"test",path:"/metadata/finalizers",value:.metadata.finalizers},
      {op:"remove",path:"/metadata/finalizers/0"}]' <<<"$chart")"
    ks wait --for=delete "$hc" --timeout=60s
  fi
  retire kyverno
  k delete clusterrolebinding/helm-kube-system-kyverno --ignore-not-found
  rm -f "$dir/../static/charts/kyverno.tgz"
}
admission() {
  k -n kyverno rollout status deploy/kyverno-admission-controller --timeout=3m
  bash scripts/check-woodpecker-admission.sh
}

adopt_worker() {
  ready kubevirt
  retire woodpecker-ci-worker-vm
  release woodpecker-worker
  local worker=woodpecker-ci-worker
  k -n woodpecker-ci-workers wait --for=condition=Ready "vmi/$worker" --timeout=5m
  k -n woodpecker-ci-workers get "vmi/$worker" -o json |
    jq -e --arg image "$1" '
      any(.spec.volumes[]; .containerDisk.image==$image and .containerDisk.imagePullPolicy=="Never")' ||
    stop "Check the running disk. Restart the drained worker if its desired image changed."
}

# Exercise the worker transfer independently in the KubeVirt VM fixture.
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then return; fi

if [[ $1 == --prepare ]]; then
  ks get "$hc" addon/kyverno-builds-policies addon/woodpecker-ci addon/woodpecker-ci-worker-vm
  k -n woodpecker-builds get pods,pvc
  for root in kyverno build-policies woodpecker-agent woodpecker-worker; do
    touch "$dir/flux-$root-root.yaml.skip"
  done
  echo "CI roots held. Deploy normally, then run --agent."
  exit
fi

# New Git and image references must be available together before any handoff.
commit=$(flux get gitrepository/nixos -o jsonpath='{.spec.ref.commit}')
[[ $commit =~ ^[0-9a-f]{40}$ ]] || stop "Missing pinned Flux source"
flux wait --for=condition=Ready "gitrepository/ci-$commit" --timeout=3m
inputs=$(flux get "configmap/ci-$commit" -o json | jq -ec '.data | select(.agent and .ciWorker)')
for image in $(jq -r '.[]' <<<"$inputs"); do k3s crictl inspecti "$image" >/dev/null; done

case $1 in
--agent)
  ready kyverno-chart
  flux get helmcharts.source.toolkit.fluxcd.io/kyverno-3-8-1 -o json |
    jq -e '.status.artifact.digest=="sha256:a33f35b83b6991daf6a1b1cf995becbe369747fcd84411d5089d55a40ee4ae0d"' >/dev/null ||
    stop "Unexpected Kyverno chart"
  admission
  previous=$(history)
  retire_chart
  release kyverno
  k -n flux-platform wait --for=condition=Ready helmrelease/kyverno --timeout=3m
  current=$(history)
  [[ $current -ge $previous ]] || stop "Kyverno release history changed"
  admission
  retire kyverno-builds-policies
  release build-policies
  admission
  retire woodpecker-ci
  release woodpecker-agent
  admission
  k delete -f "$guard" --ignore-not-found
  echo "Run a controlled Kubernetes checkout and workspace job. After cleanup run --worker."
  ;;
--worker)
  [[ ! -e $dir/flux-woodpecker-agent-root.yaml.skip ]] || stop "Run --agent first"
  ready woodpecker-agent
  admission
  adopt_worker "$(jq -er .ciWorker <<<"$inputs")"
  echo "Run a controlled job on each backend and verify cleanup before reopening CI."
  ;;
*) exit 2 ;;
esac
