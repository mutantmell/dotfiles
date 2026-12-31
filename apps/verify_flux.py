"""Read-only probes shared by the upgrade VM and workstation verifier."""
import json

# Only metadata labels of the Helm history cross SSH. Never copy the kubeconfig
# or serialize Helm Secrets (which include the complete release).
OPERATOR_QUERY = r"""(
set -eu
get() { k3s kubectl --request-timeout=15s -n flux-system get "$@"; }
printf '['
k3s kubectl --request-timeout=15s -n kube-system get helmchart.helm.cattle.io/flux-operator -o json
printf ','
get secret -l owner=helm,name=flux-operator -o jsonpath-as-json='{.items[*].metadata.labels}'
printf ','
get fluxinstance/flux -o json
printf ','
get deployments,pods -o json
printf ']'
)"""


def require(ok: bool, description: str) -> None:
    if not ok:
        raise ValueError(description)


def ready(obj: dict) -> None:
    meta = obj["metadata"]
    status = obj.get("status", {})
    message = f"{obj['kind']}/{meta['name']} has no current Ready condition"
    require(not meta.get("deletionTimestamp") and not obj["spec"].get("suspend"), message)
    for condition in status.get("conditions", []):
        if condition["type"] == "Ready" and condition["status"] == "True":
            observed = condition.get("observedGeneration", status.get("observedGeneration"))
            require(observed == meta["generation"], message)
            return
    raise ValueError(message)


def verify_operator(snapshot: list, release: dict) -> int:
    chart, history, instance, workloads = snapshot
    values = json.loads(chart["spec"]["valuesContent"])
    require(values["nixBootstrap"] == release["chart"], "HelmChart version/hash differs")
    operator = "ghcr.io/controlplaneio-fluxcd/flux-operator"
    digest = release["operator"]["digest"]
    require(values["image"]["repository"] == operator and values["image"]["tag"].endswith("@" + digest),
            "HelmChart Operator image differs")
    require(bool(history), "missing Helm release history")
    latest = max(history, key=lambda entry: int(entry["version"]))
    require(latest["status"] == "deployed", f"Helm revision {latest['version']} is {latest['status']}")

    ready(instance)
    version = release["distribution"]
    require(instance["spec"]["distribution"]["version"] == version and
            instance["status"].get("lastAppliedRevision", "").split("@")[0].removeprefix("v") == version,
            f"FluxInstance has not applied {version}")
    require(sorted(instance["spec"]["components"]) == sorted(release["controllerDigests"]),
            "FluxInstance controller selection differs")

    refs = {name: f"ghcr.io/fluxcd/{name}@{pin}" for name, pin in release["controllerDigests"].items()}
    refs["flux-operator"] = operator + "@" + digest
    items = workloads["items"]
    deployments = {d["metadata"]["name"]: d for d in items if d["kind"] == "Deployment"}
    for name, ref in refs.items():
        require(name in deployments, f"missing Deployment/{name}")
        deployment = deployments[name]
        meta = deployment["metadata"]
        spec = deployment["spec"]
        status = deployment.get("status", {})
        if name == "flux-operator":
            require(meta["labels"]["helm.sh/chart"] == "flux-operator-" + release["chart"]["version"],
                    "deployed chart version differs")
        replicas = spec["replicas"]
        require(not meta.get("deletionTimestamp") and status.get("observedGeneration") == meta["generation"] and
                replicas > 0 and all(status.get(key) == replicas for key in
                                     ("replicas", "availableReplicas", "updatedReplicas", "readyReplicas")),
                f"Deployment/{name} rollout incomplete")
        labels = spec["selector"]["matchLabels"].items()
        pods = [p for p in items if p["kind"] == "Pod" and not p["metadata"].get("deletionTimestamp")
                and labels <= p["metadata"].get("labels", {}).items()]
        require(len(pods) == replicas, f"waiting for {name} pods")
        for pod in pods:
            containers = pod.get("status", {}).get("containerStatuses", [])
            require(any(c["name"] == "manager" and c["ready"] and c["imageID"] == ref for c in containers),
                    f"{name} manager not ready at {ref}")
    return int(latest["version"])
