#!/usr/bin/env bash
set -euo pipefail
case ${2:-} in
--prepare | --network | --apply) ;;
*)
  echo "Usage: $0 <host> --prepare|--network|--apply" >&2; exit 2
  ;;
esac
exec bash "$(dirname "$0")/lib/handoff-ssh.sh" virtualization "$@"
