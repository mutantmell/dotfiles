#!/usr/bin/env bash
# Validate both retired writers before unlinking either. Collected store
# targets are harmless. Unexpected files and links need operator review.
set -eu
case "${1:-}" in
--check | --retire) ;;
*) exit 2 ;;
esac
links=()
check_link() {
  local old=/var/lib/rancher/k3s/server/manifests/$1.yaml target
  if [[ -L $old ]]; then
    # Preserve trailing newlines in an unexpected link target.
    IFS= read -r -d '' target < <(readlink -z "$old")
    if [[ $target =~ ^/nix/store/[0123456789abcdfghijklmnpqrsvwxyz]{32}- && ${target#*-} == "$2" ]]; then
      links+=("$old")
      return
    fi
  fi
  if [[ -e $old || -L $old ]]; then
    echo "Unexpected entry at $old. Inspect it before switching." >&2
    exit 1
  fi
}
check_link flux-ci-inputs ci-inputs.json
check_link runtimeclasses runtimeclasses-manifest-runtimeclasses
if [[ $1 == --retire && ${#links[@]} -gt 0 ]]; then
  rm -- "${links[@]}"
fi
