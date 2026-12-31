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
    ([.spec.template.spec.containers[] | select(.name == "agent") | .env[]] as $env |
      def setting($key): [$env[] | select(.name == $key) | .value];
      setting("WOODPECKER_MAX_WORKFLOWS") == ["1"] and
      setting("WOODPECKER_BACKEND_K8S_RUNTIME_CLASS_ALLOW_FROM_STEP") == ["true"] and
      setting("WOODPECKER_BACKEND_K8S_SERVICE_ACCOUNT_NAME_ALLOW_FROM_STEP") == ["true"])'

echo "Checking effective webhook mutation and denials as the scheduler"
probe() {
  k3s kubectl -n woodpecker-builds --as=system:serviceaccount:woodpecker-system:woodpecker-agent \
    create --dry-run=server -f - -o json
}
deny() {
  local result
  if result=$(jq "$1" <<<"$pod" | probe 2>&1); then
    echo "Expected denial from $2" >&2; return 1
  fi
  grep -Fq "$2" <<<"$result" || {
    echo "$result" >&2; return 1
  }
}
images=$(k3s kubectl get clusterpolicy.kyverno.io restrict-image-registry-in-builds -o json |
  jq -ec '.spec.rules[] | select(.name=="validate-registry").validate.foreach[0].deny.conditions.all[0].value')
clone=$(jq -er '.[] | select(startswith("localhost:5000/woodpecker-plugin-git@sha256:"))' <<<"$images")
init=$(jq -er '.[] | select(startswith("localhost:5000/woodpecker-workspace-init@sha256:"))' <<<"$images")
pod=$(jq -cn --arg clone "$clone" '
  {allowPrivilegeEscalation:false,capabilities:{drop:["ALL"]}} as $security |
  {apiVersion:"v1",kind:"Pod",metadata:{name:"ci-admission-probe"},spec:{
    runtimeClassName:"runsc",serviceAccountName:"woodpecker-build-step",automountServiceAccountToken:false,
    securityContext:{runAsNonRoot:true,runAsUser:1000,seccompProfile:{type:"RuntimeDefault"}},
    initContainers:[{name:"init-clone",image:"busybox:stable-musl",imagePullPolicy:"Always",securityContext:$security}],
    containers:[{name:"clone",image:$clone,imagePullPolicy:"IfNotPresent",securityContext:$security}]}}')
probe <<<"$pod" | jq -e --arg init "$init" '
  .spec.initContainers[0] | .image==$init and .imagePullPolicy=="IfNotPresent"'
deny '.spec.runtimeClassName="runc-kvm"' require-runsc
deny '.spec.serviceAccountName="default"' require-build-identity
deny '.spec.automountServiceAccountToken=true' require-build-identity
deny '.spec.containers[0].image="localhost/unapproved:latest"' validate-registry
deny '.spec.initContainers[0].image="busybox:latest"' validate-registry
