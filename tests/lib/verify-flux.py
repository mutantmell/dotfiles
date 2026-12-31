"""Reject stale and failed rollouts, including a still-Ready previous release."""
import base64
import gzip
import json
import runpy
import subprocess
import sys
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, sys.argv[1])
app = runpy.run_path(sys.argv[1] + "/verify-flux.py")
pins = sys.argv[2]
release = json.loads(Path(pins).read_text())["current"]
path = "/nix/store/expected"
digest = "sha256:" + "a" * 64
spec = {"ref": {"digest": digest}, "url": "oci://example.invalid/cluster"}
status = {"conditions": [{"type": "Ready", "status": "True", "observedGeneration": 2}]}


def resource(name, kind, spec, **extra):
    return {"kind": kind, "spec": spec, "metadata": {"name": name, "generation": 2}, "status": {**status, **extra}}


instance = resource("flux", "FluxInstance", {"distribution": {"version": release["distribution"]},
                                            "components": list(release["controllerDigests"])},
                    lastAppliedRevision="v" + release["distribution"] + "@" + digest)
operator = "ghcr.io/controlplaneio-fluxcd/flux-operator"
image = {"repository": operator, "tag": "v1@" + release["operator"]["digest"]}
values = {"nixBootstrap": release["chart"], "image": image}
chart = resource("flux-operator", "HelmChart", {"valuesContent": json.dumps(values)})
job = resource("helm-install-flux-operator", "Job", {}, conditions=[{"type": "Complete", "status": "True"}])
latest = {"version": 10, "status": "deployed", "chart": release["chart"]["version"],
          "bootstrap": release["chart"], "image": image}


def helm_secret(version, state):
    record = {
        "version": version, "info": {"status": state}, "chart": {"metadata": {"version": latest["chart"]}},
        "config": {**values, "password": "sentinel", "image": {**image, "extra": "sentinel"}},
        "manifest": "sentinel",
    }
    archive = gzip.compress(json.dumps(record).encode())
    return {"metadata": {"labels": {"version": str(version)}},
            "data": {"release": base64.b64encode(base64.b64encode(archive)).decode()}}


# Exercise the host-side query with the latest release first and the largest
# lexicographic version last. Only public identity fields may cross SSH.
history = {"items": [helm_secret(10, "deployed"), helm_secret(9, "superseded")]}
Path("history.json").write_text(json.dumps(history))
shell = """
k3s() {
    case "$*" in
        *" get secret "*) cat history.json ;;
        *) echo '{}' ;;
    esac
}
"""
query_result = subprocess.run(["bash", "-se"], input=shell + app["OPERATOR_QUERY"],
                              check=True, text=True, capture_output=True)
assert json.loads(query_result.stdout)[1] == latest
assert "sentinel" not in query_result.stdout + query_result.stderr
items = []
refs = {name: f"ghcr.io/fluxcd/{name}@{pin}" for name, pin in release["controllerDigests"].items()}
refs["flux-operator"] = operator + "@" + release["operator"]["digest"]
for name, ref in refs.items():
    labels = {"app": name}
    deployment = resource(name, "Deployment", {"replicas": 1, "selector": {"matchLabels": labels}},
                          observedGeneration=2, replicas=1, readyReplicas=1, updatedReplicas=1, availableReplicas=1)
    deployment["metadata"]["labels"] = {"helm.sh/chart": "flux-operator-" + release["chart"]["version"]}
    pod = resource(name, "Pod", {}, containerStatuses=[{"name": "manager", "ready": True, "imageID": ref}])
    pod["metadata"]["labels"] = labels
    items.extend([deployment, pod])
source = resource("nixos", "OCIRepository", spec.copy(), artifact={"revision": digest})
roots = {"infrastructure", "child"}
children = [resource(name, "Kustomization", {"sourceRef": {"kind": "OCIRepository", "name": "nixos"}},
                     lastAppliedRevision=digest) for name in roots]
snapshot = [path, {"spec": spec}, [chart, latest, instance, {"items": items}, job], source, {"items": children},
            {"items": [resource("multus", "HelmRelease", {})]}]
assert "revision 10" in app["verify"](snapshot, path, release, roots, {"multus"})
for *keys, value in [
    (0, "other"),
    (2, 0, "spec", "valuesContent", json.dumps({**values, "nixBootstrap": {}})),
    (2, 0, "status", "conditions", [{"type": "Failed", "status": "True"}]),
    (2, 1, "status", "failed"),
    (2, 1, "status", "pending-upgrade"),
    (2, 1, "bootstrap", {**release["chart"], "hash": "prior-hash"}),
    (2, 1, "chart", "0.0.0"),
    (2, 1, "image", {**image, "tag": "old"}),
    (2, 4, "status", "conditions", []),
    (2, 4, "status", "conditions", [{"type": "Failed", "status": "True"}]),
    (2, 4, "metadata", "deletionTimestamp", "now"),
    (2, 2, "metadata", "generation", 3),
    (2, 2, "status", "lastAppliedRevision", "v0.1.0"),
    (2, 3, "items", 0, "status", "updatedReplicas", 0),
    (2, 3, "items", 1, "status", "containerStatuses", 0, "imageID", "old"),
    (3, "status", "artifact", "revision", "other"),
    (4, "items", []),
    (4, "items", 0, "spec", "suspend", True),
    (4, "items", 1, "status", "lastAppliedRevision", "other"),
    (5, "items", []),
    (5, "items", 0, "spec", "suspend", True),
]:
    changed = deepcopy(snapshot)
    node = changed
    for key in keys[:-1]:
        node = node[key]
    node[keys[-1]] = value
    try:
        app["verify"](changed, path, release, roots, {"multus"})
    except ValueError:
        continue
    raise AssertionError(keys)

Path("children").mkdir()
Path("children/roots").write_text("child\n")
Path("children/releases").write_text("multus\n")
for target, login, command in [
    ("erebonia.internal", "root@erebonia.internal", "bash -se"),
    ("admin@host", "admin@host", "sudo -n bash -se"),
]:
    with patch.object(sys, "argv", ["verify-flux", path, pins, "children", target]), \
         patch("subprocess.check_output", return_value=json.dumps(snapshot)) as query:
        app["main"]()
        assert query.call_args.args[0] == ["ssh", "-T", "-o", "ForwardAgent=no", "-o", "ConnectTimeout=10",
                                           "--", login, command]
        assert "k3s kubectl" in query.call_args.kwargs["input"]
