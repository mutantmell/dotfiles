# shellcheck shell=bash
# Slots are reused. Trust a host key read through the authenticated KubeVirt
# console, and bind that pin to the current instance, not just its DNS name.
ensure_host_pin() {
  local name=$1 host=$2 action=${3:-reuse}
  local pins="$STATE/$name/known_hosts" uid key algorithm blob tmp
  [[ $host =~ ^dev-[0-9]+\.internal$ && $pins =~ ^/[a-zA-Z0-9_./-]+$ ]] || {
    echo "invalid slot or unsupported SSH state path: $host $pins" >&2
    return 1
  }
  uid=$(kubectl get vmi "dm-$name" -n "$NAMESPACE" -o json |
    jq -er --arg host "$host" '
      select((.metadata.labels["dev-machine-slot"] + ".internal") == $host)
      | .metadata.uid | select(type == "string" and length > 0)') || {
      echo "cannot confirm VMI for $name at $host" >&2
      return 1
    }
  if [[ ! -s $pins && $action != enroll ]]; then
    echo "run dev-machine up for $name to configure verified SSH first" >&2
    return 1
  fi
  if [[ -s $pins ]] && grep -Fq " vmi=$uid" "$pins" && [[ -z ${DEV_MACHINE_HOST_KEY:-} ]]; then
    return 0
  fi

  key=${DEV_MACHINE_HOST_KEY:-}
  if [[ -z $key ]]; then
    echo "In another terminal run: dev-machine console $name" >&2
    echo "In the VM run: cat /etc/ssh/ssh_host_ed25519_key.pub" >&2
    echo "Paste the public key here (or set DEV_MACHINE_HOST_KEY from that console)." >&2
    [[ -t 0 ]] && read -r key || return 1
  fi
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
