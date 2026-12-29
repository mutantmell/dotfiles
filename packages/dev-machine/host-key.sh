# shellcheck shell=bash
vmi_uid_for_slot() {
  kubectl get vmi "dm-$1" -n "$NAMESPACE" -o json |
    jq -er --arg host "$2" '
      select(.metadata.deletionTimestamp == null and
             (.metadata.labels["dev-machine-slot"] + ".internal") == $host)
      | .metadata.uid | select(type == "string" and length > 0)'
}

# KubeVirt 1.8's guestosinfo omits SSH keys. Use the launcher’s libvirt
# connection to the same guest agent, without a VM login or a network probe.
guest_agent_command() {
  kubectl -n "$NAMESPACE" exec "$1" -c compute -- virsh \
    -c 'qemu+unix:///session?socket=/var/run/libvirt/virtqemud-sock' \
    qemu-agent-command "${NAMESPACE}_dm-$2" --timeout 5 "$3"
}

guest_host_key() {
  local name=$1 uid=$2 pod pid status
  pod=$(kubectl -n "$NAMESPACE" get pods -l "kubevirt.io/created-by=$uid" -o json |
    jq -er --arg uid "$uid" '
      [.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running")
       | select(any(.metadata.ownerReferences[]?;
                    .kind == "VirtualMachineInstance" and .uid == $uid and .controller))
       | .metadata.name] | select(length == 1) | .[0]') || return 1

  # AgentConnected can precede sshd's first-boot host key generation.
  local deadline=$((SECONDS + 60))
  while ((SECONDS < deadline)); do
    pid=$(guest_agent_command "$pod" "$name" \
      '{"execute":"guest-exec","arguments":{"path":"/run/current-system/sw/bin/cat","arg":["/etc/ssh/ssh_host_ed25519_key.pub"],"capture-output":true}}' |
      jq -er '.return.pid | select(type == "number" and . > 0)') || return 1
    while ((SECONDS < deadline)); do
      status=$(guest_agent_command "$pod" "$name" \
        "{\"execute\":\"guest-exec-status\",\"arguments\":{\"pid\":$pid}}") || return 1
      case $(jq -r '.return.exited' <<<"$status") in
      false) sleep 1 ;;
      true)
        if jq -e '.return.exitcode == 1' <<<"$status" >/dev/null; then
          sleep 2
          break
        fi
        jq -er '.return | select(.exitcode == 0 and (."out-truncated" != true))
          | ."out-data" | @base64d' <<<"$status"
        return $?
        ;;
      *) return 1 ;;
      esac
    done
  done
  return 1
}

ensure_host_pin() {
  local name=$1 host=$2 action=${3:-reuse}
  local pins="$STATE/$name/known_hosts" uid key algorithm blob tmp
  [[ $host =~ ^dev-[0-9]+\.internal$ && $pins =~ ^/[a-zA-Z0-9_./-]+$ ]] || {
    echo "invalid slot or unsupported SSH state path: $host $pins" >&2
    return 1
  }
  uid=$(vmi_uid_for_slot "$name" "$host") || {
    echo "cannot confirm VMI for $name at $host" >&2
    return 1
  }
  if [[ ! -s $pins && $action != enroll ]]; then
    echo "run dev-machine up for $name to configure verified SSH first" >&2
    return 1
  fi
  if [[ -s $pins ]] && grep -Fq " vmi=$uid" "$pins"; then
    return 0
  fi

  echo "==> reading $name SSH host key via the guest agent" >&2
  key=$(guest_host_key "$name" "$uid") || {
    echo "Could not read the SSH host key for dm-$name. Check AgentConnected and launcher pod exec access." >&2
    return 1
  }
  [[ $(vmi_uid_for_slot "$name" "$host") == "$uid" ]] || {
    echo "VMI changed during SSH enrollment. Retry dev-machine up." >&2
    return 1
  }
  read -r algorithm blob _ <<<"$key"
  if [[ $algorithm != ssh-ed25519 || ! $blob =~ ^[A-Za-z0-9+/=]+$ ]] ||
    ! ssh-keygen -lf - <<<"$algorithm $blob" >/dev/null; then
    echo "expected the VM's Ed25519 public host key" >&2
    return 1
  fi
  tmp=$(mktemp "$pins.XXXXXX") || return 1
  printf '%s %s %s vmi=%s\n' "$host" "$algorithm" "$blob" "$uid" >"$tmp" &&
    mv -f "$tmp" "$pins"
}

# Use the same OpenSSH options for the SSH provider and direct input streams.
dev_ssh_options() {
  SSH_DEV_OPTIONS=(
    -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$STATE/$1/known_hosts"
    -o GlobalKnownHostsFile=/dev/null -o UpdateHostKeys=no -o VerifyHostKeyDNS=no
    -o ForwardAgent=no -o ControlPath=none -o BatchMode=yes
  )
}

ssh_dev() {
  local name=$1 host=$2
  shift 2
  dev_ssh_options "$name"
  ssh "${SSH_DEV_OPTIONS[@]}" -o ConnectTimeout=5 "dev@$host" "$@"
}

# The stock provider prepends StrictHostKeyChecking=no before EXTRA_FLAGS.
# Use DevPod's command provider so both paths execute the same OpenSSH policy.
configure_ssh_provider() {
  local name=$1 host=$2 provider="dm-$1" file="$STATE/$1/provider.yaml"
  dev_ssh_options "$name"
  # DevPod passes the guest command in COMMAND. Keep it one SSH argument.
  # shellcheck disable=SC2016
  jq -n --args '{
    name: "verified-ssh",
    version: "1.0.0",
    agent: {
      path: "/home/dev/.devpod/bin/agent",
      injectGitCredentials: "false", injectDockerCredentials: "false",
      docker: {path: "/run/current-system/sw/bin/podman-rootful", install: false}
    },
    exec: {command: ("exec ssh " + ($ARGS.positional | @sh) + " \"$COMMAND\"")}
  }' -- "${SSH_DEV_OPTIONS[@]}" "dev@$host" >"$file" || return 1
  devpod provider delete "$provider" 2>/dev/null || true
  devpod provider add "$file" --name "$provider" --use
}
