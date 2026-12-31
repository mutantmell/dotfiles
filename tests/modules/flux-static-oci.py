# The NixOS driver provides machine and subtest.
# ruff: noqa: F821
import json
import shlex
import time
from datetime import timedelta

k = "k3s kubectl "
flux = k + "-n flux-system "
pilot = k + "-n flux-pilot "
root = "kustomization.kustomize.toolkit.fluxcd.io/nixos"
profile = "/nix/var/nix/profiles/system"
registry = "localhost:5000"
url = "https://" + registry + "/v2/"
trusted = "curl -fsS --cacert /run/static-oci/server.crt "
curl = trusted + "--cert /run/static-oci/runtime.crt --key /run/static-oci/runtime.key "
source = "https://10.42.0.1:5001/v2/"
authenticated = trusted + "--cert /run/static-oci/client.crt --key /run/static-oci/client.key "
limit = timedelta(minutes=6)


platform = k + "-n flux-platform "
grants = "sa/publish-retired clusterrole/publish-retired clusterrolebinding/publish-retired"
hold = "test.example.org/hold"


def set_hold(client: str, name: str, enabled: bool) -> None:
    # Only touch the test finalizer. The controller must finish its own work.
    command = client + "patch " + name + " --type=json -p "
    if enabled:
        ops = [{"op": "add", "path": "/metadata/finalizers/-", "value": hold}]
    else:
        obj = json.loads(machine.succeed(client + "get " + name + " -o json"))
        path = "/metadata/finalizers/" + str(obj["metadata"]["finalizers"].index(hold))
        ops = [{"op": "test", "path": path, "value": hold}, {"op": "remove", "path": path}]
    machine.succeed(command + shlex.quote(json.dumps(ops)))


def assert_blocked(client: str, name: str, permissions: str) -> None:
    machine.wait_until_succeeds(
        client + "get " + name + " -o json | jq -e '.metadata.deletionTimestamp != null'", timeout=limit,
    )
    machine.succeed(client + "get " + permissions)


def guard_probes() -> None:
    for client, resources, policy in (
        (flux, grants, "protect-flux-publishers"),
        (platform, "role/publish-platform rolebinding/publish-platform", "protect-flux-publishers"),
        (platform, "sa/install-platform clusterrolebinding/install-platform", "protect-helm-installer"),
    ):
        for resource in resources.split():
            denial = machine.fail(client + "delete --dry-run=server --wait=false " + resource + " 2>&1")
            assert policy in denial, denial


def digest(index: str) -> str:
    return machine.succeed("jq -r '.manifests[0].digest' /etc/proof/" + index + ".json").strip()


def check(version: str) -> tuple[str, str]:
    start = time.monotonic()
    image = digest("index")
    bundle = digest("bundle")
    ref = registry + "/proof@" + image
    children = ["infrastructure", "nixos"]
    if version != "c":
        children.append("runtimeclasses")
    if version == "a":
        children.extend(["retired", "multus", "shared"])
    revisions = [("ocirepository/nixos", "artifact.revision")]
    revisions.extend((f"kustomization.kustomize.toolkit.fluxcd.io/{name}", "lastAppliedRevision") for name in children)
    for obj, field in revisions:
        machine.wait_until_succeeds(
            flux + f"get {obj} -o json | jq -e '"
            f'(.status.{field} // "" | endswith("{bundle}")) and '
            'any(.status.conditions[]; .type == "Ready" and .status == "True")\'',
            timeout=limit,
        )
    machine.wait_until_succeeds(
        pilot + "get pods -l app=proof -o json | jq -e '"
        f'.items | length == 1 and (.[0].status.containerStatuses[0] | .ready and .imageID == "{ref}")\'',
        timeout=limit,
    )
    image_version = "a" if version == "a" else "b"
    machine.wait_until_succeeds(pilot + f"exec deploy/proof -- cat /version | grep -Fx {image_version}", timeout=90)
    expected = {"a": ["runsc", "runc-kvm"], "b": ["runsc"], "c": []}[version]
    machine.wait_until_succeeds(
        k + "get runtimeclasses -l kustomize.toolkit.fluxcd.io/name=runtimeclasses -o json "
        + f"| jq -e '([.items[].handler] | sort) == {json.dumps(sorted(expected))}'",
        timeout=90,
    )
    machine.succeed(k + "get namespace/flux-platform validatingadmissionpolicy/isolate-platform")
    disposable = (
        "kustomization/retired runtimeclass/retired kustomization/multus "
        "kustomization/shared runtimeclass/shared role/flux-kubevirt-health rolebinding/flux-kubevirt-health "
        "validatingadmissionpolicy/temporary validatingadmissionpolicybinding/temporary "
        "sa/publish-platform " + grants
    )
    # Verify actual uninstall including both chart payload and Helm storage.
    for client, names in (
        (flux, disposable),
        (platform, ("helmrelease/multus sa/install-platform clusterrolebinding/install-platform "
                   "role/publish-platform rolebinding/publish-platform")),
        (k + "-n kube-system ", "configmap/uninstall-proof secret/sh.helm.release.v1.multus.v1"),
    ):
        if version == "a":
            machine.succeed(client + "get " + names)
        else:
            machine.succeed(client + "wait --for=delete --timeout=90s " + names)
    if version != "a":
        machine.succeed(k + "wait --for=delete --timeout=90s runtimeclass/runc-kvm")
    shared = grants.replace("publish-retired", "publish-kubevirt")
    if version == "b":
        # The auxiliary health grant and one consumer are gone. The remaining
        # Kustomization must still be able to finalize with the same account.
        machine.succeed(flux + "get " + shared)
        denial = machine.fail(flux + "delete sa/publish-kubevirt --dry-run=server --wait=false 2>&1")
        assert "protect-flux-publishers" in denial, denial
    if version == "c":
        machine.succeed(flux + "wait --for=delete --timeout=90s kustomization/runtimeclasses runtimeclass/runsc "
                        + shared)
    print("Verified", version, bundle, ref, "in", time.monotonic() - start)
    return image, bundle


def request(path: str) -> str:
    return (authenticated + source if path.startswith("clusters/") else curl + url) + path


def manifest(image: str) -> str:
    return request("proof/manifests/" + image)


def assert_missing(path: str) -> None:
    machine.succeed(request(path).replace("-fsS", "-sS") + " -o /dev/null -w '%{http_code}' | grep -Fx 404")


def image_digests(image: str) -> tuple[str, str, str]:
    # The single-layer snapshot key is the uncompressed diff ID. The registry
    # and containerd content store address the compressed layer separately.
    config, layer = machine.succeed(
        manifest(image) + """ | jq -er 'select(.layers | length == 1)
        | select(.layers[0].mediaType == "application/vnd.oci.image.layer.v1.tar+gzip")
        | .config.digest,.layers[0].digest'"""
    ).split()
    snapshot = machine.succeed(
        request("proof/blobs/" + config) + " | jq -er '.rootfs.diff_ids | select(length == 1) | .[0]'"
    ).strip()
    assert layer != snapshot
    return config, layer, snapshot


def evict(image: str, config: str, layer: str, snapshot: str) -> None:
    machine.succeed(
        "k3s crictl ps -a --state Exited --name '^proof$' -q | xargs -r k3s crictl rm",
        f"k3s crictl --timeout 60s rmi {registry}/proof@{image}",
    )
    machine.wait_until_succeeds(
        "set -eo pipefail; k3s ctr images ls >/tmp/images; k3s ctr content ls >/tmp/content; "
        "k3s ctr snapshots ls >/tmp/snapshots; "
        f"! grep -E '{image}|{config}|{layer}|{snapshot}' /tmp/{{images,content,snapshots}}",
        timeout=90,
    )
    machine.fail(f"k3s crictl inspecti {registry}/proof@{image}")


machine.start()
try:
    with subtest("Bootstrap Flux and a cold workload without Git"):
        machine.wait_for_unit("nginx.service")
        machine.wait_until_succeeds(curl + url, timeout=limit)
        # Cold image imports can delay node registration on nested VM runners.
        # Start the workload deadline only once the node can schedule Flux.
        machine.wait_until_succeeds(
            k + "wait --for=condition=Ready node/machine --timeout=10s",
            timeout=timedelta(minutes=10),
        )
        machine.wait_until_succeeds(k + "get ns flux-pilot", timeout=limit)
        machine.succeed("install -d -o 1000 /var/lib/proof")
        machine.succeed(pilot + """apply -f - <<'YAML'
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
        a, ca = check("a")
        machine.wait_for_unit("flux-verify.service", timeout=limit)
        machine.succeed("test $(systemctl show flux-verify.service -p SubState --value) = exited")
        guard_probes()
        generation_a = machine.succeed("readlink -f /run/current-system").strip()
        generation_c = machine.succeed("readlink -f /run/current-system/specialisation/c").strip()
    with subtest("Digest-only routes, TLS, ranges and isolation"):
        status, output = machine.execute("curl -fsS " + url)
        assert status == 60, (status, output)  # CURLE_PEER_FAILED_VERIFICATION
        machine.succeed(curl + url, authenticated + source)
        for denied in (trusted + url, trusted + source, curl + source, authenticated + url):
            machine.succeed(denied.replace("-fsS", "-sS") + " -o /dev/null -w '%{http_code}' | grep -Fx 400")
        denied = machine.fail(pilot + "exec deploy/proof -- wget --no-check-certificate -O- " + source + " 2>&1")
        assert "Connection refused" in denied or "400 Bad Request" in denied, denied
        machine.succeed(
            manifest(a) + f" -I | grep -Fi 'docker-content-digest: {a}'",
            manifest(a) + " -I | grep -Fi 'content-type: application/vnd.oci.image.manifest.v1+json'",
            manifest(a) + f" | sha256sum | grep '^{a[7:]}'",
        )
        config, layer, snapshot = image_digests(a)
        blob = request("proof/blobs/" + layer)
        machine.succeed(
            blob + " -I | grep -Fi 'content-type: application/octet-stream'",
            blob + f" -I | grep -Fi 'docker-content-digest: {layer}'",
            blob + " --range 0-1023 -o /tmp/part",
            "test $(stat -c %s /tmp/part) = 1024",
            blob + " --continue-at - -o /tmp/part",
            f"sha256sum /tmp/part | grep '^{layer[7:]}'",
        )
        for method in ("PUT", "POST", "PATCH", "DELETE"):
            machine.succeed(curl.replace("-fsS", "-sS") + f" -X {method} {url}proof/blobs/{layer} -o /dev/null -w '%{{http_code}}' | grep -Fx 405")
        for path in (
            "proof/index.json", "proof/manifests/latest", "proof/blobs/" + a,
            "clusters/erebonia/blobs/" + layer, "proof/manifests/" + ca,
            "clusters/other/manifests/" + ca,
        ):
            assert_missing(path)
    with subtest("Platform admission and separation from the workload publisher"):
        publisher = k + "--as=system:serviceaccount:flux-system:publish-platform "
        workload = k + "--as=system:serviceaccount:flux-system:nixos "
        machine.succeed(workload + "auth can-i patch deployments -n flux-pilot")
        assert "no" in machine.fail(workload + "auth can-i patch deployments -n default").split()
        issuer = k + "--as=system:serviceaccount:flux-system:publish-issuers "
        for client in (publisher, workload, issuer):
            for action in (
                "patch ocirepositories.source.toolkit.fluxcd.io/nixos -n flux-system",
                "create kustomizations.kustomize.toolkit.fluxcd.io -n flux-system",
                "patch kustomizations.kustomize.toolkit.fluxcd.io/infrastructure -n flux-system",
                "impersonate serviceaccounts/kustomize-controller -n flux-system",
                "impersonate serviceaccounts/install-platform -n flux-platform",
                "create clusterrolebindings.rbac.authorization.k8s.io",
                "get secrets/nixos-oci-tls -n flux-system",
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

    with subtest("Require explicit retention or resumption before retirement"):
        for client, resource, reason in (
            (platform, "helmrelease/multus", "Resume the HelmRelease"),
            (flux, "kustomization/multus", "Resume the Kustomization"),
        ):
            update = client + "patch " + resource + " --field-manager=flux-client-side-apply --type=merge -p "
            delete = client
            if client == platform:
                delete += "--as=system:serviceaccount:flux-system:publish-platform "
            delete += "delete " + resource + " --dry-run=server --wait=false"
            machine.succeed(update + """'{"spec":{"suspend":true}}'""")
            denial = machine.fail(delete + " 2>&1")
            assert reason in denial, denial
            if client == flux:
                machine.succeed(update + """'{"spec":{"deletionPolicy":"Orphan"}}'""", delete)
                machine.succeed(update + """'{"spec":{"deletionPolicy":null}}'""")
            machine.succeed(update + """'{"spec":{"suspend":false}}'""", delete)
        machine.succeed(k + "-n kube-system get configmap/uninstall-proof")
    with subtest("Hold the child on A while only B is served"):
        set_hold(flux, "kustomization/retired", True)
        set_hold(platform, "helmrelease/multus", True)
        # Preserve this field across the parent's SSA.
        patch = flux + f"patch {root} --field-manager=flux-client-side-apply --type=merge -p "
        machine.succeed(
            patch + """'{"spec":{"suspend":true}}'""",
            f"nix-env -p {profile} --set $(readlink -f /run/current-system/specialisation/b)",
            f"{profile}/bin/switch-to-configuration switch",
        )
        cb = digest("bundle")
        assert ca != cb
        with subtest("Hold both finalizers beyond one minute and interrupt the reconciler"):
            assert_blocked(flux, "kustomization/retired", grants)
            assert_blocked(platform, "helmrelease/multus", "sa/install-platform clusterrolebinding/install-platform")
            machine.wait_until_succeeds(
                flux + "get kustomization/infrastructure -o json | jq -e "
                + """'any(.status.conditions[]; .reason == "PruneFailed")'""", timeout=limit,
            )
            machine.succeed(flux + "delete pod -l app=kustomize-controller --wait=false -o name | grep ^pod/")
            time.sleep(65)
            assert_blocked(flux, "kustomization/retired", grants)
            assert_blocked(platform, "helmrelease/multus", "sa/install-platform clusterrolebinding/install-platform")
            machine.succeed(k + "-n kube-system wait --for=delete --timeout=120s configmap/uninstall-proof")
            # Even the controller cannot retarget a terminating release.
            invalid = (
                platform + "patch helmrelease/multus --dry-run=server --type=merge "
                "--as=system:serviceaccount:flux-system:helm-controller "
                """-p '{"spec":{"chartRef":{"name":"unapproved"}}}' 2>&1"""
            )
            denial = machine.fail(invalid)
            assert "Use the platform installer" in denial, denial
            set_hold(platform, "helmrelease/multus", False)
            set_hold(flux, "kustomization/retired", False)
        machine.wait_until_succeeds(
            flux + "get kustomization.kustomize.toolkit.fluxcd.io/infrastructure -o json "
            + f"""| jq -e '.status.lastAppliedRevision | endswith("{cb}")'""", timeout=limit,
        )
        machine.succeed(flux + f"""get {root} -o json | jq -e '.spec.suspend and (.status.lastAppliedRevision | endswith("{ca}"))'""")
        assert_missing("proof/manifests/" + a)
        assert_missing("clusters/erebonia/manifests/" + ca)
        machine.succeed(pilot + "delete pods -l app=proof --wait=true")
        machine.wait_until_succeeds(pilot + "exec deploy/proof -- cat /version | grep -Fx a", timeout=90)
    with subtest("Cold replacement fails until reconciliation advances"):
        machine.succeed(pilot + "scale deploy/proof --replicas=0")
        machine.wait_until_succeeds(pilot + "get pods -l app=proof -o json | jq -e '.items|length==0'", timeout=90)
        evict(a, config, layer, snapshot)
        machine.succeed(pilot + "scale deploy/proof --replicas=1")
        machine.wait_until_succeeds(f"grep -E 'HEAD /v2/proof/manifests/{a} HTTP/.* 404 .*containerd' /var/log/nginx/registry.log", timeout=90)
        machine.wait_until_succeeds(
            pilot + "get pods -l app=proof -o jsonpath='{.items[0].status.containerStatuses[0].state.waiting.reason}' | grep -E 'ErrImagePull|ImagePullBackOff'", timeout=90,
        )
        machine.succeed(patch + """'{"spec":{"suspend":false}}'""")
        b, selected = check("b")
        assert a != b and cb == selected
        config_b, layer_b, snapshot_b = image_digests(b)
        source_layer_b = machine.succeed(
            request("clusters/erebonia/manifests/" + cb)
            + """ | jq -er '.layers | select(length == 1) | .[0]
              | select(.mediaType == "application/vnd.cncf.flux.content.v1.tar+gzip") | .digest'"""
        ).strip()
    with subtest("Cold rollback without Git or CI"):
        machine.succeed(f"nix-env -p {profile} --rollback", f"{profile}/bin/switch-to-configuration switch")
        assert check("a") == (a, ca)
        assert_missing("proof/manifests/" + b)
        assert machine.succeed(pilot + "exec deploy/proof -- cat /data/history").splitlines() == ["a", "a", "b", "a"]
    with subtest("Boot retained B after image eviction and refetch the source"):
        evict(b, config_b, layer_b, snapshot_b)
        # Stop the writer before clearing the log so only post-boot GETs count.
        machine.succeed(f"nix-env -p {profile} --set $(readlink -f /run/current-system/specialisation/b)",
                        f"{profile}/bin/switch-to-configuration boot",
                        "systemctl stop nginx", ": >/var/log/nginx/registry.log", "sync")
        machine.crash()
        machine.start()
        machine.wait_for_unit("nginx.service")
        assert check("b") == (b, cb)
        for path in ("clusters/erebonia/manifests/" + cb, "clusters/erebonia/blobs/" + source_layer_b, "proof/blobs/" + layer_b):
            machine.succeed(f"grep -F 'GET /v2/{path} HTTP/' /var/log/nginx/registry.log | grep -F ' 200 '")
    with subtest("Skip B and roll back during blocked retirement"):
        machine.succeed(f"nix-env -p {profile} --set {generation_a}", f"{profile}/bin/switch-to-configuration switch")
        assert check("a") == (a, ca)
        set_hold(flux, "kustomization/retired", True)
        machine.succeed(f"nix-env -p {profile} --set {generation_c}", f"{profile}/bin/switch-to-configuration switch")
        assert_blocked(flux, "kustomization/retired", grants)
        machine.succeed(f"nix-env -p {profile} --rollback", f"{profile}/bin/switch-to-configuration switch")
        assert digest("bundle") == ca
        set_hold(flux, "kustomization/retired", False)
        assert check("a") == (a, ca)
    with subtest("Reboot during A to C retirement and finish without a second activation"):
        set_hold(flux, "kustomization/retired", True)
        machine.succeed(f"nix-env -p {profile} --set {generation_c}", f"{profile}/bin/switch-to-configuration switch")
        selected_c = digest("bundle")
        assert_blocked(flux, "kustomization/retired", grants)
        machine.succeed("sync")
        machine.crash()
        machine.start()
        machine.wait_for_unit("nginx.service")
        machine.wait_until_succeeds(flux + "get sa/publish-retired", timeout=limit)
        machine.wait_until_succeeds(flux + "rollout status deployment/kustomize-controller --timeout=30s", timeout=limit)
        assert_blocked(flux, "kustomization/retired", grants)
        assert digest("bundle") == selected_c
        set_hold(flux, "kustomization/retired", False)
        image_c, cc = check("c")
        assert image_c == b and cc == selected_c and cc != cb
finally:
    print(machine.execute("tail -50 /var/log/nginx/registry.log; " + flux + "get ocirepository,kustomization -o yaml; " + pilot + "get events; journalctl -u nginx | tail"))
