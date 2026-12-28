#!/usr/bin/env bash
# Once, before switching the existing Erebonia cluster to the Git inventory.
set -euo pipefail
[[ $# == 1 && -n $1 && $1 != -* ]] || {
  echo "Usage: $0 <host>" >&2; exit 2
}
target=$1
[[ $target == *@* ]] || target=root@$target
exec ssh -T -o ForwardAgent=no -- "$target" 'test "$(hostname -s)" = erebonia && bash -s' \
  <"$(dirname "$0")/lib/retire-flux-bootstrap.sh"
