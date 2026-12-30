"""Check native Erebonia delivery inputs with Python, PyYAML and Kustomize."""
import base64
import json
import pathlib
import re
import subprocess
import sys
import tarfile

import yaml

tree, root_ca, intermediate, oci_root = map(pathlib.Path, sys.argv[1:5])
nix_files = sorted(path.relative_to(tree) for path in tree.rglob("*.nix"))
assert not nix_files, f"Move Nix code out of kubernetes/: {nix_files}"
path = tree / "hosts/erebonia/kubernetes/workloads"
infra = tree / "hosts/erebonia/kubernetes/infrastructure"
boundary = list(yaml.safe_load_all((infra / "platform.yaml").read_text()))
roots = list(yaml.safe_load_all((infra / "roots.yaml").read_text()))


# Check the actual flux-root AddOn, including its host-selected source.
source = json.loads(oci_root.read_text())
layout = pathlib.Path(sys.argv[5])
descriptor, = json.loads((layout / "index.json").read_text())["manifests"]
assert re.fullmatch("sha256:[a-f0-9]{64}", descriptor["digest"])
manifest = json.loads((layout / "blobs/sha256" / descriptor["digest"][7:]).read_text())
assert "org.opencontainers.image.revision" not in manifest["annotations"]
assert source["kind"] == "OCIRepository" and source["metadata"] == {"namespace": "flux-system", "name": "nixos"}
assert source["spec"] == {
    "interval": "1m",
    "url": "oci://10.42.0.1:5001/clusters/erebonia",
    "ref": {"digest": descriptor["digest"]},
    "certSecretRef": {"name": "nixos-oci-tls"},
}


# The packaged tree must differ from the reviewed native files *only* at
# declared slots. Check the source annotation, full paths and encrypted bytes.
layer, = manifest["layers"]
assert layer["mediaType"] == "application/vnd.cncf.flux.content.v1.tar+gzip"
refs = {key: pathlib.Path(file).read_bytes().strip() for key, file in json.loads(sys.argv[6]).items()}
repositories = {
    "agent": "woodpeckerci/woodpecker-agent",
    "pluginGit": "woodpeckerci/plugin-git",
    "workspaceInit": "woodpecker-workspace-init",
    "pluginGitInternalCa": "woodpecker-plugin-git",
    "dotfilesCiNix": "dotfiles-ci-nix",
    "ciWorker": "ci-worker-base",
}
assert {key: ref.split(b"@")[0].decode() for key, ref in refs.items()} == {
    key: "localhost:5000/" + repo for key, repo in repositories.items()
}
assert all(re.fullmatch(rb"localhost:5000/[a-z0-9./-]+@sha256:[0-9a-f]{64}", ref) for ref in refs.values())
with tarfile.open(layout / "blobs/sha256" / layer["digest"][7:], "r:gz") as archive:
    members = [member for member in archive if not member.isdir()]
    expected = {str(p.relative_to(tree)) for root in ("hosts", "kubernetes") for p in (tree / root).rglob("*") if p.is_file()}
    assert len(members) == len(expected) and {member.name for member in members} == expected
    for member in members:
        assert member.isfile(), member.name
        raw = (tree / member.name).read_bytes()
        for key, ref in refs.items():
            raw = raw.replace(("${" + key + "}").encode(), ref)
        assert archive.extractfile(member).read() == raw, member.name


def find(kind, name):
    obj, = [item for item in boundary if item["kind"] == kind and item["metadata"]["name"] == name]
    return obj


def render(name):
    root, = [item for item in roots if item["metadata"]["name"] == name]
    assert root["apiVersion"] == "kustomize.toolkit.fluxcd.io/v1"
    assert root["kind"] == "Kustomization" and root["metadata"] == {"name": name, "namespace": "flux-system"}
    spec = root["spec"]
    # The inventory below is rendered with plain Kustomize. Reject Flux-only
    # transforms and keep emergency suspension under operator control.
    common = {"sourceRef", "path", "serviceAccountName", "interval", "timeout", "wait", "prune"}
    extra = {"targetNamespace"} if name == "cert-manager" else {"dependsOn", "healthCheckExprs"}
    assert set(spec) == common | extra, (name, set(spec) ^ (common | extra))
    assert spec["sourceRef"] == {"kind": "OCIRepository", "name": "nixos"}
    assert spec["path"] == f"./hosts/erebonia/kubernetes/workloads/{name}"
    assert spec["serviceAccountName"] == ("publish-platform" if name == "cert-manager" else "publish-issuers")
    assert spec["wait"] is True and spec["prune"] is True
    if name == "cert-manager":
        assert spec["targetNamespace"] == "flux-platform"
    else:
        assert spec["dependsOn"] == [{"name": "cert-manager"}]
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
assert issuer_rule["verbs"] == ["get", "create", "patch", "delete"]
publisher = find("Role", "publish-platform")
assert publisher["metadata"]["namespace"] == "flux-platform"
assert publisher["rules"] == [
    {"apiGroups": [group], "resources": [resource], "verbs": ["get", "list", "watch", "create", "patch", "delete"]}
    for group, resource in [("helm.toolkit.fluxcd.io", "helmreleases"), ("source.toolkit.fluxcd.io", "ocirepositories")]
]
for name in ("publish-platform", "isolate-platform"):
    assert find("ValidatingAdmissionPolicy", name)["spec"]["failurePolicy"] == "Fail"
    assert find("ValidatingAdmissionPolicyBinding", name)["spec"] == {"policyName": name, "validationActions": ["Deny"]}

assert not (path / "pilot.yaml").exists()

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

objects = render("cert-manager")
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
assert hr["install"] == {"createNamespace": True, "remediation": {"retries": 0}}
assert hr["maxHistory"] == 10 and "kubeConfig" not in hr
assert hr["serviceAccountName"] == "install-platform" and hr["values"]["crds"] == {"enabled": True, "keep": True}
assert hr["upgrade"]["remediation"] == {"retries": 0, "remediateLastFailure": False}
values = hr["values"]
images = [values] + [values[key] for key in ("webhook", "cainjector", "acmesolver", "startupapicheck")]
for pin in [chart["spec"]["ref"]] + [item["image"] for item in images]:
    assert set(pin) == {"digest"}
    assert re.fullmatch(r"sha256:[0-9a-f]{64}", pin["digest"])
