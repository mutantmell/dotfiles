"""Check local Kustomize inputs and one declared reconciler per object per host."""
import json
import re
import subprocess
import sys
from pathlib import Path

import yaml

# Explicit scope for the APIs we deploy. Require a scope decision for new kinds.
CLUSTER = {
    "Namespace", "ClusterRole", "ClusterRoleBinding", "ClusterIssuer", "ClusterPolicy",
    "CustomResourceDefinition", "PriorityClass", "RuntimeClass", "ValidatingAdmissionPolicy",
    "ValidatingAdmissionPolicyBinding", "MutatingAdmissionPolicy", "MutatingAdmissionPolicyBinding",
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


def documents(text, path):
    try:
        return list(yaml.safe_load_all(text))
    except yaml.YAMLError:
        # YAML exceptions may quote plaintext from malformed Secrets.
        raise AssertionError(f"invalid YAML in {path}") from None


def render(path):
    stderr = subprocess.PIPE if "workloads" in path.parts else None
    result = subprocess.check_output(["kustomize", "build", path], text=True, stderr=stderr)
    assert result.strip(), ("empty package", path)
    return documents(result, path)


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


# Inspect ciphertext and public metadata only. Authentication and decryption
# stay with Flux. Never include payload values in assertion diagnostics.
ENCRYPTED = re.compile(r"ENC\[AES256_GCM,data:[^,]+,iv:[^,]+,tag:[^,]+,type:str\]")
SOPS_FIELDS = {"age", "encrypted_regex", "lastmodified", "mac", "version"}


def check_secret(item, recipients, path):
    metadata = item.get("sops", {})
    assert recipients and isinstance(metadata, dict) and metadata.keys() == SOPS_FIELDS, ("expected age-only SOPS Secret", path)
    assert all(key.get("enc", "").startswith("-----BEGIN AGE ENCRYPTED FILE-----")
               for key in metadata["age"]), ("missing age envelope", path)
    assert sorted(key["recipient"] for key in metadata["age"]) == recipients, ("unexpected recipients", path)
    assert metadata["encrypted_regex"] == "^(data|stringData)$", ("unexpected SOPS policy", path)
    assert ENCRYPTED.fullmatch(metadata["mac"]), ("missing SOPS MAC", path)
    assert item.get("data") or item.get("stringData"), ("missing payload", path)
    for field in ("data", "stringData"):
        assert isinstance(item.get(field, {}), dict), ("invalid Secret payload", path, field)
        for value in item.get(field, {}).values():
            assert isinstance(value, str) and ENCRYPTED.fullmatch(value), ("plaintext Secret", path, field)


def check_workload_secrets(tree, host, workloads):
    # Match the public anchors emitted by setup-flux-secrets.sh. Probe actual
    # paths with SOPS to honor first-match semantics, including nested rules.
    registry = Path(".sops.yaml").read_text()
    keys = dict(re.findall(r"^  - &([\w-]+) (age1pq1[a-z0-9]+)$", registry, re.MULTILINE))
    cluster = keys.get(f"flux_{host}")
    recipients = sorted([keys["admin"], cluster]) if cluster else []
    if cluster:
        assert cluster not in {keys["admin"], keys[f"sv_{host}"]}, ("reused age identity", host)
    for package in workloads:
        probes = {package / "secrets/probe.sops.yaml"} if cluster else set()
        for path in package.rglob("*"):
            if path.suffix not in {".yaml", ".yml", ".json"} or not path.is_file():
                continue
            for item in documents(path.read_text(), path):
                is_secret = isinstance(item, dict) and item.get("kind") == "Secret"
                assert path.name.endswith(".sops.yaml") == is_secret, ("expected .sops.yaml Secret", path)
                if is_secret:
                    check_secret(item, recipients, path)
                    probes.add(path)
        for path in probes:
            probe = subprocess.check_output([
                "sops", "encrypt", "--filename-override", str(path.relative_to(tree)),
                "--input-type", "json", "--output-type", "json", "/dev/stdin",
            ], input='{"kind":"Secret","data":{"a":"YQ=="},"stringData":{"b":"b"}}', text=True)
            check_secret(json.loads(probe), recipients, path)
    return recipients


def check_host(tree, host, bootstrap):
    base = tree / "hosts" / host / "kubernetes"
    infra = base / "infrastructure"
    workloads = set(packages(base / "workloads"))
    assert {p.name for p in base.iterdir()} <= {"README.md", "infrastructure", "workloads"}
    for package in [infra, *workloads]:
        validate_inputs(package, tree / "kubernetes" / "bases")
    recipients = check_workload_secrets(tree, host, workloads)
    # Reserve the runtime bootstrap identity even before cluster enrollment.
    owners = {("", "Secret", "flux-system", "sops-age"): "flux-sops-age.service"}
    owners["", "Secret", "flux-system", "nixos-oci-tls"] = "flux-oci-tls.service"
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
            if item["kind"] == "Secret" and path in workloads:
                check_secret(item, recipients, path)
                assert spec.get("serviceAccountName"), ("missing scoped publisher", path)
                assert spec.get("decryption") == {"provider": "sops", "secretRef": {"name": "sops-age"}}, (
                    "missing workload decryption", path)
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
