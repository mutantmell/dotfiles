"""Check the actual privileged inventories against the independently tested declarations."""
import subprocess
import sys
from pathlib import Path

import yaml

tree, bootstrap, approval = map(Path, sys.argv[1:])
infra = tree / "hosts/erebonia/kubernetes/infrastructure"
parent = yaml.safe_load(bootstrap.read_text())
approved = yaml.safe_load(approval.read_text())
ci = yaml.safe_load((infra / "ci-workloads.yaml").read_text())


def identity(item):
    return item["kind"], item["metadata"].get("namespace"), item["metadata"]["name"]


def inventory(items):
    result = {identity(item): item for item in items}
    assert len(items) == len(result)
    return result


def verify(root, name, path, sources, gated):
    assert root["apiVersion"] == "kustomize.toolkit.fluxcd.io/v1"
    assert identity(root) == ("Kustomization", "flux-system", name)
    spec = {
        "sourceRef": {"kind": "GitRepository", "name": "nixos"},
        "path": "./" + str(path.relative_to(tree)),
        "serviceAccountName": "kustomize-controller",
        "interval": "5m",
        "retryInterval": "30s",
        "prune": False,
        "wait": False,
        "deletionPolicy": "Orphan",
    }
    if root is ci:
        spec["postBuild"] = {"substituteFrom": [{"kind": "ConfigMap", "name": "ci-selection"}]}
    assert root["spec"] == spec
    rendered = subprocess.check_output(["kustomize", "build", path], text=True)
    expected = inventory([item for file in sources for item in yaml.safe_load_all((path / file).read_text())])
    for child in gated:
        child_spec = expected[("Kustomization", "flux-system", child)]["spec"]
        child_spec.setdefault("dependsOn", []).append({"name": name})
    actual = inventory(list(yaml.safe_load_all(rendered)))
    assert expected == actual, [key for key in expected.keys() | actual.keys() if expected.get(key) != actual.get(key)]
    return actual


platform = verify(parent, "infrastructure", infra, **approved["infrastructure"])
workers = verify(ci, "ci-workloads", infra / "ci", **approved["ci-workloads"])
assert not platform.keys() & workers.keys()

# The privileged parents own authorization and child roots exclusively.
# No publisher can update the parent or its host-provided selection.
for (kind, namespace, name), obj in (platform | workers).items():
    if kind in ("ClusterRole", "Role"):
        for rule in obj["rules"]:
            assert not set(rule["resources"]) & {"kustomizations", "gitrepositories", "secrets", "*"}
            assert not set(rule["verbs"]) & {"impersonate", "*"}
    if kind == "Kustomization" and name != "ci-workloads":
        assert obj["spec"]["serviceAccountName"].startswith("publish-")
        if name in ("woodpecker-agent", "woodpecker-worker", "build-policies"):
            account = obj["spec"]["serviceAccountName"]
            rule, = workers[("Role", "flux-system", account)]["rules"]
            assert rule == {"apiGroups": [""], "resources": ["configmaps"],
                            "verbs": ["get"], "resourceNames": ["${ciSource}"]}
