"""Check the production CI inventories, including the worker omitted by the agent VM."""
import json
import re
import subprocess
import sys
from pathlib import Path

import yaml

tree = Path(sys.argv[1])
infra = tree / "hosts/erebonia/kubernetes/infrastructure"
addresses = json.loads(sys.argv[2])
namespaces = set()
inventory = {}
secrets = {
    "woodpecker-agent": ("woodpecker-system", "woodpecker-agent-secret", "WOODPECKER_AGENT_SECRET"),
    "woodpecker-worker": ("woodpecker-ci-workers", "woodpecker-ci-worker-secret", "agent.env"),
}
for name, filename, dependencies in [
    ("kyverno-chart", "ci.yaml", []),
    ("kyverno", "kyverno-root.yaml", ["kyverno-chart"]),
    ("build-policies", "build-policies-root.yaml", ["kyverno"]),
    ("woodpecker-agent", "woodpecker-agent-root.yaml", ["build-policies"]),
    ("woodpecker-worker", "woodpecker-worker-root.yaml", ["woodpecker-agent", "kubevirt"]),
]:
    if not name.startswith("kyverno"):
        filename = "ci/" + filename
    *boundary, root = yaml.safe_load_all((infra / filename).read_text())
    spec = root["spec"]
    assert root["metadata"] == {"name": name, "namespace": "flux-system"}
    assert spec["wait"] and not spec["prune"]
    assert [item["name"] for item in spec.get("dependsOn", [])] == dependencies
    source = "nixos" if name.startswith("kyverno") else "${ciSource}"
    assert spec["sourceRef"] == {"kind": "GitRepository", "name": source}
    assert spec["path"] == "./hosts/erebonia/kubernetes/workloads/" + name
    if source != "nixos":
        assert spec["postBuild"] == {"substituteFrom": [{"kind": "ConfigMap", "name": source}]}
    for item in boundary:
        if item["kind"] == "Namespace":
            namespaces.add(item["metadata"]["name"])
        for rule in item.get("rules", []):
            assert not (set(rule["resources"]) & {"*", "gitrepositories", "kustomizations"})
            assert not (set(rule["verbs"]) & {"*", "delete", "impersonate"})
            if rule.get("resourceNames") is None:
                assert rule["verbs"] == ["list"] and rule["resources"] in (["replicasets"], ["pods"])
    docs = subprocess.check_output(["kustomize", "build", tree / spec["path"]], stderr=subprocess.PIPE)
    payloads = []
    for item in yaml.safe_load_all(docs):
        key = item["kind"], item["metadata"]["name"]
        assert key not in inventory
        if item["kind"] == "Secret":
            assert item["type"] == "Opaque" and "data" not in item
            assert item["metadata"]["annotations"]["kustomize.toolkit.fluxcd.io/substitute"] == "disabled"
            field, = item["stringData"]
            payloads.append((item["metadata"]["namespace"], key[1], field))
        inventory[key] = item
    assert payloads == ([secrets[name]] if name in secrets else [])
    if name in secrets:
        assert spec["serviceAccountName"] == "publish-" + name
        assert spec["decryption"] == {"provider": "sops", "secretRef": {"name": "sops-age"}}
    else:
        assert "decryption" not in spec

assert namespaces == {"woodpecker-builds", "woodpecker-system", "woodpecker-ci-workers"}
chart = inventory["HelmChart", "kyverno-3-8-1"]["spec"]
assert chart["version"] == "3.8.1" and chart["chart"] == "kyverno"
release = inventory["HelmRelease", "kyverno"]["spec"]
assert release["targetNamespace"] == release["storageNamespace"] == release["releaseName"] == "kyverno"
assert release["chartRef"] == {"kind": "HelmChart", "namespace": "flux-system", "name": "kyverno-3-8-1"}
assert release["serviceAccountName"] == "install-platform"
for name in ("container", "initContainer"):
    assert re.fullmatch(r"v1\.18\.1@sha256:[0-9a-f]{64}", release["values"]["admissionController"][name]["image"]["tag"])

deployment = inventory["Deployment", "woodpecker-agent"]["spec"]
assert deployment["replicas"] == 1 and deployment["strategy"] == {"type": "Recreate"}
agent, = deployment["template"]["spec"]["containers"]
assert agent["image"] == "${agent}" and agent["imagePullPolicy"] == "Never"
assert [v["value"] for v in agent["env"] if v["name"] == "WOODPECKER_MAX_WORKFLOWS"] == ["1"]
assert [v["valueFrom"]["secretKeyRef"] for v in agent["env"] if v["name"] == "WOODPECKER_AGENT_SECRET"] == [
    {"name": "woodpecker-agent-secret", "key": "WOODPECKER_AGENT_SECRET"}
]
egress = inventory["NetworkPolicy", "allow-required-egress"]["spec"]["egress"]
for rule, host in zip(egress[2:], addresses, strict=True):
    assert [peer["ipBlock"]["cidr"] for peer in rule["to"]] == host

vm = inventory["VirtualMachine", "woodpecker-ci-worker"]["spec"]
assert vm["runStrategy"] == "Always"
disk, scratch, credential = vm["template"]["spec"]["volumes"]
assert disk["containerDisk"] == {"image": "${ciWorker}", "imagePullPolicy": "Never"}
assert scratch["emptyDisk"] == {"capacity": "100Gi"}
assert credential == {"name": "credential", "secret": {"secretName": "woodpecker-ci-worker-secret"}}
disks = vm["template"]["spec"]["domain"]["devices"]["disks"]
assert [disk for disk in disks if disk["name"] == "credential"] == [
    {"disk": {"bus": "virtio", "readonly": True}, "name": "credential", "serial": "woodpecker-agent"}
]
