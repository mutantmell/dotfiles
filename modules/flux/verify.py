"""Verify the bootstrap once after a NixOS activation."""
import fcntl
import json
import subprocess
import sys
import time
from pathlib import Path


def get(namespace, resources, deadline):
    raw = subprocess.check_output(
        ["kubectl", "--request-timeout=10s", "-n", namespace, "get", *resources,
         "--ignore-not-found", "-o", "json"], timeout=max(0.01, min(25, deadline - time.monotonic())))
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
                return f"{obj['kind']} {kind}: {issue.get('reason', '')}"

    return None


def check(target, objects):
    failure = terminal(objects)
    if failure:
        return failure
    required = ["HelmChart", "Job", "Deployment", "FluxInstance"]
    if target["source"]:
        required.extend(["OCIRepository", "Kustomization"])
    for kind in required:
        obj = objects.get(kind)
        if not obj or obj["metadata"].get("deletionTimestamp"):
            return f"waiting for {kind}"
        if kind in ("FluxInstance", "OCIRepository", "Kustomization"):
            ready = condition(obj, "Ready")
            if obj["spec"].get("suspend") or not ready:
                return f"{kind} not Ready"
            observed = ready.get("observedGeneration", obj["status"].get("observedGeneration"))
            if observed != obj["metadata"]["generation"]:
                return f"{kind} has not observed its current generation"

    chart = json.loads(objects["HelmChart"]["spec"]["valuesContent"])
    if chart.get("nixBootstrap") != target["chart"] or not condition(objects["Job"], "Complete"):
        return "waiting for the selected Helm chart and installer Job"

    deployment = objects["Deployment"]
    status = deployment.get("status", {})
    containers = deployment["spec"]["template"]["spec"]["containers"]
    if (deployment["metadata"]["labels"]["helm.sh/chart"] != "flux-operator-" + target["chart"]["version"]
            or not any(c["name"] == "manager" and c["image"] == target["image"] for c in containers)):
        return "waiting for the selected Operator version"
    replicas = deployment["spec"]["replicas"]
    if (not replicas or status.get("observedGeneration") != deployment["metadata"]["generation"]
            or any(status.get(k) != replicas for k in ("availableReplicas", "updatedReplicas", "replicas"))):
        return "Operator Deployment unavailable"

    version = objects["FluxInstance"]["status"].get("lastAppliedRevision", "").split("@")[0]
    if version.removeprefix("v") != target["distribution"]:
        return f"waiting for Flux {target['distribution']}"
    if target["source"]:
        expected = json.loads(Path(target["source"]).read_text())["spec"]
        source = objects["OCIRepository"]
        revision = source["status"].get("artifact", {}).get("revision", "")
        root = objects["Kustomization"]
        if (source["spec"]["url"] != expected["url"] or source["spec"]["ref"] != expected["ref"]
                or not revision.endswith(expected["ref"]["digest"])
                or root["spec"]["sourceRef"] != {"kind": "OCIRepository", "name": "nixos"}
                or root["status"].get("lastAppliedRevision") != revision):
            return f"waiting for infrastructure at {expected['ref']['digest']}"
    return None


def sample(target, deadline):
    resources = ["deployment/flux-operator", "fluxinstance/flux"]
    if target["source"]:
        resources += ["ocirepository/nixos", "kustomization.kustomize.toolkit.fluxcd.io/infrastructure"]
    objects = {}
    try:
        objects = get("kube-system", ["helmchart.helm.cattle.io/flux-operator", "job/helm-install-flux-operator"], deadline)
        objects.update(get("flux-system", resources, deadline))
        return check(target, objects)
    except (subprocess.SubprocessError, KeyError, ValueError, TypeError) as error:
        # A failed Helm install can leave the Flux APIs unavailable.
        return terminal(objects) or f"cannot read Flux state: {error}"


def wait_for_switch():
    # The pinned switch-to-configuration scans for failed units before exit.
    # Wait for its exclusive lock, releasing ours before any Kubernetes work.
    # At boot the file does not exist yet.
    try:
        with open("/run/nixos/switch-to-configuration.lock", "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_SH)
    except FileNotFoundError:
        pass


def verify(target):
    deadline = time.monotonic() + target["timeoutSeconds"]
    reason = "verification deadline exceeded"
    # A previous release's failure conditions may remain visible until
    # Kubernetes consumes the new inputs. Give the new activation its window.
    while time.monotonic() < deadline:
        issue = sample(target, deadline)
        remaining = deadline - time.monotonic()
        if issue is None and remaining >= 0:
            print("Flux bootstrap verified")
            return 0
        reason = issue or "verification deadline exceeded"
        if remaining > 0:
            print(f"Flux converging: {reason} ({int(remaining)}s remaining)")
            time.sleep(min(remaining, target["intervalSeconds"]))
    # A newer activation can supersede an in-flight verification.
    wait_for_switch()
    print(f"Flux verification failed: {reason}")
    return 1


if __name__ == "__main__":
    wait_for_switch()
    sys.exit(verify(json.loads(Path(sys.argv[1]).read_text())))
