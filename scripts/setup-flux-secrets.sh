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
[[ $# == 1 && $host =~ ^[a-z0-9][a-z0-9-]*$ && -f hosts/$host/k3s/flux.nix ]] ||
  fail "usage: $0 <host with k3s/flux.nix>"
for tool in age-keygen jq passage sops; do
  command -v "$tool" >/dev/null || fail "missing $tool"
done

entry="clusters/$host/age.key"
secret="hosts/$host/secrets/flux.yaml"
workloads="hosts/$host/kubernetes"
anchor="flux_$host"
tmp=$(mktemp -d -p /dev/shm)
trap 'rm -rf "$tmp"' EXIT
[[ -d $workloads && -d hosts/$host/secrets && ! -L $secret ]] || fail "check the host layout"

# Refuse a missing or inaccessible backup for an already enrolled cluster.
# Never replace an existing Passage entry, even if it fails to decrypt.
if ! passage show "$entry" >"$tmp/key" 2>/dev/null; then
  backup="${PASSAGE_DIR:-$HOME/.passage/store}/$entry.age"
  if [[ -e $backup || -L $backup || -e $secret ]] ||
    grep -Fq "&$anchor " .sops.yaml ||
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

# Validate the proposed rules and encrypted payload in tmpfs before publishing.
cp .sops.yaml "$tmp/.sops.yaml"
if grep -Fq "&$anchor " .sops.yaml; then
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

# Check the effective recipients, including the order of SOPS creation rules.
encrypt() {
  (cd "$tmp" && sops encrypt --filename-override "$1" --input-type json --output-type "$2" /dev/stdin)
}
check_recipients() {
  jq -e --arg admin "$admin" --arg target "$1" '
    (.sops.age | map(.recipient) | sort) == ([$admin, $target] | sort)' >/dev/null
}
echo '{"kind":"Secret","stringData":{"probe":"test"}}' |
  encrypt "$workloads/probe.sops.yaml" json >"$tmp/probe"
check_recipients "$recipient" <"$tmp/probe"
jq -e '.kind == "Secret" and (.stringData.probe | startswith("ENC["))' "$tmp/probe" >/dev/null

mkdir -p "$tmp/hosts/$host/secrets"
if [[ -e $secret ]]; then
  cp "$secret" "$tmp/$secret"
else
  jq -Rs '{"flux-age-key": .}' <"$tmp/key" | encrypt "$secret" yaml >"$tmp/$secret"
fi
grep -q '^flux-age-key: ENC\[' "$tmp/$secret" || fail "expected an encrypted identity"
sops decrypt --extract '["flux-age-key"]' "$tmp/$secret" | cmp -s "$tmp/key" - ||
  fail "encrypted bootstrap identity differs from Passage or admin decryption failed"
# Check the host rule separately without re-encrypting an existing file.
echo '{"probe":"test"}' | encrypt "$secret" json | check_recipients "$server"
# SOPS compares the stored recipient metadata to the creation rule. A
# change here requires an explicit operator review, never an implicit rekey.
cp "$tmp/$secret" "$tmp/original"
(cd "$tmp" && sops updatekeys --yes "$secret")
cmp -s "$tmp/original" "$tmp/$secret" || fail "host recipients differ, review sops updatekeys for $secret"
if ! cmp -s "$tmp/.sops.yaml" .sops.yaml; then
  install -m 0644 "$tmp/.sops.yaml" .sops.yaml
fi
if [[ ! -e $secret ]]; then
  install -m 0644 "$tmp/$secret" "$secret"
fi
echo "Verified passage:$entry. Review and commit .sops.yaml and $secret."
