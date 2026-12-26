#!/usr/bin/env bash
set -eu
# Only the disposable repository and a complete immutable pin are permitted.
[[ ${IMAGE:?} =~ ^127\.0\.0\.1:5000/proof@sha256:[0-9a-f]{64}$ ]] || exit 1
rendered=$(sed "s|@IMAGE@|$IMAGE|g" "$1")
[[ $rendered != *"\${"* && $rendered != *'@IMAGE@'* ]] || exit 1
printf '%s\n' "$rendered"
