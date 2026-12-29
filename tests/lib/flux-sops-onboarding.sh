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
  bash scripts/setup-flux-secrets.sh machine --output-dir "$base/extra"
}
reject() {
  if onboard; then
    echo "unexpected onboarding success: $1" >&2
    exit 1
  fi
}

mkdir extra
onboard
[[ -z $(find hosts/machine/secrets -type f) ]]
identity=extra/persist/var/lib/sops-flux/age.key
[[ $(stat -c %a "$identity") == 400 && $(stat -c %a "$(dirname "$identity")") == 700 ]]
backup=$PASSAGE_DIR/clusters/machine/age.key.age
sha256sum .sops.yaml "$identity" "$backup" >state
onboard
sha256sum -c state
# A predeclared recipient must be filled in place without duplicating its rule.
sed -i 's/^  - &flux_machine .*/  - \&flux_machine REPLACE_WITH_PUBLIC_AGE_RECIPIENT/' .sops.yaml
onboard
sha256sum -c state
passage show clusters/machine/age.key | cmp -s "$identity" -

mkdir -p hosts/machine/kubernetes/workloads/agent
workload=hosts/machine/kubernetes/workloads/agent/example.sops.yaml
echo '{"kind":"Secret","data":{"value":"dGVzdA=="}}' |
  sops encrypt --filename-override "$workload" --input-type json --output-type yaml /dev/stdin >fixture.yaml
mv fixture.yaml "$workload"
SOPS_AGE_KEY_FILE=$base/$identity sops decrypt "$workload" | grep -q dGVzdA==
if SOPS_AGE_KEY_FILE=$base/host sops decrypt "$workload" >/dev/null 2>&1; then
  echo "cross-layer decryption succeeded" >&2
  exit 1
fi

cp .sops.yaml rules
for field in stringData data; do
  sed "s/(data|stringData)/$field/" rules >.sops.yaml
  reject "only $field encrypted"
done
# First-match precedence also applies to paths more specific than the probe.
for path in 'hosts/machine/kubernetes/workloads/agent/.*' "$workload"; do
  sed "/^creation_rules:$/a\  - path_regex: ^$path$\n    encrypted_regex: ^(data|stringData)$\n    key_groups:\n      - age: [*admin, *sv_machine]" rules >.sops.yaml
  reject "shadowing rule for $path"
done
mv rules .sops.yaml
onboard

mv "$backup" old
reject "missing backup"
[[ ! -e $backup ]]
mv old "$backup"
mv "$SOPS_AGE_KEY_FILE" inaccessible
reject "unreadable backup"
mv inaccessible "$SOPS_AGE_KEY_FILE"
sha256sum -c state
mv "$identity" staged
cp host "$identity"
reject "conflicting installed key"
cmp -s host "$identity"
mv -f staged "$identity"
cp .sops.yaml rules
sed -i "s/^  - \&flux_machine .*/  - \&flux_machine $(age-keygen -y host)/" .sops.yaml
reject "wrong registered recipient"
mv rules .sops.yaml
sha256sum -c state

# Exercise both SSH invocations using a disposable root. Guard failure
# must happen before the private-key stream starts.
ssh() {
  [[ $1 == -T && $2 == -o && $3 == StrictHostKeyChecking=yes && $4 == -- && $5 == root@fixture ]]
  if [[ $6 != *"mktemp"* ]] && read -r; then
    touch leaked
    return 1
  fi
  bash -c 'id() { echo 0; }
    hostname() { echo "$REMOTE_HOST"; }
    mountpoint() { [[ $2 == /persist ]]; }
    '"$6" installer "$HOME/remote"
}
export -f ssh
if REMOTE_HOST=wrong bash scripts/setup-flux-secrets.sh machine --target root@fixture; then
  exit 1
fi
[[ ! -e leaked && ! -e remote ]]
REMOTE_HOST=machine bash scripts/setup-flux-secrets.sh machine --target root@fixture
cmp -s "$identity" remote/persist/var/lib/sops-flux/age.key
