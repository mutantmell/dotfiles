# KubeVirt v1.8.3 writes the serialized KubeVirtDeploymentConfig after sync.
# A digest-only operator change does not increment the KubeVirt CR generation.
($images | map({key:.name, value:.value}) | from_entries) as $pins |
.status as $s |
($s.observedDeploymentConfig | fromjson? // {}) as $observed |
($s.conditions | map({key:.type, value:.status}) | from_entries) as $conditions |
.metadata.deletionTimestamp == null and
(.metadata.generation > 0) and
$s.observedGeneration == .metadata.generation and
$s.phase == "Deployed" and
$conditions.Available == "True" and
$conditions.Progressing == "False" and
$conditions.Degraded == "False" and
$conditions.Synchronized != "False" and
($s.targetDeploymentID | length) > 0 and
$s.targetDeploymentID == $s.observedDeploymentID and
$observed.virtOperatorImage == $pins.VIRT_OPERATOR_IMAGE and
$observed.virtApiImage == $pins.VIRT_API_IMAGE and
$observed.virtControllerImage == $pins.VIRT_CONTROLLER_IMAGE and
$observed.virtHandlerImage == $pins.VIRT_HANDLER_IMAGE and
$observed.virtLauncherImage == $pins.VIRT_LAUNCHER_IMAGE
