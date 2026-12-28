#!/usr/bin/env bash
# One-shot SSH handoff for #387. Prepare before switching. Apply after switching.
set -euo pipefail
usage() {
  echo "Usage: $0 <host> --prepare|--apply" >&2
  exit 2
}

case ${2:-} in
--prepare | --apply) ;;
*) usage ;;
esac
exec bash "$(dirname "$0")/lib/handoff-ssh.sh" cert-manager "$@"
