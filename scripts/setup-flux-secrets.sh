#!/usr/bin/env bash
# Run on the operator workstation. Never install a cluster key as a host key.
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."

fail() {
  echo "Flux SOPS: $*" >&2
  exit 1
}

host=${1:-}
[[ $host =~ ^[a-z0-9][a-z0-9-]*$ && -f hosts/$host/k3s/flux.nix ]] ||
  fail "expected a host with k3s/flux.nix"
shift
mode=${1:-}
destination=${2:-}
case $mode in
"") [[ $# == 0 ]] || fail "unexpected arguments" ;;
--output-dir) [[ $# == 2 && -d $destination ]] || fail "expected existing staging directory" ;;
--target)
  [[ $# == 2 && $destination == root@?* ]] || fail "expected root@host"
  remote=(ssh -T -o StrictHostKeyChecking=yes -- "$destination")
  # Verify the destination before sending any private material.
  guard="test \"\$(id -u)\" = 0 && test \"\$(hostname -s)\" = '$host' && mountpoint -q /persist || exit 1"
  "${remote[@]}" "$guard" </dev/null || fail "verify root, SSH host key, hostname and /persist mount"
  ;;
*) fail "usage: $0 HOST [--target root@host | --output-dir DIR]" ;;
esac
for tool in age-keygen jq passage sops; do
  command -v "$tool" >/dev/null || fail "missing $tool"
done

entry="clusters/$host/age.key"
workloads="hosts/$host/kubernetes"
anchor="flux_$host"
stub="  - &$anchor REPLACE_WITH_PUBLIC_AGE_RECIPIENT"
tmp=$(mktemp -d -p /dev/shm)
trap 'rm -rf "$tmp"' EXIT
[[ -d $workloads ]] || fail "check the host layout"

# Refuse a missing or inaccessible backup for an already enrolled cluster.
# Never replace an existing Passage entry, even if it fails to decrypt.
if ! passage show "$entry" >"$tmp/key" 2>/dev/null; then
  backup="${PASSAGE_DIR:-$HOME/.passage/store}/$entry.age"
  if [[ -e $backup || -L $backup ]] ||
    { grep -Fq "&$anchor " .sops.yaml && ! grep -Fqx "$stub" .sops.yaml; } ||
    [[ -n $(find "$workloads" -name '*.sops.yaml' -print -quit) ]]; then
    fail "restore access to passage:$entry before retrying"
  fi
  rm -f "$tmp/key"
  age-keygen -pq -o "$tmp/key" 2>/dev/null
  passage insert -m "$entry" <"$tmp/key"
  passage show "$entry" | cmp -s "$tmp/key" - || fail "verify passage:$entry"
fi

recipient=$(age-keygen -y "$tmp/key")
[[ $recipient =~ ^age1pq1[a-z0-9]+$ ]] || fail "expected one PQ age identity"
admin=$(awk '$2 == "&admin" {print $3}' .sops.yaml)
server=$(awk -v key="&sv_$host" '$2 == key {print $3}' .sops.yaml)
[[ $admin == age1pq1* && $server == age1pq1* && $admin != "$server" && $recipient != "$server" && $recipient != "$admin" ]] ||
  fail "require distinct admin, host and cluster PQ identities"

# Check a non-sensitive Secret against the proposed rules in tmpfs.
cp .sops.yaml "$tmp/.sops.yaml"
if grep -Fqx "$stub" .sops.yaml; then
  sed -i "s/^  - &$anchor REPLACE_WITH_PUBLIC_AGE_RECIPIENT$/  - \&$anchor $recipient/" "$tmp/.sops.yaml"
elif grep -Fq "&$anchor " .sops.yaml; then
  grep -Fqx "  - &$anchor $recipient" .sops.yaml || fail "cluster recipient mismatch"
else
  sed -i "/^keys:$/a\  - \&$anchor $recipient" "$tmp/.sops.yaml"
  cat >>"$tmp/.sops.yaml" <<RULE

  - path_regex: ^$workloads/.*\.sops\.yaml$
    encrypted_regex: ^(data|stringData)$
    key_groups:
      - age:
          - *admin
          - *$anchor
RULE
fi

# SOPS applies the first matching rule. A package-specific rule can shadow
# the host rule, so test real filenames as well as future files in each package.
probe_rule() (
  cd "$tmp"
  echo '{"kind":"Secret","data":{"probe":"dGVzdA=="},"stringData":{"other":"test"}}' |
    sops encrypt --filename-override "$1" --input-type json --output-type json /dev/stdin |
    jq -e --arg admin "$admin" --arg target "$recipient" '
      (.sops.age | map(.recipient) | sort) == ([$admin, $target] | sort)
      and (.sops | keys - ["age","encrypted_regex","lastmodified","mac","version"] == [])
      and .sops.encrypted_regex == "^(data|stringData)$"
      and .kind == "Secret"
      and (.data.probe | startswith("ENC[AES256_GCM,"))
      and (.stringData.other | startswith("ENC[AES256_GCM,"))' >/dev/null
)
probe_rule "$workloads/probe.sops.yaml" || fail "unexpected workload encryption policy"
for package in "$workloads"/workloads/*/; do
  [[ -d $package ]] || continue
  probe_rule "${package}probe.sops.yaml" || fail "unexpected encryption policy for $package"
done
find "$workloads" -name '*.sops.yaml' -print0 >"$tmp/paths"
while IFS= read -r -d "" path; do
  probe_rule "$path" || fail "unexpected encryption policy for $path"
done <"$tmp/paths"
if ! cmp -s "$tmp/.sops.yaml" .sops.yaml; then
  install -m 0644 "$tmp/.sops.yaml" .sops.yaml
fi
echo "Verified passage:$entry. Review and commit the public recipient in .sops.yaml."
[[ -n $mode ]] || exit 0

# Share the same no-overwrite installer for nixos-anywhere and live SSH.
# Read the integrity check and key only from stdin. Never put them in argv.
installer=$(cat <<'INSTALL'
set -eu
umask 077
dir=${1:-}/persist/var/lib/sops-flux
key=$dir/age.key
test ! -L "$dir"
install -d -m 0700 "$dir"
if test -z "${1:-}"; then chown root:root "$dir"; fi
stage=$(mktemp "$dir/.age.XXXXXX")
trap 'rm -f "$stage"' EXIT
read -r expected
cat >"$stage"
test "$expected" = "$(sha256sum <"$stage")"
chmod 0400 "$stage"
if ! ln -T "$stage" "$key" 2>/dev/null; then
  if test -L "$key" || ! test -f "$key" || ! cmp -s "$stage" "$key"; then
    echo "Refusing to replace an existing Flux identity" >&2
    exit 1
  fi
  chmod 0400 "$key"
fi
if test -z "${1:-}"; then chown root:root "$key"; fi
echo "Verified $key"
INSTALL
)
{
  sha256sum <"$tmp/key"
  cat "$tmp/key"
} | if [[ $mode == --target ]]; then
  "${remote[@]}" "$guard
$installer"
else
  bash -c "$installer" install "$destination"
fi
