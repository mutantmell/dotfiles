#!/usr/bin/env bash
# Run the production pre-switch fragment against a private filesystem tree.
set -euo pipefail
root=$(mktemp -d)
cd "$root"
sed -E 's@/(run/|nix/var/|var/lib/|persist/)@./\1@g' "$1" >check.sh
mkdir -p run nix/var/nix/profiles stage/etc adopt/etc
echo stage >stage/etc/flux-handoff
echo adopt >adopt/etc/flux-handoff

allow() { bash -eu check.sh "$@"; }
deny() {
  local reason=$1
  shift
  if allow "$@" 2>error; then
    echo "unexpectedly allowed $*" >&2
    exit 1
  fi
  grep -Fq "$reason" error
}

allow stage boot
deny 'refusing transition' adopt boot
server=var/lib/rancher/k3s/server
mkdir -p "$server"/{manifests,static/charts}
deny 'missing operator approval' stage boot
for phase in stage adopt; do
  ln -s "$root/$phase" run/flux-handoff-approved
  allow "$phase" boot
  deny 'verify the armed' "$phase" test
  ln -sfnT "$root/$phase" nix/var/nix/profiles/system
  deny 'verify the armed' "$phase" test
  deny 'use boot' "$phase" switch
  ln -s "$root/$phase" run/flux-handoff-armed
  if [[ $phase == adopt ]]; then
    deny 'conflicting handoff link' stage boot
  fi
  for path in "$server"/manifests/{cert-manager,stepca-clusterissuer}.yaml "$server/static/charts/cert-manager.tgz"; do
    ln -s missing "$path"
    deny 'legacy input' "$phase" test
    if [[ $phase == adopt ]]; then deny 'legacy input' adopt boot; fi
    unlink "$path"
  done
  allow "$phase" dry-activate
  allow "$phase" test
  ln -sfnT "$root/$phase" run/current-system
  unlink run/flux-handoff-armed
  unlink run/flux-handoff-approved
  allow "$phase" boot
done
deny 'refusing transition' stage boot
