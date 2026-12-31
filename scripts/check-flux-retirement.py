"""Preview Erebonia administrative removals against the current cluster."""
import argparse
import json
import subprocess
import sys
from pathlib import Path

import yaml

scripts = Path(__file__).resolve().parent
catalog = json.loads((scripts / "lib/flux-resources.json").read_text())
registration = "_kustomize.toolkit.fluxcd.io_Kustomization"


def inventory(path):
    rendered = subprocess.check_output(["kustomize", "build", path], text=True)
    for obj in yaml.safe_load_all(rendered):
        meta = obj["metadata"]
        group = obj["apiVersion"].rpartition("/")[0]
        yield "_".join((meta.get("namespace", ""), meta["name"], group, obj["kind"])), obj


def ready(obj):
    status = obj.get("status", {})
    return (
        not obj.get("spec", {}).get("suspend")
        and not obj["metadata"].get("deletionTimestamp")
        and status.get("observedGeneration") == obj["metadata"]["generation"]
        and any(c["type"] == "Ready" and c["status"] == "True" for c in status.get("conditions", []))
    )


def permits_cleanup(objects, account, namespace, group, resource, name):
    subject = {"kind": "ServiceAccount", "namespace": "flux-system", "name": account}
    verbs = set()
    for binding in objects.values():
        if binding["kind"] not in ("RoleBinding", "ClusterRoleBinding") or subject not in binding.get("subjects", []):
            continue
        if binding["metadata"].get("namespace") not in (None, namespace):
            continue
        ref = binding["roleRef"]
        scope = namespace if ref["kind"] == "Role" else ""
        role = objects.get(f"{scope}_{ref['name']}_rbac.authorization.k8s.io_{ref['kind']}", {})
        for rule in role.get("rules", []):
            if (group in rule["apiGroups"] and resource in rule["resources"]
                    and (not rule.get("resourceNames") or name in rule["resourceNames"])):
                verbs.update(rule["verbs"])
    return {"get", "delete"} <= verbs


def check(live, proposed, source, releases):
    errors = []
    removed = set()
    tracked = set()
    revision = source.get("status", {}).get("artifact", {}).get("revision", "")
    digest = source["spec"].get("ref", {}).get("digest")
    if not ready(source) or not digest or not revision.endswith(digest):
        errors.append("Wait for the nixos source to reach its selected digest")
    for parent, desired in proposed.items():
        obj = live.get(parent)
        if not obj or not ready(obj) or not obj["spec"].get("prune") or (
            obj["status"].get("lastAppliedRevision") != revision
            or obj["spec"].get("sourceRef") != {"kind": "OCIRepository", "name": "nixos"}
        ):
            errors.append(f"Verify {parent} is active, pruning and Ready at {revision}")
        entries = (obj or {}).get("status", {}).get("inventory", {}).get("entries")
        if not entries:
            errors.append(f"{parent} has no live inventory")
            continue
        current = {entry["id"] for entry in entries}
        tracked.update(current)
        for key in sorted(current - desired.keys()):
            print(f"{parent} would drop {key}")
            removed.add(key)
    guards = {
        f"_{name}_admissionregistration.k8s.io_{kind}"
        for name in ("protect-flux-publishers", "protect-helm-installer", "protect-flux-registrations")
        for kind in ("ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding")
    }
    if guards & removed:
        errors.append("Keep the retirement policies and bindings registered")
    if removed and not guards <= tracked:
        errors.append("Deploy and verify retirement policies before withdrawing resources")
    # Flux does not reverse dependsOn when pruning. Require a converged
    # generation at each ownership boundary, including when a child is
    # already terminating. Admission dry-runs remain a separate rollout gate.
    native = {
        f"_{name}_admissionregistration.k8s.io_{kind}{suffix}"
        for kind, name in (("ValidatingAdmissionPolicy", "woodpecker-builds"),
                           ("MutatingAdmissionPolicy", "pin-woodpecker-workspace-init"))
        for suffix in ("", "Binding")
    }
    if native & removed:
        errors.append("Keep the native build policies and bindings registered")
    policies = f"flux-system_build-policies{registration}"
    kyverno = f"flux-system_kyverno{registration}"
    if policies in removed and not native <= tracked:
        errors.append("Verify native admission before retiring build-policies")
    if kyverno in removed and (policies in tracked or "build-policies" in live):
        errors.append("Retire build-policies before Kyverno")
    if f"flux-system_kyverno-chart{registration}" in removed and (
        kyverno in tracked or "kyverno" in live or "kyverno" in releases
    ):
        errors.append("Retire Kyverno before its chart source")
    for name, obj in live.items():
        meta = obj["metadata"]
        owner = meta.get("labels", {}).get("kustomize.toolkit.fluxcd.io/name")
        if owner in proposed and f"flux-system_{name}{registration}" not in tracked:
            errors.append(f"Inspect {name} left outside the live parent inventories")
        if meta.get("deletionTimestamp"):
            errors.append(f"Wait for {name} to finish terminating")
    objects = proposed["infrastructure"] | proposed["ci-workloads"]
    for key in sorted(tracked):
        if not key.endswith(registration):
            continue
        name = key.split("_")[1]
        if name in proposed:
            continue
        child = live.get(name, {})
        spec = child.get("spec", {})
        account = spec.get("serviceAccountName", "")
        if (not spec.get("prune") or spec.get("suspend") or not account.startswith("publish-")
                or spec.get("deletionPolicy", "MirrorPrune") != "MirrorPrune"):
            errors.append(f"Review missing, unscoped, suspended or non-pruning child {name}")
            continue
        dedicated_removal = key in removed and f"flux-system_{account}__ServiceAccount" not in objects
        if key in objects and objects[key]["spec"].get("serviceAccountName") != account:
            errors.append(f"Review publisher change for {name}")
        for entry in child.get("status", {}).get("inventory", {}).get("entries", []):
            namespace, item, group, kind = entry["id"].split("_")
            if kind == "HelmRelease":
                release = releases.get(item)
                if not release or release["spec"].get("suspend") or release["metadata"].get("deletionTimestamp"):
                    errors.append(f"Review missing, terminating or suspended HelmRelease {item}")
            resource = catalog["resources"].get(kind)
            if dedicated_removal or resource in catalog["protected_resources"]:
                continue
            if not resource or not permits_cleanup(objects, account, namespace, group, resource, item):
                errors.append(f"Preserve {account} get/delete on {entry['id']} until cleanup completes")
    return errors


def probe(command, namespace, target, policy):
    result = subprocess.run([*command, "-n", namespace, "delete", target, "--dry-run=server", "--wait=false"],
                            check=False, capture_output=True, text=True)
    if not result.returncode or policy not in result.stderr or "denied" not in result.stderr:
        return [f"Expected {policy} to deny deletion of {target}. {result.stderr}"]
    return []


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--context", required=True)
    parser.add_argument("--probe", action="store_true", help="Also verify server-side dry-run admission denials")
    args = parser.parse_args()
    command = ["kubectl", "--context", args.context]

    def get(resource, namespace="flux-system"):
        return json.loads(subprocess.check_output([*command, "-n", namespace, "get", resource, "-o", "json"]))

    infra = scripts.parent / "hosts/erebonia/kubernetes/infrastructure"
    proposed = {"infrastructure": dict(inventory(infra)), "ci-workloads": dict(inventory(infra / "ci"))}
    live = {obj["metadata"]["name"]: obj for obj in get("kustomizations.kustomize.toolkit.fluxcd.io")["items"]}
    releases = get("helmreleases.helm.toolkit.fluxcd.io", "flux-platform")
    problems = check(live, proposed, get("ocirepository.source.toolkit.fluxcd.io/nixos"),
                     {obj["metadata"]["name"]: obj for obj in releases["items"]})
    if args.probe:
        problems += probe(command, "flux-system", "sa/publish-runtimeclasses", "protect-flux-publishers")
        problems += probe(command, "flux-platform", "sa/install-platform", "protect-helm-installer")
    if problems:
        sys.exit("\n".join(problems))
