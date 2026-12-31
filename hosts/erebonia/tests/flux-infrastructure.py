"""Check the actual privileged inventories against the independently tested declarations."""
import json
import subprocess
import sys
from copy import deepcopy
from graphlib import TopologicalSorter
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
        "sourceRef": {"kind": "OCIRepository", "name": "nixos"},
        "path": "./" + str(path.relative_to(tree)),
        "serviceAccountName": "kustomize-controller",
        "interval": "5m",
        "retryInterval": "30s",
        "prune": True,
        "wait": False,
        "deletionPolicy": "Orphan",
    }
    assert root["spec"] == spec
    rendered = subprocess.check_output(["kustomize", "build", path], text=True, stderr=subprocess.PIPE)
    expected = inventory([item for file in sources for item in yaml.safe_load_all((path / file).read_text())])
    for (kind, _, _), item in expected.items():
        if kind == "Namespace":
            item["metadata"].setdefault("annotations", {})["kustomize.toolkit.fluxcd.io/prune"] = "disabled"
    for child in gated:
        child_spec = expected[("Kustomization", "flux-system", child)]["spec"]
        child_spec.setdefault("dependsOn", []).append({"name": name})
    actual = inventory(list(yaml.safe_load_all(rendered)))
    assert expected == actual, [key for key in expected.keys() | actual.keys() if expected.get(key) != actual.get(key)]
    return actual


def dependencies(objects):
    # Use the rendered CI parent, including its gate on infrastructure.
    graph = {"infrastructure": set()}
    for (kind, namespace, name), obj in objects.items():
        if kind != "Kustomization":
            continue
        assert namespace == "flux-system" and name not in graph, identity(obj)
        assert obj["apiVersion"] == "kustomize.toolkit.fluxcd.io/v1", name
        graph[name] = set()
        for ref in obj["spec"].get("dependsOn", []):
            assert ref.get("namespace", namespace) == namespace, (name, ref)
            graph[name].add(ref["name"])

    for name, refs in graph.items():
        missing = refs - graph.keys()
        assert not missing, (name, "missing dependencies", missing)
    ancestors = {}
    # TopologicalSorter rejects cycles even on branches with a valid gate.
    for name in TopologicalSorter(graph).static_order():
        ancestors[name] = graph[name].union(*(ancestors[ref] for ref in graph[name]))
    return ancestors


def publisher_bindings(objects, account):
    subject = {"kind": "ServiceAccount", "namespace": "flux-system", "name": account}
    publisher = objects.get(("ServiceAccount", "flux-system", account))
    assert publisher and publisher["apiVersion"] == "v1", ("missing publisher", account)
    grants = {}
    for (kind, namespace, name), binding in objects.items():
        if kind not in ("RoleBinding", "ClusterRoleBinding") or subject not in binding.get("subjects", []):
            continue
        assert binding["subjects"] == [subject], (name, account)
        ref = binding["roleRef"]
        assert ref["name"] == name, (name, ref)
        assert ref["apiGroup"] == "rbac.authorization.k8s.io", name
        assert ref["kind"] == "ClusterRole" or (kind == "RoleBinding" and ref["kind"] == "Role"), name
        assert (namespace is None) == (kind == "ClusterRoleBinding"), name
        key = ref["kind"], namespace if ref["kind"] == "Role" else None, ref["name"]
        assert key in objects, (account, "unresolved role", key)
        assert binding["apiVersion"] == objects[key]["apiVersion"] == "rbac.authorization.k8s.io/v1", name
        # Only publisher-named grants are guarded while a child finalizes.
        # Keep independent health grants read-only and outside that name space.
        rules = objects[key]["rules"]
        if all(set(rule["verbs"]) <= {"get", "list", "watch"} for rule in rules):
            assert not name.startswith("publish-"), ("guarded read-only grant", name)
        else:
            assert name == account, ("unguarded publisher grant", name, account)
        grants[namespace, key] = rules
    return grants


# Use the API resource spelling, including irregular CRD plurals. Require
# every new rendered kind to declare its RBAC resource here.
catalog = json.loads((tree / "scripts/lib/flux-resources.json").read_text())
resources = catalog["resources"]
protected_resources = set(catalog["protected_resources"])


def verify_package(name, spec, objects, staged):
    account = spec["serviceAccountName"]
    assert spec["prune"] is True and spec.get("deletionPolicy", "MirrorPrune") == "MirrorPrune", name
    assert account.startswith("publish-") and not spec.get("suspend"), name
    assert spec["path"] == f"./hosts/erebonia/kubernetes/workloads/{name}"
    assert spec["sourceRef"] == {"kind": "OCIRepository", "name": "nixos"}
    grants = publisher_bindings(objects, account)
    assert "postBuild" not in spec
    if staged:
        assert ("flux-system", ("Role", "flux-system", account)) not in grants
    path = tree / spec["path"]
    assert (path / "kustomization.yaml").is_file(), path
    rendered = subprocess.check_output(["kustomize", "build", path], text=True, stderr=subprocess.PIPE)
    assert rendered.strip(), (name, "empty package")
    # Check binding scope and exclude read-only grants (health).
    # Full resource authorization and admission still require a live API.
    package = list(yaml.safe_load_all(rendered))
    if name == "runtimeclasses":
        assert {(item["kind"], item["metadata"]["name"], item["handler"]) for item in package} == {
            ("RuntimeClass", handler, handler) for handler in ("runsc", "runc-kvm")
        }
    for item in package:
        resource = resources[item["kind"]]
        protected = resource in protected_resources
        disabled = item["metadata"].get("annotations", {}).get("kustomize.toolkit.fluxcd.io/prune") == "disabled"
        assert disabled == protected, (name, identity(item))
        namespace = spec.get("targetNamespace", item["metadata"].get("namespace"))
        if item["kind"] == "HelmRelease":
            assert namespace == "flux-platform" and item["apiVersion"] == "helm.toolkit.fluxcd.io/v2", name
            assert item["spec"].get("serviceAccountName") == "install-platform", name
            assert not item["spec"].get("suspend"), name
        group = item["apiVersion"].rpartition("/")[0]
        assert any(
            scope in (None, namespace)
            and {"create", "patch"} <= set(rule["verbs"])
            and ("delete" in rule["verbs"]) != protected
            and group in rule["apiGroups"]
            and resource in rule["resources"]
            and (not rule.get("resourceNames") or item["metadata"]["name"] in rule["resourceNames"])
            for (scope, _), rules in grants.items()
            for rule in rules
        ), (name, account, "missing publisher binding", identity(item))


platform = verify(parent, "infrastructure", infra, **approved["infrastructure"])
workers = verify(ci, "ci-workloads", infra / "ci", **approved["ci-workloads"])
assert not platform.keys() & workers.keys()

# The privileged parents own authorization and child roots exclusively.
# No publisher can update the parent or its host-provided selection.
objects = platform | workers
# Retain the admission boundaries while a publisher is finalizing. Other
# policies can still be pruned when removed from the administrative inventory.
retained_policies = {
    "isolate-platform", "publish-platform", "scope-publisher-bindings", "scope-virtualization",
    "protect-flux-publishers", "protect-helm-installer", "protect-flux-registrations",
}
for name in retained_policies:
    policy = platform["ValidatingAdmissionPolicy", None, name]["spec"]
    binding = platform["ValidatingAdmissionPolicyBinding", None, name]["spec"]
    assert policy["failurePolicy"] == "Fail", name
    assert binding["policyName"] == name and binding["validationActions"] == ["Deny"], name
    if name in ("protect-flux-publishers", "protect-flux-registrations"):
        assert policy["matchConstraints"]["objectSelector"] == {
            "matchLabels": {"kustomize.toolkit.fluxcd.io/namespace": "flux-system"},
            "matchExpressions": [{
                "key": "kustomize.toolkit.fluxcd.io/name", "operator": "In",
                "values": ["infrastructure", "ci-workloads"],
            }],
        }
    if name == "protect-flux-registrations":
        assert policy["matchConstraints"]["resourceRules"] == [{
            "apiGroups": ["kustomize.toolkit.fluxcd.io"], "apiVersions": ["v1"],
            "operations": ["DELETE"], "resources": ["kustomizations"],
        }]
    elif name == "protect-flux-publishers":
        assert policy["paramKind"] == {"apiVersion": "kustomize.toolkit.fluxcd.io/v1", "kind": "Kustomization"}
        assert binding["paramRef"] == {"namespace": "flux-system", "selector": {}, "parameterNotFoundAction": "Deny"}
    elif name == "protect-helm-installer":
        assert policy["paramKind"] == {"apiVersion": "helm.toolkit.fluxcd.io/v2", "kind": "HelmRelease"}
        assert binding["paramRef"] == {"namespace": "flux-platform", "selector": {}, "parameterNotFoundAction": "Allow"}

# The administrative CI parent owns cluster-scoped admission, never an
# ordinary publisher. Keep both bindings present across child retirement.
build_policies = {
    "ValidatingAdmissionPolicy": "woodpecker-builds",
    "MutatingAdmissionPolicy": "pin-woodpecker-workspace-init",
}
for kind, name in build_policies.items():
    policy = workers[kind, None, name]
    binding = workers[kind + "Binding", None, name]
    assert policy["apiVersion"] == binding["apiVersion"] == "admissionregistration.k8s.io/v1"
    assert policy["spec"]["failurePolicy"] == "Fail"
    assert {"name": "builds", "expression": "request.namespace == 'woodpecker-builds'"} in policy["spec"]["matchConditions"]
    expected = {"policyName": name}
    if kind == "ValidatingAdmissionPolicy":
        expected["validationActions"] = ["Deny"]
    assert binding["spec"] == expected

ancestors = dependencies(objects)
for (kind, namespace, name), obj in objects.items():
    # Every new administrative kind needs an explicit retirement decision.
    assert kind in {
        "Namespace", "Kustomization", "ServiceAccount", "Role", "RoleBinding",
        "ClusterRole", "ClusterRoleBinding", "ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding",
        "MutatingAdmissionPolicy", "MutatingAdmissionPolicyBinding",
    }, identity(obj)
    retained = kind == "Namespace" or build_policies.get(kind.removesuffix("Binding")) == name or (
        kind in ("ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding") and name in retained_policies
    )
    for field in ("annotations", "labels"):
        metadata = obj["metadata"].get(field, {})
        expected = "disabled" if retained and field == "annotations" else None
        assert metadata.get("kustomize.toolkit.fluxcd.io/prune") == expected, identity(obj)
    if kind in ("ClusterRole", "Role"):
        for rule in obj["rules"]:
            if "delete" in rule["verbs"]:
                assert rule.get("resourceNames") or (kind, namespace, name) == ("Role", "flux-platform", "publish-platform")
                assert not set(rule["resources"]) & protected_resources
            assert "admissionregistration.k8s.io" not in rule["apiGroups"]
            assert "deletecollection" not in rule["verbs"]
            assert not set(rule["resources"]) & {"kustomizations", "gitrepositories", "*"}
            if namespace in (None, "flux-system"):
                assert "ocirepositories" not in rule["resources"]
            if "secrets" in rule["resources"]:
                # Only the two CI Roles may reconcile a named workload Secret.
                secret = {
                    ("woodpecker-system", "publish-woodpecker-agent"): "woodpecker-agent-secret",
                    ("woodpecker-ci-workers", "publish-woodpecker-worker"): "woodpecker-ci-worker-secret",
                }[namespace, name]
                assert kind == "Role" and (kind, namespace, name) in workers
                assert rule == {"apiGroups": [""], "resources": ["secrets"],
                                "verbs": ["get", "create", "patch", "delete"], "resourceNames": [secret]}
            assert not set(rule["verbs"]) & {"impersonate", "*"}
    if kind == "Kustomization":
        staged = (kind, namespace, name) in workers
        gate = "ci-workloads" if staged else "infrastructure"
        assert gate in ancestors[name], (name, "missing dependency on", gate)
        if name != "ci-workloads":
            verify_package(name, obj["spec"], workers if staged else platform, staged)

# An unrelated resource in the same API group must not satisfy a grant,
# even with matching names and verbs.
wrong_grant = deepcopy(platform)
wrong_grant["ClusterRole", None, "publish-runtimeclasses"]["rules"][0]["resources"] = ["runtimeclasses/status"]
try:
    verify_package("runtimeclasses", platform["Kustomization", "flux-system", "runtimeclasses"]["spec"], wrong_grant, False)
except AssertionError as error:
    assert error.args[0][:3] == ("runtimeclasses", "publish-runtimeclasses", "missing publisher binding")
else:
    raise AssertionError("accepted a subresource grant for RuntimeClass management")

# A health grant may disappear while the publisher is still in use.
# Never let that exception become an unguarded path to mutate objects.
wrong_health = deepcopy(platform)
wrong_health["Role", "kubevirt", "flux-kubevirt-health"]["rules"][0]["verbs"].append("delete")
try:
    publisher_bindings(wrong_health, "publish-kubevirt")
except AssertionError as error:
    assert error.args[0] == ("unguarded publisher grant", "flux-kubevirt-health", "publish-kubevirt")
else:
    raise AssertionError("accepted a writable health grant outside publisher protection")
