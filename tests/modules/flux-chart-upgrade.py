def rehearse(machine, healthy, restart_and_repair, previous: str, current: str) -> None:
    import json
    from datetime import timedelta

    server = "/var/lib/rancher/k3s/server"
    manifest = server + "/manifests/flux-operator.yaml"
    archive = server + "/static/charts/flux-operator.tgz"
    flux = "k3s kubectl -n flux-system "
    helm = "helm --kubeconfig /etc/rancher/k3s/k3s.yaml -n flux-system "
    system = "k3s kubectl -n kube-system "
    job = "job/helm-install-flux-operator"
    history = helm + "history flux-operator -o json"
    assert previous != current

    def get(resource: str) -> dict:
        return json.loads(machine.succeed(flux + "get " + resource + " -o json"))

    def chart_values() -> dict:
        return json.loads(machine.succeed(system + "get helmchart flux-operator -o jsonpath='{.spec.valuesContent}'"))

    def inventory() -> dict:
        crds = {
            c["metadata"]["name"]: c["metadata"]["uid"]
            for c in get("crds")["items"]
            if c["metadata"]["name"].endswith((".toolkit.fluxcd.io", ".fluxcd.controlplane.io"))
        }
        assert "fluxinstances.fluxcd.controlplane.io" in crds
        assert "gitrepositories.source.toolkit.fluxcd.io" in crds
        chart = json.loads(machine.succeed(system + "get helmchart flux-operator -o json"))
        assert chart["spec"]["failurePolicy"] == "abort"
        crds["helmchart"] = (chart["metadata"]["uid"], chart["spec"]["chart"])
        for resource in ("fluxinstance/flux", "gitrepository/probe"):
            obj = get(resource)
            crds[resource] = (obj["metadata"]["uid"], obj["spec"])
        return crds

    def revision(number: int | None, version: str, status: str) -> None:
        if number is not None:
            selector = f"owner=helm,name=flux-operator,version={number},status={status}"
            machine.wait_until_succeeds(
                flux + f"get secrets -l {selector} -o name | grep flux-operator", timeout=timedelta(minutes=5)
            )
        releases = json.loads(machine.succeed(history))
        latest = releases[-1]
        print(latest)
        if number is None:
            # Klipper can skip reapplying if the manual rollback changed the expected revision.
            rollback = releases[3]
            print(rollback)
            assert int(rollback["revision"]) == 4 and int(rollback["rollback_revision"]) == 2
            assert int(latest["revision"]) >= 4
            assert chart_values() == good_values
        else:
            assert int(latest["revision"]) == number
        assert latest["status"] == status
        assert latest["chart"] == "flux-operator-" + version
        if status == "failed":
            assert "InvalidStrategy" in latest["description"]
        else:
            healthy()
            labels = get("deployment/flux-operator")["spec"]["template"]["metadata"]["labels"]
            assert labels["helm.sh/chart"] == latest["chart"]
        assert inventory() == before

    machine.succeed(
        flux + """create -f - <<'EOF'
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: probe
spec:
  suspend: true
  url: https://offline.invalid/repo
  interval: 1h
EOF"""
    )
    before = inventory()
    revision(1, previous, "deployed")
    machine.succeed(f"ln -sfn /etc/upgrade/current.tgz {archive} && ln -sfn /etc/upgrade/current.yaml {manifest}")
    revision(2, current, "deployed")
    good_values = chart_values()
    machine.succeed(f"ln -sfn /etc/upgrade/broken.yaml {manifest}")
    revision(3, current, "failed")
    # Restoring the manifest alone cannot unblock a failed release under abort.
    job_uid = system + f"get {job} -o jsonpath='{{.metadata.uid}}'"
    failed_job = machine.succeed(job_uid)
    machine.succeed(f"ln -sfn /etc/upgrade/current.yaml {manifest}")
    machine.wait_until_succeeds(f'uid=$({job_uid}) && test "$uid" != "{failed_job}"')
    machine.wait_until_succeeds(system + f"logs {job} | grep 'waiting for operator intervention'")
    assert chart_values() == good_values
    machine.succeed(helm + "rollback flux-operator 2")
    machine.wait_until_succeeds(system + f"wait --for=condition=Complete {job} --timeout=10s")
    revision(None, current, "deployed")
    restart_and_repair()
    revision(None, current, "deployed")
