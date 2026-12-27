#!/usr/bin/env bash
# Smoke-test transport, boot selection and transition ordering offline.
set -euo pipefail
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export sandbox scripts=$1
mkdir "$sandbox"/{system,stage,adopt,run,k3s,checkout}
ssh() {
  [[ $5 == "$host" ]]
  local remote=$6
  remote=${remote//\/etc\/nixos/$sandbox/checkout}
  remote=${remote//\/persist\/k3s/$sandbox/k3s}
  remote=${remote//\/var\/lib\/rancher\/k3s/$sandbox/k3s}
  remote=${remote//\/run\/migrate-cert-manager/$sandbox/run/migrate-cert-manager}
  if [[ ${truncate:-no} == yes ]]; then
    head -c 40 | bash -c "$remote"
  else
    bash -c "$remote"
  fi
}
id() { echo 0; }
hostname() { echo erebonia; }
nix() {
  [[ $1 == shell && ${9} == bash ]]
  cmp "${10}" "$scripts/lib/migrate-cert-manager.sh"
  cmp "$(dirname "${10}")/retire-cert-manager.sh" "$scripts/lib/retire-cert-manager.sh"
  echo "${11}" >"$sandbox/invoked"
}
export -f ssh id hostname nix

reject() {
  if "$@"; then
    echo "Unexpected success: $*" >&2
    exit 1
  fi
}
export host=root@erebonia
for mode in --check --apply --verify; do
  bash "$scripts/migrate-cert-manager.sh" erebonia "$mode"
  test "$(cat "$sandbox/invoked")" = "$mode"
  unlink "$sandbox/invoked"
done
export host=root@alias
bash "$scripts/migrate-cert-manager.sh" "$host" --check
test "$(cat "$sandbox/invoked")" = --check
unlink "$sandbox/invoked"
reject env truncate=yes bash "$scripts/migrate-cert-manager.sh" "$host" --apply
reject bash "$scripts/migrate-cert-manager.sh" --apply
reject bash "$scripts/migrate-cert-manager.sh" "" --apply
reject bash "$scripts/migrate-cert-manager.sh" "$host" --check --apply
reject bash "$scripts/migrate-cert-manager.sh" "$host"
reject bash "$scripts/migrate-cert-manager.sh" --check --apply
test ! -e "$sandbox/invoked"

# Switch and bootctl fixtures use the pinned NixOS and systemd message formats.
cd "$sandbox"
sed -e '/^main "\$@"/d' -e 's@/run/current-system@./system@g' \
  -e 's@/sys/firmware/efi@./efi@g' "$scripts/lib/migrate-cert-manager.sh" >worker
mkdir -p system/{bin,etc/systemd/system}
touch system/kernel system/etc/systemd/system/k3s.service
# shellcheck disable=SC2016 # The simulated switch reads its runtime plan.
printf '#!%s\necho "would activate the configuration..."\necho "$plan"\n' "$BASH" >system/bin/switch-to-configuration
chmod +x system/bin/switch-to-configuration
cat >>worker <<'SH'
profile=system
bootctl() { echo "[{\"isDefault\":true,\"cmdline\":\"init=$entry/init quiet\"}]"; }
"$@"
SH
entry=system bash worker boot_default system
reject env entry=wrong bash worker boot_default system
mkdir -p efi/efivars
touch efi/efivars/LoaderEntryOneShot-test
reject env entry=system bash worker boot_default system
plan="would stop the following units: systemd-tmpfiles-resetup.service" bash worker preview system
reject env plan="would restart the following units: k3s.service" bash worker preview system
reject env plan="would stop the following units: systemd-tmpfiles-resetup.service, sshd.service" bash worker preview system
reject env plan="would restart systemd" bash worker preview system

# Exercise the coordinator with stubbed side effects. The VM suite covers
# the actual retirement and the admission probes individually.
sed -i '$d' worker
mkdir baseline
echo system >baseline/original
cat >>worker <<'SH'
tmp=.
state=.
stage=stage
adopt=adopt
stage_rev=first
adopt_rev=second
mode=$1
preview() { echo "preview $1"; }
compare_continuity() { :; }
compare_identity() { :; }
compare_history() { :; }
arm() { echo "arm $1"; }
activate() { echo "activate $1"; }
retired() { :; }
source_ready() { :; }
root_ready() { :; }
admission() { echo admission; [[ ${fail_gate:-no} != yes ]]; }
verify() { echo verify; }
rollout
SH
# shellcheck disable=SC2016
echo 'echo "retire $1"' >retire-cert-manager.sh
bash worker --apply >actual
diff -u - actual <<'EXPECTED'
preview stage
preview adopt
retire --check
arm stage
retire --apply
activate stage
Checking source_ready first
Checking root_ready nixos first 1
admission
arm adopt
activate adopt
verify
EXPECTED
reject env fail_gate=yes bash worker --apply >failed
test "$(tail -1 failed)" = admission
test "$(bash worker --verify)" = verify
