#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
source "$HOST_KEY"

export STATE=$PWD
export NAMESPACE=dev-machines
mkdir example
instance="instance-1"
kubectl() {
  case "$*" in
  'get vmi dm-example -n dev-machines -o json')
    local uid=$instance
    if [[ -e changed ]]; then uid=replaced; fi
    jq -n --arg uid "$uid" '{metadata: {uid: $uid, labels: {"dev-machine-slot": "dev-3"}}}'
    ;;
  "-n dev-machines get pods -l kubevirt.io/created-by=$instance -o json")
    jq -n --arg uid "${owner:-$instance}" '{items: [{status: {phase:"Running"},
      metadata: {name:"launcher",ownerReferences:[{controller:true,kind:"VirtualMachineInstance",uid:$uid}]}}]}'
    ;;
  "-n dev-machines exec launcher -c compute -- virsh -c qemu+unix:///session?socket=/var/run/libvirt/virtqemud-sock qemu-agent-command dev-machines_dm-example --timeout 5 "*)
    [[ $mode != denied ]] || return 1
    local request=${!#}
    case $(jq -r .execute <<<"$request") in
    guest-exec)
      jq -e '.arguments == {path:"/run/current-system/sw/bin/cat",arg:["/etc/ssh/ssh_host_ed25519_key.pub"],"capture-output":true}' <<<"$request" >/dev/null || return 1
      echo '{"return":{"pid":42}}'
      ;;
    guest-exec-status)
      jq -e '.arguments.pid == 42' <<<"$request" >/dev/null || return 1
      case $mode in
      race) touch changed ;;
      delayed)
        if [[ ! -e started ]]; then
          touch started
          echo '{"return":{"exited":false}}'
          return
        elif [[ ! -e generated ]]; then
          touch generated
          echo '{"return":{"exited":true,"exitcode":1}}'
          return
        fi
        ;;
      esac
      jq -n --arg key "$key_data" '{return:{exited:true,exitcode:0,"out-data":($key|@base64)}}'
      ;;
    *) return 1 ;;
    esac
    ;;
  *) return 1 ;;
  esac
}
reject() {
  if ensure_host_pin example "$@" </dev/null; then
    echo "unexpected pin acceptance for $*" >&2
    exit 1
  fi
}
mode=denied
reject dev-3.internal enroll
mode=ready
key_data="ssh-ed25519 malformed"
reject dev-3.internal enroll
ssh-keygen -q -t ed25519 -N "" -f test-key
key_data=$(cat test-key.pub)
reject dev-3.internal
reject dev-2.internal enroll
owner=other reject dev-3.internal enroll
mode=delayed
ensure_host_pin example dev-3.internal enroll </dev/null
mode=denied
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
key_data=$(cat new-key.pub)
mode=race
reject dev-3.internal
grep -Fq "$(cut -d' ' -f2 test-key.pub)" example/known_hosts
rm changed
mode=ready
ensure_host_pin example dev-3.internal </dev/null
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
