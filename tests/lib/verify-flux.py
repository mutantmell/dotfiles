"""Reject stale and failed rollouts, including a still-Ready previous release."""
import json
import runpy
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
chart = {"spec": {"valuesContent": json.dumps(values)}}
history = [{"version": "9", "status": "superseded"}, {"version": "10", "status": "deployed"}]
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
snapshot = [path, {"spec": spec}, [chart, history, instance, {"items": items}], source, {"items": children},
            {"items": [resource("multus", "HelmRelease", {})]}]
assert "revision 10" in app["verify"](snapshot, path, release, roots, {"multus"})
for *keys, value in [
    (0, "other"),
    (2, 0, "spec", "valuesContent", json.dumps({**values, "nixBootstrap": {}})),
    (2, 1, 1, "status", "failed"),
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
