#!/usr/bin/env bash
# Read-only checks on the local k3s server while the Kubernetes lane is drained.
set -euo pipefail

k3s kubectl wait --for=condition=Ready --timeout=120s clusterpolicies.kyverno.io \
  require-runsc-in-builds pin-woodpecker-workspace-init restrict-image-registry-in-builds

echo "Checking build identity enforcement"
k3s kubectl get clusterpolicies.kyverno.io require-runsc-in-builds -o json |
  jq -e 'any(.spec.rules[];
    .name == "require-build-identity" and .validate.failureAction == "Enforce"
    and any(.match.any[].resources;
      (.namespaces | index("woodpecker-builds")) != null and (.kinds | index("Pod")) != null)
    and .validate.pattern.spec.serviceAccountName == "woodpecker-build-step"
    and .validate.pattern.spec["=(automountServiceAccountToken)"] == false)'
k3s kubectl -n woodpecker-builds get serviceaccount woodpecker-build-step -o json |
  jq -e '.automountServiceAccountToken == false'

echo "Checking effective defaults and limits"
k3s kubectl -n woodpecker-builds get limitrange build-step -o json |
  jq -e '{"cpu":"250m","memory":"256Mi","ephemeral-storage":"256Mi"} as $max |
    .spec.limits |
    any(.[]; .type == "Container" and .max == $max and .default == $max and
      .defaultRequest == {"cpu":"50m","memory":"64Mi","ephemeral-storage":"16Mi"})
    and any(.[]; .type == "Pod" and .max == $max)
    and any(.[]; .type == "PersistentVolumeClaim" and .max.storage == "10G")'
k3s kubectl -n woodpecker-builds get resourcequota builds -o json |
  jq -e '.status.hard == .spec.hard and .status.hard == {
    "pods":"2","limits.cpu":"500m","limits.memory":"512Mi","limits.ephemeral-storage":"512Mi",
    "persistentvolumeclaims":"1","requests.storage":"10G"
  } and .status.used.pods == "0" and .status.used.persistentvolumeclaims == "0"'

echo "Checking scheduler rollout"
k3s kubectl -n woodpecker-system rollout status deploy/woodpecker-agent --timeout=120s
k3s kubectl -n woodpecker-system get deploy/woodpecker-agent -o json |
  jq -e '.spec.replicas == 1 and .spec.strategy.type == "Recreate" and
    .spec.template.spec.serviceAccountName == "woodpecker-agent" and
    [.spec.template.spec.containers[] | select(.name == "agent") | .env[] |
      select(.name == "WOODPECKER_MAX_WORKFLOWS") | .value] == ["1"]'
