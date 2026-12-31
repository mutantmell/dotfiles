# The NixOS driver injects machine, release records and verifier functions.
# ruff: noqa: F821
timeout = timedelta(minutes=8)
flux = "k3s kubectl -n flux-system "
profile = "/nix/var/nix/profiles/system"


def switch(path: str) -> None:
    machine.succeed(f"nix-env -p {profile} --set $(readlink -f {path})", f"{profile}/bin/switch-to-configuration switch")


def check(chart: dict, release: dict) -> int:
    deadline = time.monotonic() + timeout.total_seconds()
    reason = "Operator query failed"
    while time.monotonic() < deadline:
        code, output = machine.execute(OPERATOR_QUERY + " 2>/tmp/flux-probe.err")
        if code == 0:
            try:
                return verify_operator(json.loads(output), {**release, "chart": chart})
            except (KeyError, ValueError) as exc:
                reason = str(exc)
                print(reason)
        time.sleep(3)
    print(machine.execute("cat /tmp/flux-probe.err"))
    raise AssertionError(reason)


def identities() -> str:
    return machine.succeed(flux + "get fluxinstance/flux gitrepository/retained crd/gitrepositories.source.toolkit.fluxcd.io -o json | jq -er '.items[].metadata.uid'")


machine.start()
try:
    machine.wait_until_succeeds("k3s kubectl wait --for=condition=Ready node/machine --timeout=10s", timeout=timedelta(minutes=10))
    base = machine.succeed("readlink -f /run/current-system").strip()
    revision = check(previous["chart"], previous)
    machine.succeed(flux + """apply -f - <<'YAML'
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata: {name: retained}
spec: {suspend: true, interval: 1h, url: https://example.invalid/retained}
YAML""")
    retained = identities()
    with subtest("Direct release upgrade in one generation switch"):
        switch(base + "/specialisation/current")
        upgraded = check(current["chart"], current)
        if current["chart"] != previous["chart"] or current["operator"]["digest"] != previous["operator"]["digest"]:
            assert upgraded > revision
        assert identities() == retained
    with subtest("Repeat activation and roll back"):
        switch(base + "/specialisation/current")
        assert check(current["chart"], current) == upgraded
        switch(base)
        restored = check(previous["chart"], previous)
        if upgraded > revision:
            assert restored > upgraded
        assert identities() == retained
    if current["chart"] != previous["chart"]:
        with subtest("Independent chart-only change from the restored baseline"):
            switch(base + "/specialisation/chart")
            assert check(current["chart"], previous) > restored
            assert identities() == retained
finally:
    print(machine.execute("k3s kubectl get pods -A -o wide; k3s kubectl get events -A | tail -30; k3s crictl images --digests"))
