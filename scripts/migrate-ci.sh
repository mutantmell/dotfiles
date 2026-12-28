#!/usr/bin/env bash
set -euo pipefail
case ${2:-} in
--prepare | --agent | --worker) ;;
*)
  echo "Usage: $0 <host> --prepare|--agent|--worker" >&2; exit 2
  ;;
esac
exec bash "$(dirname "$0")/lib/handoff-ssh.sh" ci "$@"
