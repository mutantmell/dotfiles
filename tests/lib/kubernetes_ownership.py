"""Check local Kustomize inputs and one declared reconciler per object per host."""
import subprocess
import sys
from pathlib import Path

import yaml

# Explicit scope for the APIs we deploy. Require a scope decision for new kinds.
CLUSTER = {
    "Namespace", "ClusterRole", "ClusterRoleBinding", "ClusterIssuer", "ClusterPolicy",
    "CustomResourceDefinition", "PriorityClass", "ValidatingAdmissionPolicy",
    "ValidatingAdmissionPolicyBinding",
}
NAMESPACED = {
    "ConfigMap", "DaemonSet", "Deployment", "FluxInstance", "GitRepository",
    "HelmChart", "HelmRelease", "HelmRepository", "KubeVirt", "Kustomization",
    "LimitRange", "NetworkAttachmentDefinition", "NetworkPolicy", "OCIRepository",
    "ResourceQuota", "Role", "RoleBinding", "Secret", "ServiceAccount", "VirtualMachine",
}


# Native kustomize build cannot see transformations on the Flux root itself.
# Keep those in the package so the rendered inventory includes their effects.
FLUX_TRANSFORMS = {
    "components", "patches", "patchesStrategicMerge", "patchesJson6902",
    "namePrefix", "nameSuffix", "images", "commonMetadata",
}


def claim(owners, owner, item, target=None):
    kind, meta = item["kind"], item["metadata"]
    group = item["apiVersion"].rpartition("/")[0]
    assert kind in CLUSTER | NAMESPACED, ("classify resource scope", group, kind)
    namespace = None if kind in CLUSTER else target or meta.get("namespace") or "default"
    key = group, kind, namespace, meta["name"]
    assert not any("${" in part for part in key if part), ("dynamic resource identity", owner, key)
    assert key not in owners, ("duplicate resource", key, owners.get(key), owner)
    owners[key] = owner


def validate_inputs(root, shared):
    assert not root.is_symlink(), root
    for path in root.rglob("*"):
        assert not path.is_symlink(), ("symlink", path)
        if path.name not in {"kustomization.yaml", "kustomization.yml", "Kustomization"}:
            continue
        config = yaml.safe_load(path.read_text())
        # Fail closed on new input mechanisms until their file references are checked.
        allowed = {"apiVersion", "kind", "resources", "components", "patches", "images",
                   "namespace", "namePrefix", "nameSuffix", "labels", "commonAnnotations",
                   "configMapGenerator", "secretGenerator", "generatorOptions", "replacements"}
        assert not config.keys() - allowed, (path, config.keys() - allowed)
        refs = config.get("resources", []) + config.get("components", [])
        for field in ("patches", "replacements"):
            refs.extend(entry["path"] for entry in config.get(field, []) if "path" in entry)
        for field in ("configMapGenerator", "secretGenerator"):
            for generator in config.get(field, []):
                refs.extend(file.split("=", 1)[-1] for file in generator.get("files", []))
                refs.extend(generator.get("envs", []))
                if "env" in generator:
                    refs.append(generator["env"])
        for ref in refs:
            assert not Path(ref).is_absolute() and ":" not in ref, (path, ref)
            dest = (path.parent / ref).resolve(strict=True)
            assert dest.is_relative_to(root) or dest.is_relative_to(shared), (path, ref)


def render(path):
    result = subprocess.check_output(["kustomize", "build", path], text=True)
    assert result.strip(), ("empty package", path)
    return list(yaml.safe_load_all(result))


def packages(directory):
    assert not directory.is_symlink(), directory
    for path in directory.iterdir():
        if path.name == "README.md" and path.is_file():
            continue
        assert path.is_dir() and (path / "kustomization.yaml").is_file(), path
        yield path


def check_shared(root):
    assert {p.name for p in root.iterdir()} <= {"README.md", "bases"}
    validate_inputs(root, root)
    for package in packages(root / "bases"):
        for item in render(package):
            assert item["kind"] != "Kustomization", package
            if item["kind"] == "HelmRelease":
                assert "serviceAccountName" not in item["spec"], package


def check_host(tree, host, bootstrap):
    base = tree / "hosts" / host / "kubernetes"
    infra = base / "infrastructure"
    workloads = set(packages(base / "workloads"))
    assert {p.name for p in base.iterdir()} <= {"README.md", "infrastructure", "workloads"}
    for package in [infra, *workloads]:
        validate_inputs(package, tree / "kubernetes" / "bases")
    # Reserve the runtime bootstrap identity even before cluster enrollment.
    owners = {("", "Secret", "flux-system", "sops-age"): "flux-sops-age.service"}
    roots = []
    for file in bootstrap:
        for doc in yaml.safe_load_all(Path(file).read_text()):
            for item in doc["items"] if doc["kind"] == "List" else [doc]:
                claim(owners, "bootstrap", item)
                if item["kind"] == "Kustomization":
                    roots.append(item)
    root, = roots
    assert root["spec"]["path"] == f"./hosts/{host}/kubernetes/infrastructure"
    visited = set()
    while roots:
        spec = roots.pop()["spec"]
        unsupported = spec.keys() & FLUX_TRANSFORMS
        assert not unsupported, ("unsupported Flux transformations", spec["path"], sorted(unsupported))
        assert spec["path"].startswith("./"), spec["path"]
        path = tree / spec["path"]
        assert path not in visited and ".." not in path.parts, path
        assert path in workloads or path.is_relative_to(infra), path
        visited.add(path)
        for item in render(path):
            claim(owners, path.relative_to(tree), item, spec.get("targetNamespace"))
            if item["kind"] == "Kustomization":
                assert path.is_relative_to(infra), ("workload delegates reconciliation", path)
                roots.append(item)
            if item["kind"] == "HelmRelease":
                assert item["spec"].get("serviceAccountName"), ("missing installer", path)
    assert workloads <= visited, ("unreferenced workloads", workloads - visited)


if __name__ == "__main__":
    checkout = Path(sys.argv[1]).resolve()
    if len(sys.argv) == 2:
        check_shared(checkout)
    else:
        check_host(checkout, sys.argv[2], sys.argv[3:])
