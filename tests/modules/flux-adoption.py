import json
from datetime import timedelta


def rehearse(machine, subtest, refs: dict[str, str]) -> None:
    flux = "k3s kubectl -n flux-system "
    system = "k3s kubectl -n kube-system "
    server = "/var/lib/rancher/k3s/server"
    legacy = server + "/manifests/flux2.yaml"
    pilot = server + "/manifests/flux-operator.yaml"
    archive = server + "/static/charts/flux-operator.tgz"
    reflector = "image-reflector-controller"
    operator = "flux-operator"
    chart = "helmchart.helm.cattle.io/flux2"
    timeout = timedelta(minutes=5)

    def wait(cmd: str) -> None:
        machine.wait_until_succeeds(cmd, timeout=timeout)

    def get(resource: str) -> dict:
        return json.loads(machine.succeed(flux + "get " + resource + " -o json"))

    def healthy(owner: str) -> None:
        wait(system + f"wait --for=condition=Complete job/helm-install-{owner} --timeout=10s")
        if owner == operator:
            wait(flux + "wait --for=condition=Ready fluxinstance/flux --timeout=10s")
        expected = set(refs) - ({reflector} if owner == operator else {operator})
        for name in sorted(expected):
            wait(flux + f"rollout status deployment/{name} --timeout=10s")
        deployments = get("deployments")["items"]
        assert {d["metadata"]["name"] for d in deployments} == expected
        pods = get("pods")["items"]
        for deployment in deployments:
            name = deployment["metadata"]["name"]
            labels = deployment["spec"]["selector"]["matchLabels"]
            ids = [
                c["imageID"]
                for p in pods
                if labels.items() <= p["metadata"]["labels"].items()
                and not p["metadata"].get("deletionTimestamp")
                for c in p["status"].get("containerStatuses", [])
                if c["name"] == "manager" and c["ready"]
            ]
            assert ids == [refs[name]], (name, ids)

    def crds() -> dict:
        return {
            item["metadata"]["name"]: item["metadata"]
            for item in get("crds")["items"]
            if item["metadata"]["name"].endswith(".toolkit.fluxcd.io")
        }

    def inventory() -> dict:
        result = {name: meta["uid"] for name, meta in crds().items()}
        for kind in ("gitrepositories.source", "imagerepositories.image", "imagepolicies.image"):
            obj = get(kind + ".toolkit.fluxcd.io/probe")
            result[kind] = (obj["metadata"]["uid"], obj["spec"])
        return result

    machine.start()
    try:
        with subtest("Erebonia community release with reflector"):
            healthy("flux2")
            assert len(crds()) == 13
            for group, kind, spec in [
                ("source", "GitRepository", {"url": "https://offline.invalid/repo", "interval": "1h"}),
                ("image", "ImageRepository", {"image": "offline.invalid/example", "interval": "1h"}),
                (
                    "image",
                    "ImagePolicy",
                    {"imageRepositoryRef": {"name": "probe"}, "policy": {"semver": {"range": "1.x"}}},
                ),
            ]:
                obj = {
                    "apiVersion": group + ".toolkit.fluxcd.io/v1",
                    "kind": kind,
                    "metadata": {"name": "probe"},
                    "spec": dict(suspend=True, **spec),
                }
                machine.succeed(flux + "create -f - <<'EOF'\n" + json.dumps(obj) + "\nEOF")
            before = inventory()
            machine.succeed(
                f"systemctl stop k3s && cd {server} && test -s db/state.db && "
                "cp -a db /root/original-db && cp -L token /root/original-token && "
                f"cp -a {legacy} /root/flux2.yaml && systemctl start k3s"
            )
            healthy("flux2")

        with subtest("Record keep in the release before uninstall"):
            machine.succeed(f"ln -sfn /etc/pilot/keep.yaml {legacy}")
            wait(flux + "get secret -l owner=helm,name=flux2,status=deployed,version=2 -o name | grep flux2")
            assert inventory() == before
            assert all(m["annotations"].get("helm.sh/resource-policy") == "keep" for m in crds().values())

        with subtest("Retire community chart before staging Operator"):
            machine.succeed(f"unlink {legacy}")
            machine.succeed(system + f"delete {chart} --timeout=180s")
            wait(f'out=$({flux}get deployments,pods -o name) && test -z "$out"')
            assert not get("deployments")["items"]
            assert not machine.succeed(flux + "get secrets -l owner=helm,name=flux2 -o name").strip()
            assert not get("clusterrole,clusterrolebinding -l app.kubernetes.io/part-of=flux")["items"]
            assert not machine.succeed(
                flux + "get clusterrolebinding cluster-reconciler crd-controller --ignore-not-found -o name"
            ).strip()
            assert inventory() == before
            machine.succeed(
                f"ln -s /etc/pilot/flux-operator.tgz {archive} && ln -s /etc/pilot/operator.yaml {pilot}"
            )
            healthy(operator)
            assert inventory() == before
            assert not machine.succeed(system + f"get {chart} --ignore-not-found -o name").strip()
            # Upstream Flux bundles may grant permissions to optional components
            # even when they have no ServiceAccount. Surface these dormant grants.
            assert not machine.succeed(flux + f"get sa {reflector} --ignore-not-found -o name").strip()
            for binding in get("clusterrolebinding,rolebinding")["items"]:
                if any(s["name"] == reflector for s in binding.get("subjects", [])):
                    print("Dormant reflector grant", binding["metadata"]["name"], binding["roleRef"])

        with subtest("Restore stopped SQLite and return to original boot configuration"):
            machine.succeed(
                f"systemctl stop k3s && cd {server} && cmp token /root/original-token && "
                f"mv db /root/pilot-db && mv /root/original-db db && unlink {archive} && "
                f"unlink {pilot} && mv /root/flux2.yaml {legacy}"
            )
            machine.shutdown()
            machine.start()
            # Restored Ready fields alone do not show that the kubelet has recovered.
            wait("k3s crictl ps --name manager -q | grep .")
            wait(flux + "rollout restart deployment/image-reflector-controller")
            healthy("flux2")
            machine.succeed(f"cmp {server}/token /root/original-token")
            assert inventory() == before
            assert not machine.succeed(flux + "get secrets -l owner=helm,name=flux-operator -o name").strip()
    finally:
        print(
            machine.execute(
                "k3s kubectl get pods,helmcharts.helm.cattle.io -A; k3s kubectl get events -A | tail -25"
            )
        )
