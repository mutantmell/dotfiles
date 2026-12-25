# Replace Erebonia’s unused Flux installation

[Live inventory for #205](https://forgejo.internal/mutantmell-net/dotfiles/issues/205#issuecomment-2160) found five running controllers and **zero objects across all 13 Flux CRDs**. The community chart and the Operator bootstrap both use Flux 2.8.8. If the inventory is still empty, let Helm remove the unused definitions and install the Operator on the next boot. **If any objects exist, stop.** Removing their CRDs could delete them. Plan a retention handoff using the [VM rehearsal](design/cluster-ownership.md#rehearsing-adoption-from-the-community-chart). That test preserves objects and stages files directly. It did not exercise this uninstall and host reboot.

## Prepare without activating

Plan a normal host outage with independent console access. CI jobs can be interrupted and retried. Pause automatic host updates and prevent new Flux objects through the handoff. Use root Bash with jq and Helm in the clean downstream flake directory. If needed, enter `nix shell nixpkgs#kubernetes-helm` first. Stop on errors or unexpected results.

```bash
set -eo pipefail
umask 077
save=/persist/flux-handoff
server=/persist/k3s/server
legacy=$server/manifests/flux2.yaml
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
status=$(git status --porcelain)
test -z "$status"
mkdir -m700 "$save"
git rev-parse HEAD > "$save/revision"
readlink -f /run/current-system > "$save/system"
test "$(readlink -f /nix/var/nix/profiles/system)" = "$(cat "$save/system")"
cat "$save/system"
bootctl list
```

Confirm the saved system matches the community boot entry’s `init=` path. Git already tracks the lockfile. Update the downstream pin to the reviewed Operator revision.

Erebonia runs weekly `nix-collect-garbage -d`, which can delete the fallback generation. The timer can catch up at boot. In the downstream Erebonia module temporarily set `nix.gc.automatic = lib.mkForce false;` (include `lib` in the module arguments). Commit this override with the pin update so one Git revert restores both. Avoid manual generation pruning through fallback. **Build only** and keep the reviewed inputs fixed through reboot.

```bash
gc=$(nix eval --json .#nixosConfigurations.erebonia.config.nix.gc.automatic)
test "$gc" = false
nixos-rebuild build --flake .#erebonia
readlink -f ./result > "$save/candidate"
nix store diff-closures /run/current-system ./result
nix eval --json .#nixosConfigurations.erebonia.pkgs.mmell.lib.data.cluster --apply '
  c: builtins.mapAttrs (_: i: i.registry + "/" + i.repository + "@" + i.digest)
    (c.flux.controllers // {flux-operator = c.operator.image;})' |
  jq -er '.[]' | sort > "$save/images"
test "$(wc -l < "$save/images")" -eq 5
while read -r ref; do k3s crictl pull "$ref"; done < "$save/images"
```

Verify registry access separately if cached. Check disk space and keep the local checkpoint private. [SQLite restore](https://docs.k3s.io/datastore/backup-restore#backup-and-restore-with-sqlite) rewinds **all cluster writes** after the checkpoint. Pause any work whose loss would be unacceptable.

```bash
test -L "$legacy"
test -s "$legacy"
readlink "$legacy" > "$save/legacy-target"
systemctl stop k3s
test -s "$server/db/state.db"
cp -a "$server/db" "$save/db"
cp -L "$server/token" "$save/token"
test -s "$save/token"
touch "$save/complete"
systemctl start k3s
```

## Uninstall only if empty

After k3s is healthy, confirm only the expected community release is managing Flux. Check again across **all namespaces** immediately before uninstall. A failed query, changed baseline or nonempty result blocks this procedure.

```bash
k3s kubectl -n kube-system get helmcharts.helm.cattle.io
helm list -n flux-system -o json | jq -e '
  length == 1 and (.[0] | .name == "flux2" and .status == "deployed" and
    (.revision | tostring) == "5" and .chart == "flux2-2.18.4" and .app_version == "2.8.8")'
helm get manifest flux2 -n flux-system > "$save/manifest.yaml"
test -s "$save/manifest.yaml"
k3s kubectl get crds -o json | jq -er '
  [.items[].metadata.name | select(endswith(".toolkit.fluxcd.io"))]
  | select(length == 13) | .[]' > "$save/types"
while read -r resource; do
  echo "$resource"
  k3s kubectl get "$resource" -A -o json | jq -e '.items == []'
done < "$save/types"
```

Require 13 successful checks. Both the manifest directory and the cluster database survive reboot. [Removing a manifest alone](https://docs.k3s.io/installation/packaged-components#auto-deploying-manifests-addons) leaves the HelmChart deployed. Unlink only the old manifest, then let k3s uninstall the release. Leave the chart archive alone. Avoid running tmpfiles or reactivating the old generation, which can recreate the link.

```bash
test -f "$save/complete"
test -L "$legacy"
test "$(readlink "$legacy")" = "$(cat "$save/legacy-target")"
unlink "$legacy"
k3s kubectl -n kube-system delete helmchart.helm.cattle.io/flux2 --timeout=180s
k3s kubectl -n kube-system get helmchart.helm.cattle.io/flux2 --ignore-not-found -o name
k3s kubectl -n flux-system get secrets -l owner=helm,name=flux2 -o name
k3s kubectl -n flux-system get -f "$save/manifest.yaml" --ignore-not-found -o name
k3s kubectl -n flux-system get pods -o name
```

**Stop before boot if any of the four queries return resources or errors.** Wait for terminating pods and repeat the queries. Inspect any leftovers, including CRDs and cluster RBAC. Never force finalizers or manually delete CRDs.

## Boot and verify

```bash
[[ ! -L "$legacy" && ! -e "$legacy" ]]
# Stop the running generation’s timer before changing the system profile.
systemctl stop nix-gc.timer
test "$(systemctl show nix-gc.service -p ActiveState --value)" = inactive
nixos-rebuild boot --flake .#erebonia
test "$(readlink -f /nix/var/nix/profiles/system)" = "$(cat "$save/candidate")"
cat "$save/system"
bootctl list
```

Confirm the candidate is the default and the saved generation is still selectable. Then run `reboot`.

After reboot, confirm the weekly GC timer is absent with `systemctl list-timers --all nix-gc.timer`. Wait for k3s and the Operator Helm job and FluxInstance to appear. From a new root Bash session:

```bash
set -eo pipefail
save=/persist/flux-handoff
test "$(readlink -f /run/current-system)" = "$(cat "$save/candidate")"
k3s kubectl -n kube-system get helmcharts.helm.cattle.io
k3s kubectl -n kube-system wait --for=condition=Complete job/helm-install-flux-operator --timeout=5m
k3s kubectl -n flux-system wait --for=condition=Ready fluxinstance/flux --timeout=5m
k3s kubectl -n flux-system rollout status deployment --timeout=5m
k3s kubectl -n flux-system get pods -o json |
  jq -r '.items[].status.containerStatuses[]? | select(.name=="manager" and .ready) | .imageID' |
  sort | diff "$save/images" -
k3s kubectl get clusterrolebinding crd-controller-flux-system -o yaml
```

Verify the Operator is the sole Flux owner, with no flux2 or reflector. The binding must reference the matching ClusterRole and only the source, kustomize, helm and notification controller service accounts in flux-system. Check persisted policies, Saint-Arkh and CI before resuming automation. Record results on #205. Git sync follows separately in #206.

Keep the saved generation and checkpoint until the operator ends fallback under #354. Then remove only the temporary GC override, deploy normally and confirm `systemctl is-active nix-gc.timer`. Retire the private checkpoint directory, including the token and any failed database copy, when recovery is no longer needed.

## Recover if adoption fails

For later Operator upgrades see [Helm recovery](design/cluster-ownership.md#recovering-a-failed-operator-chart-upgrade). For adoption rollback, agree to the cluster-wide rewind first. Confirm the saved generation is selectable by its `init=` path in `bootctl list`. Keep k3s stopped on unexpected files or a token mismatch.

```bash
set -eo pipefail
save=/persist/flux-handoff
server=/persist/k3s/server
cat "$save/system"
bootctl list
```

From the independent console, remove stale Operator links and restore the checkpoint. The community generation recreates its own manifest and chart links via tmpfiles at boot.

```bash
test -f "$save/complete"
systemctl stop k3s
cmp "$server/token" "$save/token"
test -s "$save/db/state.db"
test ! -e "$save/failed-db"
for path in "$server/manifests/flux-operator.yaml" "$server/static/charts/flux-operator.tgz"; do
  if test -L "$path"; then unlink "$path"; fi
  test ! -e "$path"
done
mv "$server/db" "$save/failed-db"
cp -a "$save/db" "$server/db"
```

Reboot directly into the saved community generation. **Select it manually** and prevent unattended reboots until the default is restored. Verify `/run/current-system` against the saved system. Use `git revert` on the downstream pin and GC change. Check against the original revision in `/persist/flux-handoff/revision`. Run `nixos-rebuild switch --flake .#erebonia` from that checkout and verify the default and next boot with `bootctl status`. Check the original release, all five controllers, absence of the Operator and health of other host services before resuming automation.
