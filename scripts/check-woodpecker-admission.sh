#!/usr/bin/env bash
# Read-only checks on the local k3s server while the Kubernetes lane is drained.
set -euo pipefail

echo "Checking the build policies and bindings"
validation=$(k3s kubectl get validatingadmissionpolicy woodpecker-builds -o json)
jq -e '.spec.failurePolicy == "Fail" and .metadata.generation == .status.observedGeneration and
  (.status.typeChecking.expressionWarnings | length) == 0' <<<"$validation"
k3s kubectl get validatingadmissionpolicybinding woodpecker-builds -o json |
  jq -e '.spec.policyName == "woodpecker-builds" and .spec.validationActions == ["Deny"]'
k3s kubectl get mutatingadmissionpolicy pin-woodpecker-workspace-init -o json |
  jq -e '.spec.failurePolicy == "Fail"'
k3s kubectl get mutatingadmissionpolicybinding pin-woodpecker-workspace-init -o json |
  jq -e '.spec.policyName == "pin-woodpecker-workspace-init"'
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

echo "Checking effective mutation and denials as the scheduler"
probe() {
  k3s kubectl -n woodpecker-builds --as=system:serviceaccount:woodpecker-system:woodpecker-agent \
    create --dry-run=server -f - -o json
}
deny() {
  local result
  if result=$(jq "$1" <<<"$pod" | probe 2>&1); then
    echo "Expected denial from $2" >&2; return 1
  fi
  if ! grep -Fq "ValidatingAdmissionPolicy 'woodpecker-builds'" <<<"$result" || ! grep -Fq "$2" <<<"$result"; then
    echo "$result" >&2; return 1
  fi
}
images=$(jq -ec '.spec.variables[] | select(.name=="images").expression | fromjson' <<<"$validation")
jq -e 'length == 5 and (unique | length) == 5 and all(.[]; test("^localhost:5000/[a-z0-9./-]+@sha256:[0-9a-f]{64}$"))' <<<"$images"
clone=$(jq -er '.[] | select(startswith("localhost:5000/woodpecker-plugin-git@sha256:"))' <<<"$images")
init=$(jq -er '.[] | select(startswith("localhost:5000/woodpecker-workspace-init@sha256:"))' <<<"$images")
pod=$(jq -cn --arg clone "$clone" '
  {allowPrivilegeEscalation:false,capabilities:{drop:["ALL"]}} as $security |
  {apiVersion:"v1",kind:"Pod",metadata:{name:"ci-admission-probe"},spec:{
    runtimeClassName:"runsc",serviceAccountName:"woodpecker-build-step",automountServiceAccountToken:false,
    securityContext:{runAsNonRoot:true,runAsUser:1000,seccompProfile:{type:"RuntimeDefault"}},
    initContainers:[{name:"init-clone",image:"busybox:stable-musl",imagePullPolicy:"Always",args:["mkdir","-p","/woodpecker/src"],securityContext:$security}],
    containers:[{name:"clone",image:$clone,imagePullPolicy:"IfNotPresent",securityContext:$security}]}}')
# Preserve all non-image fields, handle multiple initializers and accept a
# second pass over an already-pinned helper without adding another entry.
helpers=$(jq '.spec.initContainers += [(.spec.initContainers[0] | .name="init-build")]' <<<"$pod" | probe)
jq -e --arg init "$init" '
  .spec.initContainers |
    map(.name) == ["init-clone","init-build"] and
    all(.[]; .image==$init and .imagePullPolicy=="IfNotPresent" and
      .args==["mkdir","-p","/woodpecker/src"] and .securityContext.allowPrivilegeEscalation==false)' <<<"$helpers"
jq --arg init "$init" '.spec.initContainers[0] += {image:$init,imagePullPolicy:"IfNotPresent"}' <<<"$pod" |
  probe | jq -e --arg init "$init" '.spec.initContainers | length == 1 and .[0].image==$init'
jq 'del(.spec.initContainers, .spec.automountServiceAccountToken)' <<<"$pod" |
  probe | jq -e '.spec | (.initContainers | length) == 0 and (.volumes | length) == 0'
deny '.spec.runtimeClassName="runc-kvm"' "Build pods must use runsc"
deny 'del(.spec.runtimeClassName)' "Build pods must use runsc"
deny '.spec.serviceAccountName="default"' "Build pods must use the tokenless"
deny '.spec.automountServiceAccountToken=true' "Build pods must use the tokenless"
deny '.spec.volumes=[{name:"token",projected:{sources:[{serviceAccountToken:{path:"token"}}]}}]' "Build pods must use the tokenless"
deny '.spec.containers[0].image="busybox:stable-musl"' "Build pods must use approved"
deny '.spec.containers[0].image |= sub("^localhost:5000/"; "localhost/")' "Build pods must use approved"
deny '.spec.initContainers[0].image="localhost:5000/woodpecker-workspace-init:1"' "Build pods must use approved"
deny '.spec.containers[0].image="localhost/unapproved:latest"' "Build pods must use approved"
deny '.spec.initContainers[0].image="busybox:latest"' "Build pods must use approved"
deny '.spec.initContainers[0].name="unrelated"' "Build pods must use approved"
deny '.spec.initContainers[0].imagePullPolicy="IfNotPresent"' "Build pods must use approved"
