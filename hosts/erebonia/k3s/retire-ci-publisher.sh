#!/usr/bin/env bash
# Run --check before switching. Only the old publisher's direct store link
# is disposable, including after garbage collection of its target.
set -eu
case "${1:-}" in
--check | --retire) ;;
*) exit 2 ;;
esac
old=/var/lib/rancher/k3s/server/manifests/flux-ci-inputs.yaml
if [[ -L $old ]]; then
  # Preserve trailing newlines in an unexpected link target.
  IFS= read -r -d '' target < <(readlink -z "$old")
  if [[ $target =~ ^/nix/store/[0123456789abcdfghijklmnpqrsvwxyz]{32}-ci-inputs\.json$ ]]; then
    if [[ $1 == --retire ]]; then rm -- "$old"; fi
    exit 0
  fi
fi
if [[ -e $old || -L $old ]]; then
  echo "Unexpected entry at $old. Inspect it before switching to OCI." >&2
  exit 1
fi
