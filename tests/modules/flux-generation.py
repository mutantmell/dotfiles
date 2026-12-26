# The NixOS driver supplies machine and subtest and type-checks both.
# ruff: noqa: F821
import json
import time
from datetime import timedelta

k = "k3s kubectl "
flux = k + "-n flux-system "
root = "kustomization.kustomize.toolkit.fluxcd.io/nixos"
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


source = "gitrepository/nixos"


def publish(version: str) -> None:
    machine.succeed(f"ln -sfn /etc/remotes/{version} /run/published", "systemctl start nginx")
    url = "https://10.42.0.1/proof.git/info/refs?service=git-"
    curl = "curl -fsS --cacert /run/proof-git/ca.crt "
    revision = read(f"/etc/remotes/{version}/revision")
    machine.wait_until_succeeds(curl + url + f"upload-pack | grep -a {revision}", timeout=30)
    status = machine.succeed(
        "curl -sS --cacert /run/proof-git/ca.crt -o /dev/null -w '%{http_code}' " + url + "receive-pack"
    )
    assert status.strip() == "403", status


def reconcile(resource: str, stamp: str) -> None:
    machine.succeed(flux + f"annotate --overwrite {resource} reconcile.fluxcd.io/requestedAt={stamp}")
    machine.wait_until_succeeds(
        flux + f"get {resource} -o json | jq -e '.status.lastHandledReconcileAt == \"{stamp}\"'",
        timeout=limit,
    )


def import_image(path: str) -> str:
    ref = read(path + "/ref")
    tag = "localhost/proof:" + read(path + "/version")
    machine.succeed(
        f"cd {path} && sha256sum -c checksums && k3s ctr images import image.tar",
        f"""test "$(k3s ctr images ls | awk '$1 == "{tag}" {{print $3}}')" = "{ref.split('@')[1]}" """,
        f"k3s ctr images tag --force {tag} {ref}",
        f"k3s crictl inspecti {ref} >/dev/null",
    )
    return ref


def observed(commit: str, available: bool) -> None:
    condition = "True" if available else "False"
    artifact = f'(.status.artifact.revision // "" | endswith("{commit}")) and ' if available else ""
    machine.wait_until_succeeds(
        flux + f"get {source} -o json | jq -e '"
        f'.metadata.generation as $gen | .spec.ref.commit == "{commit}" and ' + artifact +
        f'any(.status.conditions[]; .type == "Ready" and .status == "{condition}" and .observedGeneration == $gen)' + "'",
        timeout=limit,
    )


def check(digest: str, ref: str) -> list[str]:
    observed(digest, True)
    machine.wait_until_succeeds(
        flux + f"get {root} -o json | jq -e '"
        f'(.status.lastAppliedRevision // "" | endswith("{digest}")) and '
        'any(.status.conditions[]; .type == "Ready" and .status == "True")\'',
        timeout=limit,
    )
    state = json.loads(machine.succeed(flux + f"get {root} -o json"))
    assert state["spec"]["sourceRef"]["name"] == "nixos", state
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
    a = read("/etc/remotes/a/revision")
    b = read("/etc/remotes/b/revision")
    first = machine.succeed("readlink -f /run/current-system").strip()
    second = first + "/specialisation/b"
    with subtest("Cold bootstrap without Git and automatic recovery"):
        machine.wait_for_unit("multi-user.target")
        machine.fail("systemctl is-active nginx")
        observed(a, False)
        machine.fail(k + "get deploy/proof")
        image_a = import_image("/etc/proof")
        publish("a")
        assert check(a, image_a) == ["a"]
        claim = uid()
    with subtest("An untrusted server cannot supply the next revision"):
        machine.succeed(
            "systemctl stop nginx",
            "cp /run/proof-git/untrusted.crt /run/proof-git/server.crt",
            "systemctl start nginx",
        )
        machine.wait_for_open_port(443)
        reconcile(source, "bad-ca")
        observed(a, False)
        machine.succeed(
            flux + f"get {source} -o json | jq -r '.status.conditions[].message' | grep -i x509",
            k + "exec deploy/proof -- cat /version | grep -Fx a",
            "systemctl stop nginx",
            "cp /run/proof-git/ca.crt /run/proof-git/server.crt",
        )
        publish("a")
        observed(a, True)
    with subtest("Advancing main cannot promote B while reconciliation is active"):
        publish("b")
        reconcile(source, "advanced-main")
        reconcile(root, "active-root")
        assert set(check(a, image_a)) == {"a"}
    with subtest("Suspension preserves drift until resume"):
        patch = flux + f"patch {root} --type=merge -p "
        machine.succeed(
            patch + """'{"spec":{"suspend":true}}'""",
            k + "scale deploy/proof --replicas=0",
            k + "wait --for=delete pods -l app=proof --timeout=30s",
        )
        machine.succeed(flux + f"annotate --overwrite {root} reconcile.fluxcd.io/requestedAt=paused")
        time.sleep(75)
        observed(a, True)
        machine.succeed(
            k + "get deployment/proof -o json | jq -e '.spec.replicas == 0'",
            patch + """'{"spec":{"suspend":false}}'""",
        )
        reconcile(root, "resumed")
        assert set(check(a, image_a)) == {"a"}
    with subtest("An incomplete local import does not qualify B"):
        candidate = second + "/etc/proof"
        machine.fail(f"head -c 4096 {candidate}/image.tar | k3s ctr images import -")
        machine.fail("k3s crictl inspecti " + read(candidate + "/ref"))
        image_b = import_image(candidate)
        assert image_b != image_a
        assert set(check(a, image_a)) == {"a"}
    with subtest("Switch during outage, then restore a Git remote missing the selected commit"):
        machine.succeed(
            "systemctl stop nginx",
            f"nix-env -p {profile} --set $(readlink -f {second})",
            f"{profile}/bin/switch-to-configuration switch",
        )
        observed(b, False)
        publish("a")
        # Require a fresh failed fetch against the online A-only server.
        reconcile(source, "missing-b")
        observed(b, False)
        machine.succeed(k + "exec deploy/proof -- cat /version | grep -Fx a")
        publish("b")
        assert check(b, image_b)[-1] == "b"
    with subtest("Boot B, recover from delayed Git startup"):
        restart()
        observed(b, False)
        publish("b")
        assert check(b, image_b)[-1] == "b"
        assert uid() == claim
    with subtest("Boot retained A with main still at B, restore A image and Git"):
        machine.succeed(
            f"k3s ctr images rm localhost/proof:a {image_a}",
            f"nix-env -p {profile} --rollback",
            f"test {profile} -ef {first}",
            f"{profile}/bin/switch-to-configuration boot",
        )
        machine.fail(f"k3s crictl inspecti {image_a}")
        restart()
        machine.succeed(f"test /run/current-system -ef {first}")
        observed(a, False)
        assert import_image("/etc/proof") == image_a
        publish("b")
        history = check(a, image_a)
        assert history[0] == history[-1] == "a" and "b" in history
        assert uid() == claim
finally:
    print(machine.execute(k + "get pods -A; " + flux + "get gitrepositories,kustomizations -o yaml; journalctl -u nginx -u fcgiwrap-git -u k3s | tail -40"))
