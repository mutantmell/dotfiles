# Erebonia Flux Operator handoff

**Stop before switching an existing Erebonia.** The new host configuration always installs Flux Operator. Complete preflight, retention and withdrawal before the first switch in [Install and verify](#install-and-verify). A fresh empty cluster needs no handoff. The [VM rehearsal](design/cluster-ownership.md#rehearsing-adoption-from-the-community-chart) stages files directly and does not exercise live generation switches.

Use an independent host console. Coordinate Saint-Arkh, drain CI, freeze unrelated cluster writes and schedule a Flux outage. Pause automated host deployments **before** updating the downstream pin. Keep them paused through acceptance. The old generation can recreate the community manifest. Do not reboot, run tmpfiles creation or reactivate the old configuration during the transfer. If interrupted, inspect both the files and the live owners before proceeding.

Preserve the working boot generation and disable garbage collection through fallback. From the downstream flake directory record the clean, committed community revision and lock before changing the pin. Stop on any error or unexpected result. Use a root Bash session with jq, Helm and Go yq v4. Keep all outputs private.

```bash
set -eo pipefail
umask 077
save=/persist/flux-handoff
mkdir -m700 "$save"
status=$(git status --porcelain)
test -z "$status"
git rev-parse HEAD > "$save/revision"
cp flake.lock "$save/"
readlink -f /run/current-system > "$save/system"
nixos-rebuild build --flake .#erebonia
test "$(readlink -f ./result)" = "$(cat "$save/system")"
```

Stop if the tree is dirty or the saved inputs do not reproduce the running system. Pin the reviewed candidate in the downstream flake, **build only**, inspect the diff and keep inputs unchanged.

```bash
nixos-rebuild build --flake .#erebonia
candidate=$(readlink -f ./result)
nix store diff-closures /run/current-system "$candidate"
```

## Preflight and checkpoint

On the running generation verify the existing deployed flux2 2.18.4 release, five healthy controllers including the reflector, and no Operator or other owners. Resolve any image automation, image policy or repository consumers before dropping the reflector. Review all other objects for downtime impact. The inventory below captures all toolkit CRDs and object identities and specs.

```bash
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
server=/persist/k3s/server
k3s kubectl -n kube-system get helmcharts.helm.cattle.io
helm list -n flux-system
community_revision() {
  helm history flux2 -n flux-system -o json |
    jq -er '.[-1] | select(.status == "deployed" and .chart == "flux2-2.18.4") | .revision | tonumber'
}
before_revision=$(community_revision)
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

Confirm registry access separately if cached. Agree on a mirror or preload plan first if disconnected recovery is required. Ensure space for a stopped database copy. Keep the checkpoint confidential. This is local recovery only.

```bash
test "$(readlink -f /run/current-system)" = "$(cat "$save/system")"
legacy=$server/manifests/flux2.yaml
archive=$server/static/charts/flux2.tgz
test -L "$legacy"
test -L "$archive"
test -s "$legacy"
test -s "$archive"
cp -a "$legacy" "$archive" "$save/"
systemctl stop k3s
test -s "$server/db/state.db"
cp -a "$server/db" "$save/db"
cp -L "$server/token" "$save/token"
systemctl start k3s
```

## Retain and withdraw

After k3s is healthy and the inventory matches, stage a one-time copy of the existing HelmChart with retention enabled. This preserves the chart archive and all other values. Review the diff before replacing the symlink atomically. Never write through the original link into the Nix store.

```bash
inventory > "$save/current"
diff "$save/before" "$save/current"
yq -o=json '.' "$legacy" | jq -e '
  select(.kind == "List" and (.items | length) == 1)
  | select(.items[0] | .kind == "HelmChart" and .metadata.name == "flux2" and .metadata.namespace == "kube-system")
  | .items[0].spec.valuesContent |= (fromjson | .crds.annotations["helm.sh/resource-policy"] = "keep" | tojson)
' > "$save/keep.yaml"
yq -o=json '.' "$legacy" | jq -S '.items[0].spec.valuesContent | fromjson' > "$save/old-values"
jq -S '.items[0].spec.valuesContent | fromjson' "$save/keep.yaml" > "$save/new-values"
diff -u "$save/old-values" "$save/new-values" || test "$?" -eq 1
helm history flux2 -n flux-system
```

Only the keep annotation should be added. Stage the link outside the watched directory on the same filesystem.

```bash
test "$(readlink "$legacy")" = "$(readlink "$save/flux2.yaml")"
ln -s "$save/keep.yaml" "$server/flux2-retain"
mv -Tf "$server/flux2-retain" "$legacy"
```

Wait for a new successful Helm revision, check release history and verify all 13 toolkit CRDs carry keep in that deployed manifest. Confirm the live annotations too. If the revision fails, stop and recover.

```bash
helm history flux2 -n flux-system
kept_revision=$(community_revision)
test "$kept_revision" -gt "$before_revision"
helm get manifest flux2 -n flux-system --revision "$kept_revision" |
  yq ea -N 'select(.kind == "CustomResourceDefinition" and .metadata.annotations."helm.sh/resource-policy" == "keep") | .metadata.name' - |
  sort > "$save/kept"
inventory > "$save/current"
diff "$save/before" "$save/current"
cut -f1 "$save/crds" | diff - "$save/kept"
cut -f1 "$save/crds" | xargs k3s kubectl get crd -o json |
  jq -e 'all(.items[]; .metadata.annotations["helm.sh/resource-policy"] == "keep")'
```

Only after the release and live checks pass, remove the temporary symlink. The old generation still has a tmpfiles rule until the switch. Keep the deployment freeze in effect and stop if the link returns. [Removing the manifest alone leaves resources deployed](https://docs.k3s.io/installation/packaged-components#auto-deploying-manifests-addons). Explicitly delete the HelmChart once the release passes the checks above.

```bash
current_revision=$(community_revision)
test "$current_revision" = "$kept_revision"
test "$(readlink "$legacy")" = "$save/keep.yaml"
unlink "$legacy"
[[ ! -L "$legacy" && ! -e "$legacy" ]]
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

Confirm the old manifest and HelmChart are still absent. Activate the reviewed system using the normal deployment mechanism. Check that the new tmpfiles rules no longer publish flux2.

```bash
[[ ! -L "$legacy" && ! -e "$legacy" ]]
old_chart=$(k3s kubectl -n kube-system get helmchart.helm.cattle.io/flux2 --ignore-not-found -o name)
test -z "$old_chart"
nixos-rebuild switch --flake .#erebonia
test "$(readlink -f /run/current-system)" = "$candidate"
systemd-tmpfiles --cat-config | awk '/flux2|flux-operator/'
[[ ! -L "$legacy" && ! -e "$legacy" ]]
```

Wait for the Helm job and FluxInstance to appear before checking readiness.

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

Require only the four controller service accounts in flux-system (source, kustomize, helm, notification) bound to the matching CRD controller role. Verify the community release and reflector are absent. Check persisted policies, Saint-Arkh and CI health before resuming writes. Record evidence on #205. Keep fallback inputs until the operator ends the window under #354. Git synchronization is separate (#206).

## Recovery during the freeze

A NixOS rollback alone leaves Kubernetes state changed. [SQLite recovery](https://docs.k3s.io/datastore/backup-restore#backup-and-restore-with-sqlite) rewinds **all** cluster writes since the checkpoint. Get explicit agreement to that data loss. Once writes resume, reassess recovery before restoring. For a failed install, Helm abort requires manual intervention. Do not install flux2 over the Operator.

For a subsequent Operator upgrade, use [Helm recovery](design/cluster-ownership.md#recovering-a-failed-operator-chart-upgrade) first. For adoption rollback use the independent console. Identify the saved community generation in the boot menu by its `init=` path. **The default can still be the Operator generation.** Prevent unattended reboots until you have restored the default. If the token differs or a file is unexpected, keep k3s stopped and investigate with the matching saved token.

```bash
set -eo pipefail
save=/persist/flux-handoff
server=/persist/k3s/server
cat "$save/system"
bootctl list
```

Once you can select the community generation, stop k3s and restore the links and checkpoint.

```bash
systemctl stop k3s
cmp "$server/token" "$save/token"
test -s "$save/db/state.db"
test ! -e "$save/failed-db"
for path in "$server/manifests/flux-operator.yaml" "$server/static/charts/flux-operator.tgz"; do
  if test -L "$path"; then unlink "$path"; fi
  test ! -e "$path"
done
for path in "$server/manifests/flux2.yaml" "$server/static/charts/flux2.tgz"; do
  original=$save/${path##*/}
  test -s "$original"
  if test -L "$path"; then
    if test "$(readlink "$path")" != "$(readlink "$original")"; then
      test "$path" = "$server/manifests/flux2.yaml"
      test "$(readlink "$path")" = "$save/keep.yaml"
    fi
  else
    test ! -e "$path"
  fi
done
cp -aT "$save/flux2.yaml" "$server/manifests/flux2.yaml"
cp -aT "$save/flux2.tgz" "$server/static/charts/flux2.tgz"
mv "$server/db" "$save/failed-db"
cp -a "$save/db" "$server/db"
```

Reboot without restarting k3s under the candidate. **Manually select the saved community generation** and verify it is running. Keep automated deployments paused.

```bash
set -eo pipefail
save=/persist/flux-handoff
saved_system=$(cat "$save/system")
test "$(readlink -f /run/current-system)" = "$saved_system"
cat "$save/revision"
```

Restore the original downstream Git inputs and lock, using `git revert` on the pin change where appropriate. In that checkout verify the rebuilt system matches the saved closure, then switch normally to make recovery persistent.

```bash
cmp flake.lock "$save/flake.lock"
nixos-rebuild build --flake .#erebonia
test "$(readlink -f ./result)" = "$saved_system"
nixos-rebuild switch --flake .#erebonia
test "$(readlink -f /run/current-system)" = "$saved_system"
test "$(readlink -f /nix/var/nix/profiles/system)" = "$saved_system"
bootctl list
bootctl status
```

Confirm the default and next boot both select the community generation before lifting the freeze. Recreate the shell variables and inventory function above without repeating the checkpoint. Verify the original release, all five controller rollouts (restart the reflector if required), matching inventory, absence of Operator release, persisted policies, Saint-Arkh and CI health before resuming writes.
