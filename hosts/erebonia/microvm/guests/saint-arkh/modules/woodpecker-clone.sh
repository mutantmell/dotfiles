#!/usr/bin/env bash
# The workload selects a digest. Saint-Arkh authorizes the trusted repository.
set -euo pipefail
ref=$(cat "$1")
if [[ ! $ref =~ ^localhost:5000/woodpecker-plugin-git@sha256:[0-9a-f]{64}$ ]]; then
  echo 'Unapproved Woodpecker clone plugin reference' >&2
  exit 1
fi
printf 'WOODPECKER_DEFAULT_CLONE_PLUGIN=%s\n' "$ref"
printf 'WOODPECKER_PLUGINS_TRUSTED_CLONE=%s,plugin-git\n' "$ref"
