"""Exercise health checks independently of any host's Kubernetes inventory."""
import json
import runpy
import sys
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch

probe = runpy.run_path(sys.argv[1])
check = probe["check"]
result = probe["result"]
digest = "sha256:" + "a" * 64
source = {"ref": {"digest": digest}, "url": "oci://example.invalid/test"}
Path("source.json").write_text(json.dumps({"spec": source}))
target = {
    "graceSeconds": 30, "convergenceSeconds": 90, "source": "source.json",
    "distribution": "2.0.0", "chart": {"version": "1.0.0", "hash": "test"},
    "image": "example.invalid/operator:v1",
}
ready = [{"type": "Ready", "status": "True", "observedGeneration": 2}]


def resource(kind, spec, **status):
    return {"kind": kind, "spec": spec, "metadata": {"generation": 2}, "status": {"conditions": ready, **status}}


deployment = resource("Deployment", {
    "template": {"spec": {"containers": [{"name": "manager", "image": target["image"]}]}}, "replicas": 1,
}, observedGeneration=2, availableReplicas=1, updatedReplicas=1, replicas=1)
deployment["metadata"]["labels"] = {"helm.sh/chart": "flux-operator-1.0.0"}
objects = {item["kind"]: item for item in [
    resource("HelmChart", {"valuesContent": json.dumps({"nixBootstrap": target["chart"]})}),
    resource("Job", {}, conditions=[{"type": "Complete", "status": "True"}]),
    deployment,
    resource("FluxInstance", {}, lastAppliedRevision="v2.0.0@" + digest),
    resource("OCIRepository", source, artifact={"revision": digest}),
    resource("Kustomization", {"sourceRef": {"kind": "OCIRepository", "name": "nixos"}}, lastAppliedRevision=digest),
]}
# A check reads only the bootstrap objects, even if workloads are failing.
# Standalone installations also omit the trusted OCI source and root.
for use_oci in (False, True):
    names = ["deployment/flux-operator", "fluxinstance/flux"]
    kinds = ["Deployment", "FluxInstance"]
    if use_oci:
        names.extend(["ocirepository/nixos", "kustomization.kustomize.toolkit.fluxcd.io/infrastructure"])
        kinds.extend(["OCIRepository", "Kustomization"])
    responses = [
        json.dumps({"items": [objects["HelmChart"], objects["Job"]]}),
        json.dumps({"items": [objects[kind] for kind in kinds]}),
    ]
    with patch("subprocess.check_output", side_effect=responses) as query:
        assert probe["sample"](target if use_oci else {**target, "source": None}) is None
        commands = [call.args[0] for call in query.call_args_list]
        assert [cmd[cmd.index("-n") + 1:cmd.index("--ignore-not-found")] for cmd in commands] == [
            ["kube-system", "get", "helmchart.helm.cattle.io/flux-operator", "job/helm-install-flux-operator"],
            ["flux-system", "get", *names],
        ]

for delay, *keys, value in [
    (0, "Job", "status", "conditions", [{"type": "Failed", "status": "True"}]),
    (0, "HelmChart", "status", "conditions", [{"type": "Failed", "status": "True"}]),
    (0, "FluxInstance", "status", "conditions", [{"type": "Stalled", "status": "True"}]),
    (30, "Deployment", "status", "availableReplicas", 0),
    (90, "FluxInstance", "metadata", "generation", 3),
    (90, "Deployment", "metadata", "labels", "helm.sh/chart", "flux-operator-0.0.1"),
    (90, "Job", "status", "conditions", []),
    (90, "FluxInstance", "status", "lastAppliedRevision", "v1.0.0"),
    (90, "OCIRepository", "status", "artifact", "revision", "stale"),
    (90, "Kustomization", "status", "lastAppliedRevision", "stale"),
    (90, "Kustomization", "metadata", "generation", 3),
]:
    changed = deepcopy(objects)
    obj = changed
    for key in keys[:-1]:
        obj = obj[key]
    obj[keys[-1]] = value
    assert check(target, changed)[0] == delay, keys

del objects["OCIRepository"], objects["Kustomization"]
pending = check(target, objects)
assert check({**target, "source": None}, objects) is None
marker = Path("deadline")
assert result(pending, marker, 1) == 0
assert result(pending, marker, 90) == 0
assert result(pending, marker, 91) == 1
assert result((30, "API unavailable"), marker, 92) == 1
assert result(None, marker, 93) == 0 and not marker.exists()
assert result((0, "Stalled"), marker, 94) == 1
