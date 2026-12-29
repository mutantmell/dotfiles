#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
source "$HOST_KEY"

export STATE=$PWD
export NAMESPACE=dev-machines
mkdir example
instance="instance-1"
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
export DEV_MACHINE_HOST_KEY="ssh-ed25519 malformed"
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
instance="instance-2"
reject dev-3.internal
ssh-keygen -q -t ed25519 -N "" -f new-key
export DEV_MACHINE_HOST_KEY
DEV_MACHINE_HOST_KEY=$(cat new-key.pub)
ensure_host_pin example dev-3.internal
grep -Fq "$(cut -d' ' -f2 new-key.pub)" example/known_hosts

# Parse the real provider with the pinned CLI, then inspect the effective
# OpenSSH policy without making a network connection.
export HOME=$PWD/home DEVPOD_HOME=$PWD/devpod
mkdir -p "$HOME"
configure_ssh_provider example dev-3.internal
command_line=$(devpod provider list --output json | jq -er '
  .["dm-example"].config |
  select(.agent.injectGitCredentials == "false" and .agent.injectDockerCredentials == "false") |
  .exec.command[0]')
policy=$(COMMAND=true bash -c "${command_line/exec ssh /exec ssh -G }" 2>/dev/null)
grep -qx 'stricthostkeychecking true' <<<"$policy"
grep -Fxq "userknownhostsfile $PWD/example/known_hosts" <<<"$policy"
grep -qx 'forwardagent no' <<<"$policy"
