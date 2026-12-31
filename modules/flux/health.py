"""Sample the Flux bootstrap and let systemd expose persistent failures."""
import json
import os
import subprocess
import sys
import time
from pathlib import Path


def get(namespace, resources):
    raw = subprocess.check_output(
        ["kubectl", "--request-timeout=10s", "-n", namespace, "get", *resources,
         "--ignore-not-found", "-o", "json"], timeout=25)
    if not raw.strip():
        return {}
    data = json.loads(raw)
    return {item["kind"]: item for item in data.get("items", [data])}


def condition(obj, kind):
    return next((c for c in obj.get("status", {}).get("conditions", [])
                 if c["type"] == kind and c["status"] == "True"), {})


def terminal(objects):
    for obj in objects.values():
        for kind in ("Stalled", "Failed", "FailureTarget"):
            issue = condition(obj, kind)
            if issue:
                return 0, f"{obj['kind']} {kind}: {issue.get('reason', '')}"

    return None


def check(target, objects):
    failure = terminal(objects)
    if failure:
        return failure
    grace = target["graceSeconds"]
    deadline = target["convergenceSeconds"]
    required = ["HelmChart", "Job", "Deployment", "FluxInstance", "FluxReport"]
    if target["source"]:
        required.extend(["OCIRepository", "Kustomization"])
    for kind in required:
        obj = objects.get(kind)
        if not obj or obj["metadata"].get("deletionTimestamp"):
            return deadline, f"waiting for {kind}"
        if kind in ("FluxInstance", "FluxReport", "OCIRepository", "Kustomization"):
            ready = condition(obj, "Ready")
            if obj["spec"].get("suspend") or not ready:
                return deadline, f"{kind} not Ready"
            # The report is output. Publishing its own spec advances generation
            # after the Operator computed the Ready condition for this sample.
            observed = ready.get("observedGeneration", obj["status"].get("observedGeneration"))
            if kind != "FluxReport" and observed != obj["metadata"]["generation"]:
                return deadline, f"{kind} has not observed its current generation"

    chart = json.loads(objects["HelmChart"]["spec"]["valuesContent"])
    if chart.get("nixBootstrap") != target["chart"] or not condition(objects["Job"], "Complete"):
        return deadline, "waiting for the selected Helm chart and installer Job"

    deployment = objects["Deployment"]
    status = deployment.get("status", {})
    containers = deployment["spec"]["template"]["spec"]["containers"]
    if (deployment["metadata"]["labels"]["helm.sh/chart"] != "flux-operator-" + target["chart"]["version"]
            or not any(c["name"] == "manager" and c["image"] == target["image"] for c in containers)):
        return deadline, "waiting for the selected Operator version"
    replicas = deployment["spec"]["replicas"]
    if (not replicas or status.get("observedGeneration") != deployment["metadata"]["generation"]
            or any(status.get(k) != replicas for k in ("availableReplicas", "updatedReplicas", "replicas"))):
        return grace, "Operator Deployment unavailable"

    version = objects["FluxInstance"]["status"].get("lastAppliedRevision", "").split("@")[0]
    if version.removeprefix("v") != target["distribution"]:
        return deadline, f"waiting for Flux {target['distribution']}"
    report = objects["FluxReport"]["spec"]
    ready = {c["name"] for c in report.get("components", []) if c["ready"]}
    missing = sorted(set(target["components"]) - ready)
    if missing:
        return grace, f"controllers unavailable: {', '.join(missing)}"
    for reconciler in report.get("reconcilers", []):
        failing = reconciler.get("stats", {}).get("failing", 0)
        if failing:
            return grace, f"{reconciler['kind']}: {failing} failing"

    if target["source"]:
        expected = json.loads(Path(target["source"]).read_text())["spec"]
        source = objects["OCIRepository"]
        revision = source["status"].get("artifact", {}).get("revision", "")
        root = objects["Kustomization"]
        if (source["spec"]["url"] != expected["url"] or source["spec"]["ref"] != expected["ref"]
                or not revision.endswith(expected["ref"]["digest"])
                or root["spec"]["sourceRef"] != {"kind": "OCIRepository", "name": "nixos"}
                or root["status"].get("lastAppliedRevision") != revision):
            return deadline, f"waiting for infrastructure at {expected['ref']['digest']}"
    return None


def result(issue, marker, now):
    if issue is None:
        marker.unlink(missing_ok=True)
        print("Flux healthy")
        return 0
    delay, reason = issue
    # Never reset the deadline because a different symptom appeared.
    due = min(now + delay, float(marker.read_text())) if marker.exists() else now + delay
    marker.write_text(str(due))
    if now >= due:
        print(f"Flux unhealthy: {reason}")
        return 1
    print(f"Flux converging: {reason} ({int(due - now)}s remaining)")
    return 0


if __name__ == "__main__":
    path = Path(sys.argv[1])
    target = json.loads(path.read_text())
    resources = ["deployment/flux-operator", "fluxinstance/flux", "fluxreport/flux"]
    if target["source"]:
        resources += ["ocirepository/nixos", "kustomization.kustomize.toolkit.fluxcd.io/infrastructure"]
    objects = {}
    try:
        objects = get("kube-system", ["helmchart.helm.cattle.io/flux-operator", "job/helm-install-flux-operator"])
        objects.update(get("flux-system", resources))
        issue = check(target, objects)
    except (subprocess.SubprocessError, KeyError, ValueError, TypeError) as error:
        # A failed Helm install can leave the Flux APIs unavailable.
        issue = terminal(objects) or (target["graceSeconds"], f"cannot read Flux state: {error}")
    marker = Path(os.environ["RUNTIME_DIRECTORY"]) / path.name
    sys.exit(result(issue, marker, time.monotonic()))
