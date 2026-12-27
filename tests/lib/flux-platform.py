"""Check native Erebonia delivery inputs with Python, PyYAML and Kustomize."""
import base64
import pathlib
import re
import subprocess
import sys

import yaml

tree, root_ca, intermediate = map(pathlib.Path, sys.argv[1:])
path = tree / "clusters/erebonia"
bootstrap = tree / "bootstrap/erebonia"
boundary = list(yaml.safe_load_all((bootstrap / "platform.yaml").read_text()))
roots = list(yaml.safe_load_all((bootstrap / "roots.yaml").read_text()))


def find(kind, name):
    obj, = [item for item in boundary if item["kind"] == kind and item["metadata"]["name"] == name]
    return obj


def render(name):
    root, = [item for item in roots if item["metadata"]["name"] == name]
    assert root["kind"] == "Kustomization" and root["metadata"]["namespace"] == "flux-system"
    spec = root["spec"]
    assert spec["sourceRef"] == {"kind": "GitRepository", "name": "nixos"}
    assert spec["path"] == f"./kubernetes/clusters/erebonia/{name}"
    assert spec["serviceAccountName"] == f"publish-{name}"
    assert spec["wait"] and not spec["prune"] and "kubeConfig" not in spec
    if name == "platform":
        assert spec["targetNamespace"] == "flux-platform"
    else:
        assert spec["dependsOn"] == [{"name": "platform"}]
        health, = spec["healthCheckExprs"]
        assert health["kind"] == "ClusterIssuer"
        assert "has(status.conditions)" in health["current"]
        assert "c.observedGeneration == metadata.generation" in health["current"]
    return list(yaml.safe_load_all(subprocess.check_output(["kustomize", "build", path / name])))


# Reject extra grants, duplicate objects and namespace changes even when the
# expected publisher bindings still exist.
expected = {
    ("Namespace", None, "flux-platform"),
    ("Role", "flux-platform", "publish-platform"),
    ("ClusterRole", None, "publish-issuers"),
}
for policy in ("publish-platform", "isolate-platform"):
    expected.add(("ValidatingAdmissionPolicy", None, policy))
    expected.add(("ValidatingAdmissionPolicyBinding", None, policy))

assert len(roots) == 2
for name, binding, namespace, grant in [
    ("publish-platform", "RoleBinding", "flux-system", "publish-platform"),
    ("install-platform", "ClusterRoleBinding", "flux-platform", "cluster-admin"),
    ("publish-issuers", "ClusterRoleBinding", "flux-system", "publish-issuers"),
]:
    expected.add(("ServiceAccount", namespace, name))
    expected.add((binding, "flux-platform" if binding == "RoleBinding" else None, name))
    account = find("ServiceAccount", name)
    assert account["metadata"]["namespace"] == namespace and not account["automountServiceAccountToken"]
    obj = find(binding, name)
    assert obj["roleRef"] == {
        "apiGroup": "rbac.authorization.k8s.io",
        "kind": binding.removesuffix("Binding"),
        "name": grant,
    }
    assert obj["subjects"] == [{"kind": "ServiceAccount", "name": name, "namespace": namespace}]

actual = {(obj["kind"], obj["metadata"].get("namespace"), obj["metadata"]["name"]) for obj in boundary}
assert len(boundary) == len(expected) and actual == expected, actual ^ expected

issuer_rule, = find("ClusterRole", "publish-issuers")["rules"]
assert issuer_rule["apiGroups"] == ["cert-manager.io"]
assert issuer_rule["resources"] == ["clusterissuers"]
assert issuer_rule["verbs"] == ["get", "create", "patch"]
publisher = find("Role", "publish-platform")
assert publisher["metadata"]["namespace"] == "flux-platform"
assert publisher["rules"] == [
    {"apiGroups": [group], "resources": [resource], "verbs": ["get", "list", "watch", "create", "patch"]}
    for group, resource in [("helm.toolkit.fluxcd.io", "helmreleases"), ("source.toolkit.fluxcd.io", "ocirepositories")]
]
for name in ("publish-platform", "isolate-platform"):
    assert find("ValidatingAdmissionPolicy", name)["spec"]["failurePolicy"] == "Fail"
    assert find("ValidatingAdmissionPolicyBinding", name)["spec"] == {"policyName": name, "validationActions": ["Deny"]}

assert yaml.safe_load((path / "kustomization.yaml").read_text()) == {
    "apiVersion": "kustomize.config.k8s.io/v1beta1",
    "kind": "Kustomization",
    "resources": ["pilot.yaml"],
}
deployment = yaml.safe_load((path / "pilot.yaml").read_text())
assert deployment["kind"] == "Deployment" and deployment["metadata"]["name"] == "git-pilot"
pod = deployment["spec"]["template"]["spec"]
assert not pod["automountServiceAccountToken"]
assert not pod.get("initContainers") and not pod.get("volumes")
container, = pod["containers"]
assert re.fullmatch(r"registry[.]k8s[.]io/pause@sha256:[0-9a-f]{64}", container["image"])

issuer, = render("issuers")
assert issuer["kind"] == "ClusterIssuer" and issuer["metadata"]["name"] == "step-ca"
assert issuer_rule["resourceNames"] == [issuer["metadata"]["name"]]
acme = issuer["spec"]["acme"]
assert acme["privateKeySecretRef"] == {"name": "step-ca-acme-account-key"}
assert acme["server"] == "https://basel.internal.mutantmell.net/acme/acme/directory"
assert base64.b64decode(acme["caBundle"], validate=True) == (
    root_ca.read_bytes()
    + intermediate.read_bytes())
assert acme["solvers"] == [{"http01": {"ingress": {"ingressClassName": "traefik"}}}]

# This path is deliberately absent from the pilot inventory.
objects = render("platform")
chart, = [obj for obj in objects if obj["kind"] == "OCIRepository"]
release, = [obj for obj in objects if obj["kind"] == "HelmRelease"]
assert len(objects) == 2 and release["metadata"]["name"] == "cert-manager"
assert chart["spec"]["url"] == "oci://quay.io/jetstack/charts/cert-manager"
assert chart["spec"]["layerSelector"] == {"operation": "copy", "mediaType": "application/vnd.cncf.helm.chart.content.v1.tar+gzip"}
assert set(chart["spec"]) == {"interval", "url", "ref", "layerSelector"}
hr = release["spec"]
# Leave emergency suspension under operator control during recovery.
assert "suspend" not in hr
assert hr["chartRef"] == {"kind": "OCIRepository", "name": chart["metadata"]["name"]}
assert hr["releaseName"] == hr["targetNamespace"] == hr["storageNamespace"] == "cert-manager"
assert hr["install"]["createNamespace"] and "kubeConfig" not in hr
assert hr["serviceAccountName"] == "install-platform" and hr["values"]["crds"]["enabled"]
assert hr["upgrade"]["remediation"] == {"retries": 0, "remediateLastFailure": False}
values = hr["values"]
images = [values] + [values[key] for key in ("webhook", "cainjector", "acmesolver", "startupapicheck")]
for pin in [chart["spec"]["ref"]] + [item["image"] for item in images]:
    assert set(pin) == {"digest"}
    assert re.fullmatch(r"sha256:[0-9a-f]{64}", pin["digest"])
