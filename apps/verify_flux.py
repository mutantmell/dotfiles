"""Read-only probes shared by the upgrade VM and workstation verifier."""
import json

# Decode the latest Helm release on the host. Only project the fields needed
# for verification, never the release archive, other values or rendered objects.
OPERATOR_QUERY = r"""(
set -euo pipefail
get() { k3s kubectl --request-timeout=15s -n flux-system get "$@"; }
printf '['
k3s kubectl --request-timeout=15s -n kube-system get helmchart.helm.cattle.io/flux-operator -o json
printf ','
(
  get secret -l owner=helm,name=flux-operator -o json |
    jq -er '.items | max_by(.metadata.labels.version | tonumber) | .data.release' |
    base64 -d | base64 -d | gzip -dc |
    jq -ce '{version, status: .info.status, chart: .chart.metadata.version,
             bootstrap: (.config.nixBootstrap | {version, hash}),
             image: (.config.image | {repository, tag})}'
) 2>/dev/null || { echo 'Cannot read latest Flux Operator Helm release' >&2; exit 1; }
printf ','
get fluxinstance/flux -o json
printf ','
get deployments,pods -o json
printf ','
k3s kubectl --request-timeout=15s -n kube-system get job/helm-install-flux-operator -o json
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
    chart, latest, instance, workloads, job = snapshot
    values = json.loads(chart["spec"]["valuesContent"])
    require(values["nixBootstrap"] == release["chart"], "HelmChart version/hash differs")
    operator = "ghcr.io/controlplaneio-fluxcd/flux-operator"
    digest = release["operator"]["digest"]
    require(values["image"]["repository"] == operator and values["image"]["tag"].endswith("@" + digest),
            "HelmChart Operator image differs")
    require(latest["status"] == "deployed", f"Helm revision {latest['version']} is {latest['status']}")
    require(latest["chart"] == release["chart"]["version"] and latest["bootstrap"] == release["chart"],
            "deployed Helm revision has a different chart version or hash")
    require(latest["image"] == values["image"], "deployed Helm revision has a different Operator image")
    for resource in (chart, job):
        active = {c["type"] for c in resource.get("status", {}).get("conditions", []) if c["status"] == "True"}
        require(not resource["metadata"].get("deletionTimestamp") and not active.intersection({"Failed", "FailureTarget"}),
                f"{resource['kind']} is failing or being replaced")
        if resource is job:
            require("Complete" in active, "waiting for the Flux Operator installer Job")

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
