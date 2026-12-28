#!/usr/bin/env bash
# Smoke-test transport, the skip gate and retirement ordering offline.
set -euo pipefail
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export sandbox scripts=$1
mkdir "$sandbox"/{legacy,state,run,k3s,checkout}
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
git() { echo revision; }
export -f ssh id hostname nix git

reject() {
  if "$@"; then
    echo "Unexpected success: $*" >&2
    exit 1
  fi
}
export host=root@erebonia.internal
for mode in --prepare --apply --verify; do
  bash "$scripts/migrate-cert-manager.sh" erebonia.internal "$mode"
  test "$(cat "$sandbox/invoked")" = "$mode"
  unlink "$sandbox/invoked"
done
export host=root@alias
bash "$scripts/migrate-cert-manager.sh" "$host" --prepare
test "$(cat "$sandbox/invoked")" = --prepare
unlink "$sandbox/invoked"
reject env truncate=yes bash "$scripts/migrate-cert-manager.sh" "$host" --apply
reject bash "$scripts/migrate-cert-manager.sh" --apply
reject bash "$scripts/migrate-cert-manager.sh" "" --apply
reject bash "$scripts/migrate-cert-manager.sh" "$host" --prepare --apply
reject bash "$scripts/migrate-cert-manager.sh" "$host"
reject bash "$scripts/migrate-cert-manager.sh" --prepare --apply
test ! -e "$sandbox/invoked"

cd "$sandbox"
ln -s legacy system
sed -e '/^main "\$@"/d' -e 's@/run/current-system@./system@g' \
  "$scripts/lib/migrate-cert-manager.sh" >worker
cat >>worker <<'SH'
state=$sandbox/state
tmp=run
roots=k3s/roots.yaml
marker=$roots.skip
profile=selected
stat() { echo 0:700; }
flock() { :; }
git() {
  case "$1" in
    symbolic-ref) echo main ;;
    status) : ;;
    rev-parse) echo "$adopt_rev" ;;
    show) echo roots ;;
    *) exit 1 ;;
  esac
}
k() { echo "${addon:-}"; }
continuity() { echo guest; }
identity() { echo issuer; }
history() { echo 1; }
history_uid() { echo uid; }
cmctl() { :; }
await_ready() { :; }
admission() { test -f "$marker"; }
retired() { test -f retired; }
verify() { test -f retired && test ! -e "$marker"; }
main "$@" "${rev:-revision}"
SH
cat >run/retire-cert-manager.sh <<'SH'
set -eu
if [[ $1 == --apply ]]; then
  test "$4" -ef legacy
  test -f k3s/roots.yaml.skip
  test -z "${fail:-}"
  touch retired
fi
SH
# A pending boot generation must not change the running legacy baseline.
mkdir selected
reject env addon=published bash worker --prepare
bash worker --prepare
test "$(<state/baseline/original)" -ef legacy
test -f k3s/roots.yaml.skip
reject bash worker --prepare
reject bash worker --apply
unlink system
mkdir switched
ln -s switched system
cp run/roots k3s/roots.yaml
reject bash worker --apply
ln -sfn selected system
echo wrong >k3s/roots.yaml
reject bash worker --apply
cp run/roots k3s/roots.yaml
reject env rev=changed bash worker --apply
reject env addon=published bash worker --apply
unlink k3s/roots.yaml.skip
reject bash worker --apply
touch k3s/roots.yaml.skip
reject env fail=yes bash worker --apply
test -f k3s/roots.yaml.skip
test ! -e retired
bash worker --apply
test -f retired
test ! -e k3s/roots.yaml.skip
bash worker --verify
reject bash worker --apply
