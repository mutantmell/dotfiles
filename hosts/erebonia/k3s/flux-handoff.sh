# shellcheck shell=bash
# Embedded in NixOS pre-switch-checks. Run before updating the boot loader.
target=$1
action=$2
phase=$(<"$target/etc/flux-handoff")
current=legacy
if [[ -f /run/current-system/etc/flux-handoff ]]; then
  current=$(</run/current-system/etc/flux-handoff)
fi
stop_handoff() {
  echo "Flux handoff: $1. See docs/cert-manager-handoff.md." >&2
  exit 1
}
# An installer creating a blank image has no running system to migrate.
# Only staging may be installed there. The roots still require a second
# generation and admission checks against the bootstrapped API.
if [[ $phase == stage && $action == boot && ! -e /run/current-system && ! -e /var/lib/rancher/k3s && ! -e /persist/k3s ]]; then
  exit 0
fi
# An outstanding approval or menu confirmation belongs to one closure.
# In particular, do not switch back to staging while adoption is armed.
for link in /run/flux-handoff-{approved,armed}; do
  if [[ -L $link || -e $link ]]; then
    [[ -L $link && $link -ef "$target" ]] || stop_handoff "conflicting handoff link $link"
  fi
done
case "$current:$phase" in
legacy:stage | stage:adopt)
  [[ /run/flux-handoff-approved -ef "$target" ]] ||
    stop_handoff "missing operator approval for $target"
  case "$action" in
  boot | check) ;;
  dry-activate | test)
    # A failed boot update can still advance the system profile. Require
    # separate operator confirmation after inspecting the boot menu.
    [[ /nix/var/nix/profiles/system -ef "$target" && /run/flux-handoff-armed -ef "$target" ]] ||
      stop_handoff "verify the armed boot target before activation"
    ;;
  *) stop_handoff "use boot before in-place activation" ;;
  esac
  ;;
stage:stage | adopt:adopt) ;;
*) stop_handoff "refusing transition from $current to $phase" ;;
esac

# Only arm staging before retirement. Even a broken link can become active
# again when an old closure is restored.
if [[ $phase == adopt || $action != boot && $action != check ]]; then
  server=/var/lib/rancher/k3s/server
  [[ -d $server/manifests ]] || stop_handoff "k3s state unavailable"
  for path in "$server"/manifests/{stepca-clusterissuer,cert-manager}.yaml "$server"/static/charts/cert-manager.tgz; do
    [[ ! -L $path && ! -e $path ]] || stop_handoff "legacy input still present at $path"
  done
fi
