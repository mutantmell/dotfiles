#!/usr/bin/env bash
set -euo pipefail
source "$HOST_KEY"

STATE=$PWD
NAMESPACE=dev-machines
mkdir example
instance=instance-1
kubectl() {
  jq -n --arg uid "$instance" '{metadata: {uid: $uid, labels: {"dev-machine-slot": "dev-3"}}}'
}
reject() {
  if ensure_host_pin example "$@" </dev/null; then
    echo "unexpected pin acceptance for $*" >&2
    exit 1
  fi
}

ssh-keygen -q -t ed25519 -N "" -f test-key
reject dev-3.internal enroll
DEV_MACHINE_HOST_KEY="ssh-ed25519 malformed"
reject dev-3.internal enroll
DEV_MACHINE_HOST_KEY=$(cat test-key.pub)
reject dev-3.internal
reject dev-2.internal enroll
ensure_host_pin example dev-3.internal enroll
unset DEV_MACHINE_HOST_KEY
ensure_host_pin example dev-3.internal </dev/null
ssh-keygen -F dev-3.internal -f example/known_hosts >/dev/null
ssh() {
  [[ " $* " == *" -o StrictHostKeyChecking=yes "* ]]
  [[ " $* " == *" -o UserKnownHostsFile=$PWD/example/known_hosts "* ]]
  [[ " $* " == *" -o ForwardAgent=no "* ]]
}
ssh_dev example dev-3.internal true
instance=instance-2
reject dev-3.internal
ssh-keygen -q -t ed25519 -N "" -f new-key
DEV_MACHINE_HOST_KEY=$(cat new-key.pub)
ensure_host_pin example dev-3.internal
grep -Fq "$(cut -d' ' -f2 new-key.pub)" example/known_hosts
