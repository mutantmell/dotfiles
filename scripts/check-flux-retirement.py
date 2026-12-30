"""Compare live Flux inventory IDs on stdin with Erebonia's proposed administrative trees."""
import json
import subprocess
import sys
from pathlib import Path

import yaml


def inventory(path):
    rendered = subprocess.check_output(["kustomize", "build", path], text=True)
    for obj in yaml.safe_load_all(rendered):
        meta = obj["metadata"]
        group = obj["apiVersion"].rpartition("/")[0]
        yield "_".join((meta.get("namespace", ""), meta["name"], group, obj["kind"]))


def check(live, proposed):
    errors = []
    removed = set()
    tracked = set()
    for parent, desired in proposed.items():
        entries = live.get(parent, {}).get("status", {}).get("inventory", {}).get("entries")
        if not entries:
            errors.append(f"{parent} has no live inventory")
            continue
        current = {entry["id"] for entry in entries}
        tracked.update(current)
        for key in sorted(current - desired):
            print(f"{parent} would drop {key}")
            removed.add(key)
    children = {key.split("_")[1] for key in removed if key.endswith("_Kustomization")}
    # Registration plus grant removal is safe only after policy onboarding.
    # Inventory membership cannot establish admission readiness on its own.
    guards = {
        f"_{name}_admissionregistration.k8s.io_{kind}"
        for name in ("protect-flux-publishers", "protect-helm-installer")
        for kind in ("ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding")
    }
    if guards & removed:
        errors.append("Keep the retirement policies and bindings registered")
    if removed and not guards <= tracked:
        errors.append("Deploy and verify retirement policies before withdrawing resources")
    for name, obj in live.items():
        meta = obj["metadata"]
        owner = meta.get("labels", {}).get("kustomize.toolkit.fluxcd.io/name")
        if owner in proposed and f"flux-system_{name}_kustomize.toolkit.fluxcd.io_Kustomization" not in tracked:
            errors.append(f"Inspect {name} left outside the live parent inventories")
        if meta.get("deletionTimestamp"):
            errors.append(f"Wait for {name} to finish terminating")
    for name in sorted(children):
        child = live.get(name, {})
        spec = child.get("spec", {})
        if (
            not spec.get("prune") or spec.get("suspend")
            or spec.get("deletionPolicy", "MirrorPrune") != "MirrorPrune"
            or not spec.get("serviceAccountName", "").startswith("publish-")
        ):
            errors.append(f"Review missing, unscoped, suspended or non-pruning child {name}")
    return errors


if __name__ == "__main__":
    infra = Path(__file__).resolve().parents[1] / "hosts/erebonia/kubernetes/infrastructure"
    proposed = {"infrastructure": set(inventory(infra)), "ci-workloads": set(inventory(infra / "ci"))}
    live = {obj["metadata"]["name"]: obj for obj in json.load(sys.stdin)["items"]}
    problems = check(live, proposed)
    if problems:
        sys.exit("\n".join(problems))
