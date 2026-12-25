# Erebonia Flux Operator handoff

Use a host console independent of k3s and the dev-machine. Schedule a reconciliation outage, pause automated host changes, coordinate Saint-Arkh, drain CI and freeze unrelated cluster writes. The [VM rehearsal](design/cluster-ownership.md#rehearsing-adoption-from-the-community-chart) stages files directly. It does not exercise host generation switches.

In the downstream /etc/nixos flake pin dotfiles to the reviewed revision and set `erebonia.fluxStage = "community";` in Erebonia's host module (the default). Keep this revision and all other inputs fixed. For each **activate** instruction below change only this value, inspect the built system diff and switch using the normal host deployment, for example from /etc/nixos:

```bash
nixos-rebuild build --flake .#erebonia
nix store diff-closures /run/current-system ./result
# Review before proceeding
nixos-rebuild switch --flake .#erebonia
```

Do not skip stages. Stop on any error or unexpected result. Use Bash with pipefail, jq, Helm and Go yq v4. Keep a root-only record of outputs, no tokens or database contents in issues.

## Preflight and checkpoint

Activate **community**. Verify the existing deployed flux2 2.18.4 release, five healthy controllers including the reflector, and no Operator or other owners. Resolve any image automation, image policy or repository consumers before dropping the reflector. Review all other objects for downtime impact. The inventory below captures all toolkit CRDs and object identities and specs.

```bash
set -eo pipefail
umask 077
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
server=/persist/k3s/server
save=/persist/flux-handoff
mkdir -m700 "$save"
k3s kubectl -n kube-system get helmcharts.helm.cattle.io
helm list -n flux-system
k3s kubectl -n flux-system get deploy,pods
k3s kubectl get imagerepositories.image.toolkit.fluxcd.io,imagepolicies.image.toolkit.fluxcd.io,imageupdateautomations.image.toolkit.fluxcd.io -A
inventory() {
  local resource
  k3s kubectl get crds -o json | jq -r '
    .items[].metadata | select(.name|endswith(".toolkit.fluxcd.io")) | [.name,.uid] | @tsv' | sort > "$save/crds"
  test "$(wc -l < "$save/crds")" -eq 13
  cat "$save/crds"
  for resource in $(cut -f1 "$save/crds"); do
    k3s kubectl get "$resource" -A -o json | jq -cS '.items[] | [.metadata.uid,.metadata.namespace,.metadata.name,.spec]' | sort
  done
}
inventory > "$save/before"
nix eval --json .#nixosConfigurations.erebonia.pkgs.mmell.lib.data.cluster --apply '
  c: builtins.mapAttrs (_: i: i.registry + "/" + i.repository + "@" + i.digest)
    (c.flux.controllers // {flux-operator = c.operator.image;})' |
  jq -er '.[]' | sort > "$save/images"
test "$(wc -l < "$save/images")" -eq 5
while read -r ref; do k3s crictl pull "$ref"; done < "$save/images"
```

Confirm registry access separately if cached. Agree on a mirror or preload plan first if disconnected recovery is required. Preserve the community generation and downstream inputs, disable GC through fallback, and ensure space for a stopped database copy. Keep the checkpoint confidential. This is local recovery only.

```bash
readlink -f /run/current-system > "$save/system"
cp -a "$server/manifests/flux2.yaml" "$server/static/charts/flux2.tgz" "$save/"
systemctl stop k3s
test -s "$server/db/state.db"
cp -a "$server/db" "$save/db"
cp -L "$server/token" "$save/token"
systemctl start k3s
```

## Retain and withdraw

Activate **retain**. Wait for a new successful Helm revision, check release history and verify all 13 toolkit CRDs carry keep in that deployed manifest. Confirm the live annotations too. If the revision fails, stop and recover.

```bash
helm history flux2 -n flux-system
helm get manifest flux2 -n flux-system |
  yq ea -N 'select(.kind == "CustomResourceDefinition" and .metadata.annotations."helm.sh/resource-policy" == "keep") | .metadata.name' - |
  sort > "$save/kept"
inventory > "$save/current"
diff "$save/before" "$save/current"
cut -f1 "$save/crds" | diff - "$save/kept"
cut -f1 "$save/crds" | xargs k3s kubectl get crd -o json |
  jq -e 'all(.items[]; .metadata.annotations["helm.sh/resource-policy"] == "keep")'
```

Activate **withdraw**. NixOS tmpfiles rules can leave old links on persistent storage. Confirm the old rule is gone and remove only its symlink. [Removing the manifest alone leaves resources deployed](https://docs.k3s.io/installation/packaged-components#auto-deploying-manifests-addons). Explicitly delete the HelmChart once the release passes the checks above.

```bash
systemd-tmpfiles --cat-config | awk '/flux2|flux-operator/'
legacy=$server/manifests/flux2.yaml
if test -L "$legacy"; then unlink "$legacy"; fi
test ! -e "$legacy"
k3s kubectl -n kube-system delete helmchart.helm.cattle.io/flux2 --timeout=180s
k3s kubectl -n flux-system get deployments,pods
k3s kubectl -n flux-system get secrets -l owner=helm,name=flux2
k3s kubectl get clusterrole,clusterrolebinding -l app.kubernetes.io/part-of=flux
k3s kubectl get clusterrolebinding cluster-reconciler crd-controller --ignore-not-found
inventory > "$save/current"
diff "$save/before" "$save/current"
```

Require empty results from all four get commands and identical inventory. Stop if any old owner remains. Never delete CRDs or force finalizers.

## Install and verify

Activate **operator**. Keep this setting in the downstream configuration. Wait for the Helm job and FluxInstance to appear before checking readiness.

```bash
k3s kubectl -n kube-system wait --for=condition=Complete job/helm-install-flux-operator --timeout=5m
k3s kubectl -n flux-system wait --for=condition=Ready fluxinstance/flux --timeout=5m
k3s kubectl -n flux-system rollout status deployment --timeout=5m
k3s kubectl -n flux-system get pods -o json |
  jq -r '.items[].status.containerStatuses[]? | select(.name=="manager" and .ready) | .imageID' |
  sort | diff "$save/images" -
k3s kubectl get clusterrolebinding crd-controller-flux-system -o yaml
k3s kubectl -n kube-system get helmcharts.helm.cattle.io
inventory > "$save/current"
diff "$save/before" "$save/current"
```

Require only the four controller service accounts in flux-system (source, kustomize, helm, notification) bound to the matching CRD controller role. Verify the community release and reflector are absent. Record evidence on #205. Keep fallback inputs until the operator ends the window under #354. Git synchronization is separate (#206).

## Recovery during the freeze

A NixOS rollback alone leaves Kubernetes state changed. [SQLite recovery](https://docs.k3s.io/datastore/backup-restore#backup-and-restore-with-sqlite) rewinds **all** cluster writes since the checkpoint. Get explicit agreement to that data loss. Once writes resume, reassess recovery before restoring. For a failed install, Helm abort requires manual intervention. Do not install flux2 over the Operator.

Restore downstream community configuration and original lock without switching. Confirm the saved community generation matches the boot entry you will use. From host console with k3s stopped, restore the manifest links before booting that generation. If the token differs or any file is unexpected, stop for manual recovery with the matching saved token.

```bash
set -eo pipefail
server=/persist/k3s/server
save=/persist/flux-handoff
cat "$save/system"
systemctl stop k3s
cmp "$server/token" "$save/token"
test -s "$save/db/state.db"
test ! -e "$save/failed-db"
for path in "$server/manifests/flux-operator.yaml" "$server/static/charts/flux-operator.tgz"; do
  if test -L "$path"; then unlink "$path"; fi
  test ! -e "$path"
done
cp -aT "$save/flux2.yaml" "$server/manifests/flux2.yaml"
cp -aT "$save/flux2.tgz" "$server/static/charts/flux2.tgz"
mv "$server/db" "$save/failed-db"
cp -a "$save/db" "$server/db"
```

Reboot into the saved community generation. Verify the original release, all five controller rollouts (restart the reflector if required), matching inventory, absence of Operator release, persisted policies, Saint-Arkh and CI health before resuming writes.
