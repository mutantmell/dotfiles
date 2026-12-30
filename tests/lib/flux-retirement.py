"""Exercise the operator check against the same rendered administrative trees."""
import runpy
import sys
from pathlib import Path

script = runpy.run_path(sys.argv[1])
inventory, check = script["inventory"], script["check"]
infra = Path("workstation/hosts/erebonia/kubernetes/infrastructure")
proposed = {"infrastructure": set(inventory(infra)), "ci-workloads": set(inventory(infra / "ci"))}
live = {
    name: {"metadata": {}, "status": {"inventory": {"entries": [{"id": key} for key in entries]}}}
    for name, entries in proposed.items()
}
child = "flux-system_runtimeclasses_kustomize.toolkit.fluxcd.io_Kustomization"
grant = "_publish-runtimeclasses_rbac.authorization.k8s.io_ClusterRoleBinding"
assert {child, grant} <= proposed["infrastructure"]
assert not check(live, proposed)
assert check({}, proposed)
live["runtimeclasses"] = {"metadata": {}, "spec": {"prune": True}}
proposed["infrastructure"].remove(child)
assert not check(live, proposed)
live["runtimeclasses"]["spec"]["suspend"] = True
assert check(live, proposed)
live["runtimeclasses"]["spec"]["suspend"] = False
proposed["infrastructure"].remove(grant)
assert check(live, proposed)
live["infrastructure"]["status"]["inventory"]["entries"].remove({"id": child})
live["runtimeclasses"]["metadata"]["deletionTimestamp"] = "pending"
assert check(live, proposed)
live["runtimeclasses"]["metadata"] = {"labels": {"kustomize.toolkit.fluxcd.io/name": "infrastructure"}}
assert check(live, proposed)
del live["runtimeclasses"]
assert not check(live, proposed)
ci = "flux-system_woodpecker-worker_kustomize.toolkit.fluxcd.io_Kustomization"
proposed["ci-workloads"].remove(ci)
assert check(live, proposed)
