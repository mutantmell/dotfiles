#!/usr/bin/env bash
# Run with the pinned Passage, SOPS and age in a sandbox.
set -euo pipefail
base=$(mktemp -d -p /dev/shm)
trap 'rm -rf "$base"' EXIT
export HOME=$base PASSAGE_DIR="$base/.passage/store" SOPS_AGE_KEY_FILE="$base/.passage/identities"
mkdir -p "$PASSAGE_DIR" "$base"/{scripts,hosts/machine/{secrets,k3s,kubernetes}}
cp "$SETUP" "$base/scripts/setup-flux-secrets.sh"
cd "$base"
touch hosts/machine/k3s/flux.nix
age-keygen -pq -o "$SOPS_AGE_KEY_FILE" 2>/dev/null
age-keygen -pq -o host 2>/dev/null
cat >.sops.yaml <<YAML
keys:
  - &admin $(age-keygen -y "$SOPS_AGE_KEY_FILE")
  - &sv_machine $(age-keygen -y host)
creation_rules:
  - path_regex: hosts/machine/secrets/[^/]+\.yaml$
    key_groups:
      - age:
          - *admin
          - *sv_machine
YAML
onboard() {
  bash scripts/setup-flux-secrets.sh machine
}
reject() {
  if onboard; then
    echo "unexpected onboarding success: $1" >&2
    exit 1
  fi
}

onboard
secret=hosts/machine/secrets/flux.yaml
backup=$PASSAGE_DIR/clusters/machine/age.key.age
sha256sum .sops.yaml "$secret" "$backup" >state
onboard
sha256sum -c state
SOPS_AGE_KEY_FILE=$base/host sops decrypt --extract '["flux-age-key"]' "$secret" >identity
passage show clusters/machine/age.key | cmp -s identity -

workload=hosts/machine/kubernetes/example.sops.yaml
echo '{"kind":"Secret","data":{"value":"dGVzdA=="}}' |
  sops encrypt --filename-override "$workload" --input-type json --output-type yaml /dev/stdin >fixture.yaml
mv fixture.yaml "$workload"
SOPS_AGE_KEY_FILE=$base/identity sops decrypt "$workload" | grep -q dGVzdA==
if SOPS_AGE_KEY_FILE=$base/identity sops decrypt "$secret" >/dev/null 2>&1 ||
  SOPS_AGE_KEY_FILE=$base/host sops decrypt "$workload" >/dev/null 2>&1; then
  echo "cross-layer decryption succeeded" >&2
  exit 1
fi

mv "$backup" old
reject "missing backup"
[[ ! -e $backup ]]
mv old "$backup"
mv "$SOPS_AGE_KEY_FILE" inaccessible
reject "unreadable backup"
mv inaccessible "$SOPS_AGE_KEY_FILE"
sha256sum -c state
cp .sops.yaml rules
sed -i '/\*sv_machine/d' .sops.yaml
sops updatekeys --yes "$secret" >/dev/null 2>&1
mv rules .sops.yaml
reject "wrong bootstrap recipients"
