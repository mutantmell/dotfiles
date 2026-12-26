# The NixOS driver supplies machine and subtest and type-checks both.
# ruff: noqa: F821
import json
import time
from datetime import timedelta

k = "k3s kubectl "
flux = k + "-n flux-system "
root = "kustomization.kustomize.toolkit.fluxcd.io/root"
profile = "/nix/var/nix/profiles/system"
limit = timedelta(minutes=6)


def ready() -> None:
    machine.wait_until_succeeds(
        flux + "wait --for=condition=Ready fluxinstance/flux --timeout=10s",
        timeout=limit,
    )
    for controller in ("source", "kustomize"):
        machine.wait_until_succeeds(
            flux + f"rollout status deploy/{controller}-controller --timeout=5s",
            timeout=limit,
        )


def read(path: str) -> str:
    return machine.succeed("cat " + path).strip()


def stage(path: str = "/etc/proof", reader: str = "cat") -> tuple[str, str, str]:
    # Anchor verification to the selected generation even for a damaged copy.
    trusted = machine.succeed("readlink -f /etc/proof").strip()
    if path == "/etc/proof":
        path = trusted
    status, output = machine.execute(f"cd {path} && sha256sum -c {trusted}/checksums")
    if status:
        raise ValueError("checksum: " + output)
    status, output = machine.execute(f"{reader} {path}/image.tar | k3s ctr images import -")
    if status:
        raise ValueError("import: " + output)
    digest = read(path + "/digest")
    ref = read(path + "/ref")
    tag = "localhost/proof:" + read(path + "/version")
    source = "proof-" + digest[7:27]
    machine.succeed(
        f"test \"$(k3s ctr images ls | awk '$1 == \"{tag}\" {{print $3}}')\" = {ref.split('@')[1]}",
        f"k3s ctr images tag --force {tag} {ref}",
        f"k3s crictl inspecti {ref} >/dev/null",
        f"cp -r {path}/{{blobs,manifests}} /var/lib/registry/",
    )
    stamp = str(time.time_ns())
    machine.succeed(flux + f"""apply --server-side --field-manager=nixos -f - <<'YAML'
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: {source}
  annotations:
    reconcile.fluxcd.io/requestedAt: "{stamp}"
spec:
  interval: 1m
  url: oci://10.42.0.1:5000/proof
  insecure: true
  ref:
    digest: {digest}
YAML""")
    return digest, ref, stamp


def select(staged: tuple[str, str, str]) -> tuple[str, str]:
    digest, ref, stamp = staged
    source = "proof-" + digest[7:27]
    machine.wait_until_succeeds(
        flux + f"get ocirepository/{source} -o json | jq -e '"
        f'.status.lastHandledReconcileAt == "{stamp}" and '
        f'(.status.artifact.revision // "" | endswith("{digest}")) and '
        'any(.status.conditions[]; .type == "Ready" and .status == "True")\'',
        timeout=timedelta(seconds=60),
    )
    # Single write to change the selection. No mutable image map.
    machine.succeed(flux + f"""apply --server-side --field-manager=nixos -f - <<'YAML'
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: root
spec:
  interval: 10s
  prune: true
  wait: true
  sourceRef:
    kind: OCIRepository
    name: {source}
YAML""")
    return digest, ref


def check(pair: tuple[str, str]) -> list[str]:
    digest, ref = pair
    machine.wait_until_succeeds(
        flux + f"get {root} -o json | jq -e '"
        f'(.status.lastAppliedRevision // "" | endswith("{digest}")) and '
        'any(.status.conditions[]; .type == "Ready" and .status == "True")\'',
        timeout=limit,
    )
    state = json.loads(machine.succeed(flux + f"get {root} -o json"))
    assert state["spec"]["sourceRef"]["name"] == "proof-" + digest[7:27], state
    assert [item["id"] for item in state["status"]["inventory"]["entries"]] == [
        "default_proof_apps_Deployment"
    ], state
    machine.wait_until_succeeds(
        k + "get pods -l app=proof -o json | jq -e '"
        f'.items | length == 1 and (.[0].status.containerStatuses[0] | '
        f'(.ready and .imageID == "{ref}"))\'',
        timeout=limit,
    )
    machine.succeed(
        k + "rollout status deployment/proof --timeout=30s",
        k + "get deploy/proof -o json | jq -e "
        f"'.spec.template.spec.containers[0].image == \"{ref}\"'",
    )
    history = machine.succeed(k + "exec deploy/proof -- cat /data/history").splitlines()
    print("Verified", digest, ref, history)
    return history


def uid() -> str:
    return machine.succeed(k + "get pvc proof -o jsonpath='{.metadata.uid}'")


def restart() -> None:
    # Simulate a power cut after staging a durable profile, without relying on
    # an orderly controller shutdown to prepare the next boot.
    machine.succeed("sync")
    machine.crash()
    machine.start()
    ready()
    machine.succeed("test /run/booted-system -ef /run/current-system")
    # The API can return Ready from the persisted database before kubelet
    # reconnects. Require the current boot ID and a live round trip to the pod.
    boot = read("/proc/sys/kernel/random/boot_id")
    machine.wait_until_succeeds(
        k + f"get node machine -o json | jq -e '.status.nodeInfo.bootID == \"{boot}\"'",
        timeout=limit,
    )
    machine.wait_until_succeeds(k + "exec deploy/proof -- cat /version", timeout=limit)
    wait_for_request(request_reconcile())


def request_reconcile() -> str:
    stamp = str(time.time_ns())
    machine.succeed(flux + f"annotate --overwrite {root} reconcile.fluxcd.io/requestedAt={stamp}")
    return stamp


def wait_for_request(stamp: str) -> None:
    machine.wait_until_succeeds(
        flux + f"get {root} -o json | jq -e '.status.lastHandledReconcileAt == \"{stamp}\"'",
        timeout=limit,
    )


machine.start()
try:
    ready()
    machine.succeed(k + """apply -f - <<'YAML'
apiVersion: v1
kind: PersistentVolume
metadata: {name: proof}
spec:
  storageClassName: ""
  capacity: {storage: 1Mi}
  accessModes: [ReadWriteOnce]
  hostPath: {path: /var/lib/proof, type: DirectoryOrCreate}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: proof}
spec:
  storageClassName: ""
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 1Mi}}
YAML""")
    with subtest("A from a fresh bootstrap"):
        a = select(stage())
        assert check(a) == ["a"]
        machine.fail(
            "curl -fsS -X PUT http://127.0.0.1:5000/v2/proof/manifests/main",
            "curl -fsS http://127.0.0.1:5000/v2/proof/manifests/main",
        )
        claim = uid()
        first = machine.succeed("readlink -f /run/current-system").strip()
        machine.succeed(f"test {first} -ef {profile}")
    with subtest("Suspend, inject drift and resume"):
        patch = flux + f"patch {root} --type=merge -p "
        machine.succeed(
            patch + """'{"spec":{"suspend":true}}'""",
            k + "scale deploy/proof --replicas=0",
            k + "wait --for=delete pods -l app=proof --timeout=30s",
        )
        request_reconcile()
        # Allow a requested reconciliation and a full 10s interval plus jitter.
        time.sleep(15)
        machine.succeed(
            k + "get deployment/proof -o json | jq -e '.spec.replicas == 0'",
            patch + """'{"spec":{"suspend":false}}'""",
        )
        wait_for_request(request_reconcile())
        assert check(a)[-1] == "a"
    with subtest("Switch the system profile without promoting an incomplete selection"):
        machine.succeed(
            f"nix-env -p {profile} --set $(readlink -f {first}/specialisation/b)",
            f"{profile}/bin/switch-to-configuration switch",
            "test $(cat /etc/proof/version) = b",
        )
        ready()
        def reject(reason: str, reader: str = "cat") -> None:
            try:
                stage("/tmp/candidate", reader)
            except ValueError as error:
                assert str(error).startswith(reason + ":"), error
                print("Rejected", error)
            else:
                raise AssertionError(f"Expected {reason} failure")
            machine.fail("k3s crictl inspecti $(cat /etc/proof/ref)")
            assert set(check(a)) == {"a"}

        machine.succeed("cp -rL /etc/proof /tmp/candidate", "rm /tmp/candidate/ref")
        reject("checksum")
        machine.succeed(f"cp {first}/etc/proof/ref /tmp/candidate/ref")
        reject("checksum")
        machine.succeed("cp -f /etc/proof/ref /tmp/candidate/ref")
        reject("import", "head -c 4096")
    with subtest("Stage B with an unavailable source, leave A in place"):
        machine.succeed("systemctl stop proof-registry")
        candidate = stage()
        assert a[0] != candidate[0] and a[1] != candidate[1]
        machine.wait_until_succeeds(
            flux + f"get ocirepository/proof-{candidate[0][7:27]} -o json | jq -e '"
            'any(.status.conditions[]; .type == "Ready" and .status == "False")' + "'",
            timeout=timedelta(seconds=60),
        )
        assert set(check(a)) == {"a"}
        machine.succeed("systemctl start proof-registry")
    with subtest("Retry B and boot it from disk"):
        b = select(stage())
        assert b == candidate[:2]
        assert check(b)[-1] == "b"
        restart()
        assert read("/etc/proof/version") == "b"
        assert check(b)[-1] == "b"
        assert uid() == claim
    with subtest("Remove A's image references and stage the rollback for boot"):
        machine.succeed(
            f"k3s ctr images rm localhost/proof:a {a[1]}",
            f"nix-env -p {profile} --rollback",
            f"test {profile} -ef {first}",
            f"{profile}/bin/switch-to-configuration boot",
        )
        machine.fail(f"k3s crictl inspecti {a[1]}")
        assert read("/etc/proof/version") == "b"
        restart()
        machine.succeed(f"test /run/current-system -ef {first}")
        assert select(stage()) == a
        history = check(a)
        assert history[0] == history[-1] == "a" and "b" in history
        assert uid() == claim
finally:
    print(machine.execute(k + "get pods -A; " + flux + "get ocirepositories,kustomizations; journalctl -u proof-registry | tail -20; " + k + "get events -A | tail -20"))
