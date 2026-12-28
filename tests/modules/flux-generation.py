# The NixOS driver supplies machine and subtest and type-checks both.
# ruff: noqa: F821
import json
import shlex
import time
from datetime import timedelta

k = "k3s kubectl "
pilot = k + "-n flux-pilot "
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
    stamp += f"-{time.monotonic_ns()}"
    # A Git parent may reapply a child while its health check runs.
    machine.succeed(flux + f"annotate --field-manager=flux-client-side-apply --overwrite {resource} reconcile.fluxcd.io/requestedAt={stamp}")
    machine.wait_until_succeeds(
        flux + f"get {resource} -o json | jq -e '.status.lastHandledReconcileAt == \"{stamp}\"'",
        timeout=limit,
    )


registry = "/run/registry"
repo = registry + "/v2/proof"


def serve(version: str) -> None:
    machine.succeed("systemctl start registry")
    machine.wait_for_open_port(5000)
    machine.succeed(
        f": >{registry}/access",
        f"mkdir -p {repo}/{{manifests,blobs}}",
        f"cd /etc/proof/{version} && ln -sf $PWD/blobs/sha256:* {repo}/blobs/ "
        f"&& ln -sf $PWD/manifests/* {repo}/manifests/",
    )


def digests(version: str) -> list[str]:
    path = "/etc/proof/" + version
    manifest = json.loads(read(path + "/meta/manifest"))
    layer, = manifest["layers"]
    return [read(path + "/ref").split("@")[1], manifest["config"]["digest"], layer["digest"]]


def cold(version: str) -> None:
    ref = read(f"/etc/proof/{version}/ref")
    # Each fixture has one uncompressed layer. Its digest is also the snapshot chain ID.
    manifest, config, layer = digests(version)
    machine.succeed(
        "k3s crictl ps -a --state Exited --name '^proof$' -q | xargs -r k3s crictl rm",
        f"k3s crictl --timeout 60s rmi {ref}",
    )
    machine.wait_until_succeeds(
        "set -eo pipefail; "
        "k3s ctr images ls >/tmp/images; k3s ctr content ls >/tmp/content; "
        "k3s ctr snapshots ls >/tmp/snapshots; "
        f"! grep -E '{manifest}|{config}|{layer}' /tmp/{{images,content,snapshots}}",
        timeout=90,
    )
    machine.fail(f"k3s crictl inspecti {ref}")
    print("Evicted", version, manifest, config, layer)


def pulled(version: str) -> None:
    for digest in digests(version):
        machine.succeed(f"grep -E 'GET /v2/proof/(blobs|manifests)/{digest} HTTP/.* 200 ' {registry}/access")


def blocked(commit: str, previous: str, ref: str, error: str) -> list[str]:
    reconcile(source, "fetch-" + commit)
    observed(commit, True)
    # Assert the actual failure at the new commit. A manually requested
    # refresh can race a parent apply or the automatic source notification.
    machine.wait_until_succeeds(
        flux + f"get {root} -o json | jq -e '"
        f'(.status.lastAppliedRevision // "" | endswith("{previous}")) and '
        f'(.status.lastAttemptedRevision // "" | endswith("{commit}")) and '
        'any(.status.conditions[]; .type == "Ready" and .status == "False" and .reason == "HealthCheckFailed")\'',
        timeout=limit,
    )
    machine.succeed(
        pilot + "get pods -l app=proof -o json | jq -e '"
        f'.items | length == 1 and (.[0].spec.containers[0].image == "{ref}") and '
        '(.[0].status.containerStatuses[0] | .ready == false and .restartCount == 0 and '
        '(.state.waiting.reason | test("ImagePullBackOff|ErrImagePull")))\'',
        pilot + "get events -o json | jq -r '.items[].message' | "
        f"grep -F '{ref}' | grep -iE '{error}'",
    )
    machine.fail(pilot + "rollout status deploy/proof --timeout=2s")
    history = read("/var/lib/proof/history").splitlines()
    print("Blocked", commit, ref, history, machine.succeed(flux + f"get {root} -o json | jq .status"))
    return history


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
    # Require automatic recovery first, then exclude stale Ready after a reboot.
    reconcile(source, "verified-source")
    observed(digest, True)
    reconcile(root, "verified-root")
    state = json.loads(machine.succeed(flux + f"get {root} -o json"))
    assert state["status"]["lastAppliedRevision"].endswith(digest), state
    assert any(c["type"] == "Ready" and c["status"] == "True" for c in state["status"]["conditions"]), state
    assert state["spec"]["sourceRef"]["name"] == "nixos", state
    assert [item["id"] for item in state["status"]["inventory"]["entries"]] == [
        "flux-pilot_proof_apps_Deployment"
    ], state
    machine.wait_until_succeeds(
        pilot + "get pods -l app=proof -o json | jq -e '"
        f'.items | length == 1 and (.[0].status.containerStatuses[0] | '
        f'(.ready and .imageID == "{ref}"))\'',
        timeout=limit,
    )
    machine.succeed(
        pilot + "rollout status deployment/proof --timeout=30s",
        pilot + "get deploy/proof -o json | jq -e "
        f"'.spec.template.spec.containers[0].image == \"{ref}\"'",
    )
    history = machine.succeed(pilot + "exec deploy/proof -- cat /data/history").splitlines()
    assert machine.succeed(pilot + "exec deploy/proof -- cat /version").strip() == history[-1]
    assert read(f"/etc/proof/{history[-1]}/ref") == ref
    print("Verified", digest, ref, history)
    return history


def uid() -> str:
    return machine.succeed(pilot + "get pvc proof -o jsonpath='{.metadata.uid}'")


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
    a = read("/etc/remotes/a/revision")
    b = read("/etc/remotes/b/revision")
    first = machine.succeed("readlink -f /run/current-system").strip()
    second = first + "/specialisation/b"
    with subtest("Cold bootstrap without Git and automatic recovery"):
        machine.wait_for_unit("multi-user.target")
        machine.fail("systemctl is-active nginx")
        observed(a, False)
        machine.fail(pilot + "get deploy/proof")
        image_a = read("/etc/proof/a/ref")
        image_b = read("/etc/proof/b/ref")
        assert image_a != image_b
        serve("a")
        publish("a")
        machine.wait_until_succeeds(
            flux + "wait --for=condition=Ready kustomization/infrastructure --timeout=10s", timeout=limit
        )
        machine.fail(k + "-n kube-system get addon/flux-pilot")
        # Match the restricted pilot's non-root workload UID on the hostPath volume.
        machine.succeed("install -d -o 1000 /var/lib/proof")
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
metadata: {name: proof, namespace: flux-pilot}
spec:
  storageClassName: ""
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 1Mi}}
YAML""")
        assert check(a, image_a) == ["a"]
        pulled("a")
        claim = uid()
    with subtest("Platform admission and separation from the workload publisher"):
        publisher = k + "--as=system:serviceaccount:flux-system:publish-platform "
        workload = k + "--as=system:serviceaccount:flux-system:nixos "
        machine.succeed(workload + "auth can-i patch deployments -n flux-pilot")
        assert "no" in machine.fail(workload + "auth can-i patch deployments -n default").split()
        issuer = k + "--as=system:serviceaccount:flux-system:publish-issuers "
        for client in (publisher, workload, issuer):
            for action in (
                "patch gitrepositories.source.toolkit.fluxcd.io/nixos -n flux-system",
                "create kustomizations.kustomize.toolkit.fluxcd.io -n flux-system",
                "patch kustomizations.kustomize.toolkit.fluxcd.io/infrastructure -n flux-system",
                "impersonate serviceaccounts/kustomize-controller -n flux-system",
                "impersonate serviceaccounts/install-platform -n flux-platform",
                "create clusterrolebindings.rbac.authorization.k8s.io",
                "patch configmaps/ci-selection -n flux-system",
                "patch validatingadmissionpolicies/publish-platform",
                "create pods -n flux-platform",
                "create serviceaccounts/install-platform --subresource=token -n flux-platform",
            ):
                assert "no" in machine.fail(client + "auth can-i " + action).split()
        for client in (workload, issuer):
            for resource in ("helmreleases", "ocirepositories"):
                for verb in ("create", "patch"):
                    action = f"auth can-i {verb} {resource} -n flux-platform"
                    assert "no" in machine.fail(client + action).split()

        # Probe admission with the real publisher, without persisting a release.
        def probe(**changes: object) -> str:
            release = {
                "apiVersion": "helm.toolkit.fluxcd.io/v2",
                "kind": "HelmRelease",
                "metadata": {"name": "example", "namespace": "flux-platform"},
                "spec": {
                    "interval": "5m",
                    "serviceAccountName": "install-platform",
                    "releaseName": "example",
                    "targetNamespace": "example",
                    "storageNamespace": "example",
                    "chartRef": {"kind": "OCIRepository", "name": "example"},
                    **changes,
                },
            }
            return "echo " + shlex.quote(json.dumps(release)) + " | " + publisher + "create --dry-run=server -f - 2>&1"

        machine.wait_until_succeeds(probe(), timeout=30)
        # API servers pick up new admission bindings asynchronously.
        remote = probe(kubeConfig={"secretRef": {"name": "other"}})
        other = probe(serviceAccountName="other")
        machine.wait_until_succeeds(f"if {other}; then exit 1; fi", timeout=30)
        for invalid in (
            remote,
            other,
            probe(chartRef={"kind": "OCIRepository", "name": "example", "namespace": "other"}),
        ):
            denial = machine.fail(invalid)
            assert "Use the platform installer" in denial, denial
        machine.succeed(probe())

        # Use admin credentials and a restricted-profile Pod to isolate the admission decision.
        pod = {
            "apiVersion": "v1",
            "kind": "Pod",
            "metadata": {"name": "probe", "namespace": "flux-platform"},
            "spec": {
                "serviceAccountName": "install-platform",
                "securityContext": {"runAsNonRoot": True, "seccompProfile": {"type": "RuntimeDefault"}},
                "containers": [{
                    "name": "probe",
                    "image": "registry.k8s.io/pause:3.10",
                    "securityContext": {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}},
                }],
            },
        }
        denial = machine.fail("echo " + shlex.quote(json.dumps(pod)) + " | " + k + "create --dry-run=server -f - 2>&1")
        assert "isolate-platform" in denial, denial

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
            pilot + "exec deploy/proof -- cat /version | grep -Fx a",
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
        patch = flux + f"patch {root} --field-manager=flux-client-side-apply --type=merge -p "
        machine.succeed(
            patch + """'{"spec":{"suspend":true}}'""",
            pilot + "scale deploy/proof --replicas=0",
            pilot + "wait --for=delete pods -l app=proof --timeout=30s",
        )
        reconcile("kustomization/infrastructure", "verify-suspension")
        machine.succeed(flux + f"annotate --field-manager=flux-client-side-apply --overwrite {root} reconcile.fluxcd.io/requestedAt=paused")
        time.sleep(75)
        observed(a, True)
        machine.succeed(
            pilot + "get deployment/proof -o json | jq -e '.spec.replicas == 0'",
            patch + """'{"spec":{"suspend":false}}'""",
        )
        reconcile(root, "resumed")
        assert set(check(a, image_a)) == {"a"}
    with subtest("Invalid input cannot produce a candidate"):
        render = "bash /etc/proof/render /etc/proof/b/template"
        for value in ("", "$" + "{IMAGE}", "127.0.0.1:5000/proof:b", image_b[:-1], image_b + "g"):
            machine.fail(f"IMAGE='{value}' {render} >/tmp/candidate")
            machine.succeed("test ! -s /tmp/candidate")
        machine.fail("env -u IMAGE " + render)
        machine.fail("echo '${UNRESOLVED}' | IMAGE=" + image_b + " bash /etc/proof/render /dev/stdin")
        prior = check(a, image_a)
    with subtest("A syntactically valid but unavailable digest requires a corrected selection"):
        publish("wrong")
        wrong = read("/etc/remotes/wrong/revision")
        # Inject only the fixture source pin, then restore the retained A pin.
        select = flux + f"patch {source} --type=merge -p "
        machine.succeed(select + shlex.quote(json.dumps({"spec": {"ref": {"commit": wrong}}})))
        assert blocked(wrong, a, read("/etc/proof/wrong"), "not found|404") == prior
        machine.succeed(select + shlex.quote(json.dumps({"spec": {"ref": {"commit": a}}})))
        assert check(a, image_a) == prior + ["a"]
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
        machine.succeed(pilot + "exec deploy/proof -- cat /version | grep -Fx a")
        publish("b")
    with subtest("Publish B late while Git stays online"):
        prior = prior + ["a"]
        assert blocked(b, a, image_b, "not found|404") == prior
        serve("b")
        assert check(b, image_b) == prior + ["b"]
        pulled("b")
    with subtest("Boot B, recover from delayed Git startup"):
        restart()
        observed(b, False)
        publish("b")
        assert check(b, image_b)[-1] == "b"
        assert uid() == claim
    with subtest("Cold rollback to A with Git restored before the registry"):
        cold("a")
        machine.succeed(
            f"nix-env -p {profile} --rollback",
            f"test {profile} -ef {first}",
            f"{profile}/bin/switch-to-configuration boot",
        )
        restart()
        machine.succeed(f"test /run/current-system -ef {first}")
        observed(a, False)
        publish("b")
        prior = blocked(a, b, image_a, "connection refused")
        serve("a")
        assert check(a, image_a) == prior + ["a"]
        pulled("a")
        assert uid() == claim
    with subtest("Reactivate retained B after complete workload cache loss"):
        cold("b")
        serve("b")
        machine.succeed(
            f"nix-env -p {profile} --set $(readlink -f {second})",
            f"{profile}/bin/switch-to-configuration switch",
        )
        history = check(b, image_b)
        pulled("b")
        assert history == prior + ["a", "b"]
        assert uid() == claim
finally:
    print(machine.execute(k + "get pods -A; " + flux + "get gitrepositories,kustomizations -o yaml; cat /run/registry/access; journalctl -u registry -u nginx -u fcgiwrap-git -u k3s | tail -40"))
