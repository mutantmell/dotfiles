def migrate(machine, refs: dict, candidate: dict, healthy, restart_and_repair) -> None:
    import json
    from datetime import timedelta

    k = "k3s kubectl -n flux-system "
    server = "/var/lib/rancher/k3s/server"
    manifest = server + "/manifests/flux-operator.yaml"
    crd = "crd/gitrepositories.source.toolkit.fluxcd.io"
    old = refs.copy()
    timeout = timedelta(minutes=5)

    def get(key: str) -> dict:
        return json.loads(machine.succeed(k + f"get {key} -o json"))

    def stored(version: str) -> None:
        row = machine.succeed(
            f"sqlite3 -readonly {server}/db/state.db \"SELECT CAST(value AS TEXT) FROM kine "
            "WHERE name LIKE '%/flux-system/probe' ORDER BY id DESC LIMIT 1;\""
        )
        print("Kine", row)
        obj = json.loads(row)
        assert obj["apiVersion"] == "source.toolkit.fluxcd.io/" + version
        assert obj["metadata"]["uid"] == probe["metadata"]["uid"]
        assert obj["spec"] == probe["spec"]

    def check(version: str) -> None:
        assert healthy() == uid
        assert get("fluxinstance/flux")["spec"]["distribution"]["version"] == version
        obj = get(crd)
        assert obj["metadata"]["uid"] == crd_uid
        assert obj["status"]["storedVersions"] == ["v1"]
        if version == "2.8.8":
            assert [v["name"] for v in obj["spec"]["versions"]] == ["v1"]
        stored("v1")

    uid = healthy()
    crd_uid = get(crd)["metadata"]["uid"]
    # Fixture only. Seed a legacy object via the last dual-serving Flux release.
    machine.succeed(k + "scale deployment/flux-operator --replicas=0")
    machine.succeed(k + "rollout status deployment/flux-operator --timeout=90s")

    def store_as(version: str) -> None:
        versions = get(crd)["spec"]["versions"]
        assert {v["name"] for v in versions if v["served"]} == {"v1", "v1beta2"}
        ops = [{"op":"replace", "path":f"/spec/versions/{i}/storage", "value":v["name"] == version}
               for i,v in enumerate(versions)]
        machine.succeed(k + f"patch {crd} --type=json -p '{json.dumps(ops)}'")

    store_as("v1beta2")
    machine.succeed(k + """create -f - <<'EOF'
apiVersion: source.toolkit.fluxcd.io/v1beta2
kind: GitRepository
metadata:
  name: probe
spec:
  suspend: true
  url: https://offline.invalid/repo
  interval: 1h
EOF""")
    machine.wait_until_succeeds(k + "get gitrepository/probe -o jsonpath='{.metadata.finalizers}' | grep flux")
    probe = get("gitrepository/probe")
    store_as("v1")
    assert set(get(crd)["status"]["storedVersions"]) == {"v1", "v1beta2"}
    stored("v1beta2")
    machine.succeed(k + "scale deployment/flux-operator --replicas=1")
    machine.succeed(k + "annotate fluxinstance flux reconcile.fluxcd.io/requestedAt=$(date +%s) --overwrite")
    machine.wait_until_succeeds(k + f"get {crd} -o jsonpath='{{.status.storedVersions}}' | grep -Fx '[\"v1\"]'", timeout=timeout)
    check("2.7.5")
    machine.succeed(k + "annotate fluxinstance flux reconcile.fluxcd.io/requestedAt-")

    machine.succeed(f"systemctl stop k3s && cd {server} && cp -a db /root/checkpoint && cp -L token /root/token && "
                    f"cp -a {manifest} /root/original.yaml && ln -sfn /etc/candidate.yaml {manifest} && systemctl start k3s")
    refs.update(candidate)
    machine.wait_until_succeeds(k + "get fluxinstance flux -o jsonpath='{.status.lastAppliedRevision}' | grep 2.8.8", timeout=timeout)
    check("2.8.8")
    restart_and_repair()
    check("2.8.8")

    machine.succeed(f"systemctl stop k3s && cd {server} && cmp token /root/token && "
                    f"mv db /root/new-db && mv /root/checkpoint db && mv -f /root/original.yaml {manifest}")
    machine.shutdown()
    machine.start()
    refs.update(old)
    machine.wait_until_succeeds("k3s crictl ps --name manager -q | grep .")
    machine.wait_until_succeeds(k + "rollout restart deployment/source-controller")
    check("2.7.5")
