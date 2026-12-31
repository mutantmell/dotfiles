"""Render the actual six roots, including Rancher’s versioned Multus chart."""
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

import yaml

tree, fixture, current, archive = map(Path, sys.argv[1:])
infra = tree / "hosts/erebonia/kubernetes/infrastructure"
workloads = infra.parent / "workloads"
expected_inventory = json.loads((fixture / "inventory.json").read_text())


def load(name):
    return list(yaml.safe_load_all((infra / name).read_text()))


def identity(obj):
    return obj["kind"], obj["metadata"].get("namespace"), obj["metadata"]["name"]


boundary = load("virtualization.yaml")
network = load("network-roots.yaml")
namespace, health_role, health_binding, *compute = load("compute-roots.yaml")
assert identity(health_role) == ("Role", "kubevirt", "flux-kubevirt-health")
assert health_role["rules"] == [
    {"apiGroups": ["apps"], "resources": ["replicasets"], "verbs": ["list"]},
    {"apiGroups": [""], "resources": ["pods"], "verbs": ["list"]},
]
assert identity(health_binding) == ("RoleBinding", "kubevirt", "flux-kubevirt-health")
assert health_binding["roleRef"] == {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "flux-kubevirt-health"}
assert health_binding["subjects"] == [{"kind": "ServiceAccount", "name": "publish-kubevirt", "namespace": "flux-system"}]
assert [len(x) for x in (boundary, network, compute)] == [9, 3, 2]
roots = [boundary.pop(), *network, *compute]
names = ["multus-chart", "multus", "macvtap", "guest-network", "kubevirt-operator", "kubevirt"]
publishers = ["publish-network", "publish-platform", "publish-network", "publish-network", "publish-kubevirt", "publish-kubevirt"]
inventory = {}
for i, (root, name, publisher) in enumerate(zip(roots, names, publishers, strict=True)):
    assert identity(root) == ("Kustomization", "flux-system", name)
    spec = root["spec"]
    assert spec["serviceAccountName"] == publisher
    assert spec["sourceRef"] == {"kind": "OCIRepository", "name": "nixos"}
    assert spec["path"] == "./hosts/erebonia/kubernetes/workloads/" + name
    assert spec["prune"] is True and spec["wait"] is True
    assert spec.get("dependsOn", []) == ([{"name": names[i - 1]}] if i else [])
    assert not (spec.keys() & {"patches", "images", "postBuild", "kubeConfig", "suspend"})
    assert spec.get("targetNamespace") == ("flux-platform" if name == "multus" else None)
    inventory[name] = list(yaml.safe_load_all(subprocess.check_output(["kustomize", "build", tree / "hosts/erebonia/kubernetes/workloads" / name])))

crd, chart, repository = sorted(inventory["multus-chart"], key=identity)
rights = {
    "publish-network": {
        "customresourcedefinitions": ["network-attachment-definitions.k8s.cni.cncf.io"],
        "helmrepositories": ["rke2-charts"],
        "helmcharts": [chart["metadata"]["name"]],
        "namespaces": ["dev-machines"],
        "configmaps": ["macvtap-deviceplugin-config"],
        "daemonsets": ["macvtap-cni"],
        "network-attachment-definitions": ["cluster-vlan51"],
    },
    "publish-kubevirt": {
        "clusterroles": ["kubevirt-operator", "kubevirt.io:operator"],
        "clusterrolebindings": ["kubevirt-operator"],
        "roles": ["kubevirt-operator"],
        "rolebindings": ["kubevirt-operator-rolebinding"],
        "serviceaccounts": ["kubevirt-operator"],
        "priorityclasses": ["kubevirt-cluster-critical"],
        "customresourcedefinitions": ["kubevirts.kubevirt.io"],
        "deployments": ["virt-operator"],
        "kubevirts": ["kubevirt"],
    },
}
for name, allowed in rights.items():
    sa, role, binding = [o for o in boundary if o["metadata"]["name"] == name]
    assert identity(sa) == ("ServiceAccount", "flux-system", name) and not sa["automountServiceAccountToken"]
    assert identity(role) == ("ClusterRole", None, name) and len(role["rules"]) == len(allowed)
    assert identity(binding) == ("ClusterRoleBinding", None, name)
    assert binding["subjects"] == [{"kind": "ServiceAccount", "name": name, "namespace": "flux-system"}]
    assert binding["roleRef"] == {"kind": "ClusterRole", "name": name, "apiGroup": "rbac.authorization.k8s.io"}
    for rule in role["rules"]:
        resource, = rule["resources"]
        assert "*" not in rule["apiGroups"]
        assert rule["resourceNames"] == allowed.pop(resource)
        verbs = ["get", "create", "patch"]
        if resource not in ("customresourcedefinitions", "namespaces", "kubevirts"):
            verbs.append("delete")
        if resource in ("roles", "clusterroles"):
            verbs.extend(["bind", "escalate"])
        assert rule["verbs"] == verbs
    assert not allowed
policy, binding = boundary[-2:]
assert "DELETE" in policy["spec"]["matchConstraints"]["resourceRules"][0]["operations"]
assert policy["spec"]["failurePolicy"] == "Fail"
assert binding["spec"] == {"policyName": "scope-virtualization", "validationActions": ["Deny"]}

assert identity(repository) == ("HelmRepository", "flux-system", "rke2-charts")
assert repository["spec"] == {"interval": "12h", "url": "https://rke2-charts.rancher.io"}
metadata = yaml.safe_load(subprocess.check_output(["helm", "show", "chart", archive]))
assert identity(chart) == ("HelmChart", "flux-system", "multus-v4-2-411")
assert chart["spec"] == {
    "chart": "rke2-multus",
    "interval": "5m",
    "version": metadata["version"],
    "sourceRef": {"kind": "HelmRepository", "name": "rke2-charts"},
}
assert not list(tree.rglob("rke2-multus*.tgz"))
release, = inventory["multus"]
assert identity(release) == ("HelmRelease", None, "multus")
hr = release["spec"]
assert hr["chartRef"] == {"kind": "HelmChart", "namespace": "flux-system", "name": chart["metadata"]["name"]}
assert hr["releaseName"] == "multus" and hr["serviceAccountName"] == "install-platform"
assert hr["storageNamespace"] == hr["targetNamespace"] == "kube-system"
assert hr["values"]["config"] == expected_inventory["multus"]
render = subprocess.check_output(["helm", "template", "multus", archive, "-n", "kube-system", "-f", "-"], input=json.dumps(hr["values"]).encode())
assert not any(o and o["kind"] == "CustomResourceDefinition" for o in yaml.safe_load_all(render))
assert identity(crd) == ("CustomResourceDefinition", None, "network-attachment-definitions.k8s.cni.cncf.io")
assert crd["metadata"]["annotations"]["kustomize.toolkit.fluxcd.io/prune"] == "disabled"
assert crd["metadata"]["annotations"]["helm.sh/resource-policy"] == "keep"
ds, = [o for o in yaml.safe_load_all(render) if o and o["kind"] == "DaemonSet"]
pod = ds["spec"]["template"]["spec"]
for c, image, values in zip(pod["containers"] + pod["initContainers"],
                            ["hardened-multus-cni", "hardened-cni-plugins"],
                            [hr["values"], hr["values"]["cniplugins"]], strict=True):
    tag = values["image"]["tag"]
    assert re.fullmatch(r"v[0-9.]+-build[0-9]+@sha256:[a-f0-9]{64}", tag)
    assert c["image"] == f"rancher/{image}:" + tag

cm, ds = inventory["macvtap"]
pod = ds["spec"]["template"]["spec"]
macvtap, = {c["image"] for c in pod["containers"] + pod["initContainers"]}
assert re.fullmatch(r"quay.io/kubevirt/macvtap-cni:v\d+\.\d+\.\d+@sha256:[a-f0-9]{64}", macvtap)
for c in pod["containers"] + pod["initContainers"]:
    c["image"] = macvtap.split(":")[0]
assert [cm, ds] == expected_inventory["macvtap-cni"]
guest_ns, = [o for o in inventory["guest-network"] if o["kind"] == "Namespace"]
assert guest_ns["metadata"].pop("annotations") == {"kustomize.toolkit.fluxcd.io/prune": "disabled"}
assert inventory["guest-network"] == expected_inventory["guest-network"]
installation, = inventory["kubevirt"]
assert installation["metadata"].pop("annotations") == {"kustomize.toolkit.fluxcd.io/prune": "disabled"}
assert installation["spec"].pop("uninstallStrategy") == "BlockUninstallIfWorkloadsExist"
assert inventory["kubevirt"] == expected_inventory["kubevirt"]
upstream = tree / "kubernetes/bases/kubevirt-operator/kubevirt-operator.yaml"
assert hashlib.sha256(upstream.read_bytes()).hexdigest() == "ad36ebf8aab206c538e1746e9ac295cb7ac473489dc27b99a6225a17915e9bf2"
upstream_namespace, *upstream_operator = yaml.safe_load_all(upstream.read_text())
assert identity(namespace) == ("Namespace", None, "kubevirt") and namespace == upstream_namespace
assert sorted(map(identity, inventory["kubevirt-operator"])) == sorted(map(identity, upstream_operator))
operator, = [o for o in inventory["kubevirt-operator"] if o["kind"] == "Deployment"]
container, = operator["spec"]["template"]["spec"]["containers"]
patch = yaml.safe_load((upstream.parent / "images.yaml").read_text())
pins = {e["name"]: e["value"] for e in patch["spec"]["template"]["spec"]["containers"][0]["env"]}
env = {e["name"]: e.get("value") for e in container["env"]}
observed = {}
for name in ("operator", "api", "controller", "handler", "launcher"):
    key = "VIRT_" + name.upper() + "_IMAGE"
    assert re.fullmatch(rf"quay.io/kubevirt/virt-{name}@sha256:[a-f0-9]{{64}}", pins[key])
    assert env[key] == pins[key]
    observed["virt" + name.title() + "Image"] = pins[key]
assert container["image"] == pins["VIRT_OPERATOR_IMAGE"]

conditions = {"Available": "True", "Progressing": "False", "Degraded": "False"}


def healthy(images=observed, states=conditions, **changes):
    status = {
        "observedGeneration": 2,
        "phase": "Deployed",
        "targetDeploymentID": "new",
        "observedDeploymentID": "new",
        "observedDeploymentConfig": json.dumps(images),
        "conditions": [{"type": k, "status": v} for k, v in states.items()],
    }
    cr = {"metadata": {"generation": 2}, "status": status | changes}
    result = subprocess.run(["jq", "-e", "--argjson", "images", json.dumps(container["env"]), "-f", current],
                            check=False, input=json.dumps(cr), text=True, capture_output=True)
    assert result.returncode in (0, 1), result.stderr
    return result.returncode == 0


assert healthy()
assert not healthy(observedGeneration=1)
assert not healthy(observedDeploymentID="old")
assert not healthy(observedDeploymentID="", targetDeploymentID="")
assert not healthy(observedDeploymentConfig="")
for key in observed:
    assert not healthy(images=observed | {key: "legacy:v1.8.3"})
for key, state in conditions.items():
    assert not healthy(states=conditions | {key: "False" if state == "True" else "True"})
