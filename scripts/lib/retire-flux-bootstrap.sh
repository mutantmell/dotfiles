#!/usr/bin/env bash
set -euo pipefail
k() { k3s kubectl "$@"; }
flux() { k -n flux-system "$@"; }
pilot() { k -n flux-pilot "$@"; }
cd /var/lib/rancher/k3s/server/manifests

# Only the disposable pilot may be pruned. Check its live inventory while
# the publisher and its delete grant still exist.
inventory=$(flux get kustomization/nixos --ignore-not-found \
  -o jsonpath='{.spec.targetNamespace}:{.spec.serviceAccountName}:{.spec.prune}:{.status.inventory.entries[*].id}')
if [[ -n $inventory && $inventory != flux-pilot:nixos:true:flux-pilot_git-pilot_apps_Deployment ]]; then
  echo "Unexpected pilot inventory: $inventory" >&2
  exit 1
fi
if [[ -e flux-infrastructure.yaml ]]; then
  echo "Already switched. Check the live infrastructure inventory." >&2
  exit 1
fi
# Leave the shared source and CA live. The next generation republishes
# flux-root with just those two objects.
rm -f flux-root.yaml
if [[ -n $inventory ]]; then
  flux delete kustomization/nixos --timeout=2m
  pilot wait --for=delete deployment/git-pilot --timeout=2m
  pilot wait --for=delete pods -l app=git-pilot --timeout=2m
fi
pilot delete rolebinding/flux-nixos role/flux-nixos --ignore-not-found
flux delete serviceaccount/nixos --ignore-not-found

# Retire the old writers without cascading to live infrastructure.
for name in flux-{pilot,platform,platform-roots,virtualization,network-roots,compute-roots,ci,kyverno-root,build-policies-root,woodpecker-agent-root,woodpecker-worker-root}; do
  rm -f "$name.yaml" "$name.yaml.skip"
  k -n kube-system delete "addon/$name" --ignore-not-found --cascade=orphan
done

# Keep default-deny in force until the dedicated namespace is empty.
if [[ -n $(k get namespace/flux-pilot --ignore-not-found -o name) ]]; then
  types=$(k api-resources --namespaced --verbs=list -o name | paste -sd,)
  remaining=$(pilot get "$types" --ignore-not-found -o name |
    sed -E '/^(event(\.events\.k8s\.io)?\/|configmap\/kube-root-ca\.crt$|serviceaccount\/default$|networkpolicy\.networking\.k8s\.io\/default-deny$)/d')
  if [[ -z $remaining ]]; then
    k delete namespace/flux-pilot --timeout=2m
  else
    echo "Kept flux-pilot isolated for inspection: $remaining"
  fi
fi
echo "Legacy writers retired. Switch to the reviewed generation now."
