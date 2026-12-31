# The NixOS driver injects machine, release records and verifier functions.
# ruff: noqa: F821
timeout = timedelta(minutes=8)
flux = "k3s kubectl -n flux-system "
profile = "/nix/var/nix/profiles/system"


def invocation() -> str:
    return machine.succeed("systemctl show flux-verify.service -p InvocationID --value").strip()


def verified() -> None:
    machine.wait_until_succeeds("systemctl is-active flux-verify.service", timeout=timeout)
    machine.succeed("test $(systemctl show flux-verify.service -p SubState --value) = exited")


def switch(path: str, expect_success: bool = True) -> None:
    before = invocation()
    machine.succeed(f"nix-env -p {profile} --set $(readlink -f {path})", f"{profile}/bin/switch-to-configuration switch")
    machine.wait_until_succeeds(f"test x$(systemctl show flux-verify.service -p InvocationID --value) != x{before}", timeout=30)
    if expect_success:
        verified()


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
    verified()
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
    with subtest("A failed verification leaves the switch successful and waits for a new activation"):
        switch(base + "/specialisation/offline", expect_success=False)
        machine.succeed("test $(systemctl show flux-verify.service -p ActiveState --value) = activating")
        machine.wait_until_succeeds("systemctl is-failed flux-verify.service", timeout=60)
        machine.succeed("systemctl --failed --no-legend | grep -F flux-verify.service")
        failed = invocation()
        machine.sleep(6)
        assert failed == invocation()
        machine.succeed("systemctl is-failed flux-verify.service")
        switch(base + "/specialisation/current")
        assert check(current["chart"], current) == upgraded
    with subtest("A live activation supersedes a pending run even on the same generation"):
        override = "/run/systemd/system/flux-verify.service.d"
        machine.succeed(
            f"mkdir -p {override}",
            f"printf '[Service]\nEnvironment=KUBECONFIG=/dev/null\n' > {override}/offline.conf",
            "systemctl daemon-reload",
            "systemctl restart --no-block flux-verify.service",
        )
        machine.wait_until_succeeds(
            "test $(systemctl show flux-verify.service -p ActiveState --value) = activating && "
            "test $(systemctl show flux-verify.service -p MainPID --value) -gt 0", timeout=30,
        )
        machine.succeed(
            f"rm {override}/offline.conf",
            "systemctl daemon-reload",
            "test $(systemctl show flux-verify.service -p ActiveState --value) = activating",
        )
        switch(base + "/specialisation/current")
    with subtest("Only live activation and manual retry trigger verification"):
        before = invocation()
        machine.succeed(f"{profile}/bin/switch-to-configuration dry-activate", f"{profile}/bin/switch-to-configuration boot")
        assert before == invocation()
        machine.succeed(f"{profile}/bin/switch-to-configuration test")
        verified()
        assert before != invocation()
        before = invocation()
        machine.succeed("systemctl restart flux-verify.service")
        verified()
        assert before != invocation()
        assert check(current["chart"], current) == upgraded
    with subtest("Roll back to previous release"):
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
    print(machine.execute("journalctl -u flux-verify -u flux-verify-dispatch --no-pager | tail -80"))
    print(machine.execute("k3s kubectl get pods -A -o wide; k3s kubectl get events -A | tail -30; k3s crictl images --digests"))
