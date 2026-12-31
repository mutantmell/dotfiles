"""Exercise the preview with inventories from the actual proposed trees."""
import runpy
import sys
from copy import deepcopy
from unittest.mock import patch

script = runpy.run_path(sys.argv[1])
inventory = script["inventory"]
infra = script["scripts"].parent / "hosts/erebonia/kubernetes/infrastructure"
proposed = {"infrastructure": dict(inventory(infra)), "ci-workloads": dict(inventory(infra / "ci"))}
revision = "sha256:abc"
status = {"observedGeneration": 1, "conditions": [{"type": "Ready", "status": "True"}]}
source = {"metadata": {"generation": 1}, "spec": {"ref": {"digest": revision}},
          "status": {**status, "artifact": {"revision": revision}}}
live = {}
releases = {}
for name, objects in proposed.items():
    live[name] = {
        "metadata": {"generation": 1},
        "spec": {"prune": True, "sourceRef": {"kind": "OCIRepository", "name": "nixos"}},
        "status": {**status, "lastAppliedRevision": revision,
                   "inventory": {"entries": [{"id": key} for key in objects]}},
    }
    for obj in objects.values():
        if obj["kind"] != "Kustomization" or obj["metadata"]["name"] in proposed:
            continue
        child = deepcopy(obj)
        live[child["metadata"]["name"]] = child
        entries = []
        for key, item in inventory(script["scripts"].parent / child["spec"]["path"]):
            if child["spec"].get("targetNamespace"):
                key = child["spec"]["targetNamespace"] + "_" + key.split("_", 1)[1]
            entries.append({"id": key})
            if item["kind"] == "HelmRelease":
                releases[item["metadata"]["name"]] = item
        child["status"] = {"inventory": {"entries": entries}}


def check():
    return script["check"](live, proposed, source, releases)


errors = check()
assert not errors, errors
for section, field, value in [
    ("spec", "prune", False), ("spec", "suspend", True),
    ("status", "observedGeneration", 0), ("status", "conditions", []),
    ("status", "lastAppliedRevision", "old"),
]:
    parent = live["ci-workloads"]
    original = deepcopy(parent[section])
    parent[section][field] = value
    assert check(), field
    parent[section] = original
source["spec"]["ref"]["digest"] = "new"
assert check()
source["spec"]["ref"]["digest"] = revision
releases["kyverno"]["spec"]["suspend"] = True
assert check()
releases["kyverno"]["spec"]["suspend"] = False

admin = proposed["infrastructure"]
role = admin["flux-system_publish-ci-chart_rbac.authorization.k8s.io_Role"]
rule = next(rule for rule in role["rules"] if "helmcharts" in rule["resources"])
current_chart = releases["kyverno"]["spec"]["chartRef"]["name"]
rule["resourceNames"] = ["kyverno-next"]
assert any(current_chart in error for error in check())
rule["resourceNames"].append(current_chart)
assert not check()

child = "flux-system_runtimeclasses_kustomize.toolkit.fluxcd.io_Kustomization"
del admin[child]
assert not check()
live["runtimeclasses"]["spec"]["suspend"] = True
assert check()
live["runtimeclasses"]["spec"]["suspend"] = False
del admin["_publish-runtimeclasses_rbac.authorization.k8s.io_ClusterRoleBinding"]
assert check()
del admin["flux-system_publish-runtimeclasses__ServiceAccount"]
del admin["_publish-runtimeclasses_rbac.authorization.k8s.io_ClusterRole"]
assert not check()
guard = "_protect-flux-registrations_admissionregistration.k8s.io_ValidatingAdmissionPolicyBinding"
entries = live["infrastructure"]["status"]["inventory"]["entries"]
entries.remove({"id": guard})
assert check()
entries.append({"id": guard})
policy = admin.pop(guard)
assert check()
admin[guard] = policy
entries.remove({"id": child})
live["runtimeclasses"]["metadata"]["deletionTimestamp"] = "pending"
assert check()
live["runtimeclasses"]["metadata"] = {"labels": {"kustomize.toolkit.fluxcd.io/name": "infrastructure"}}
assert check()
del live["runtimeclasses"]
assert not check()
del live["woodpecker-worker"]
assert check()

with patch("subprocess.run") as run:
    for code, message, denied in [(0, "", False), (1, "access denied", False), (1, "guard denied request", True)]:
        run.return_value.returncode = code
        run.return_value.stderr = message
        errors = script["probe"](["kubectl"], "flux-system", "sa/test", "guard")
        assert (not errors) == denied
        assert run.call_args.args[0][-2:] == ["--dry-run=server", "--wait=false"]
