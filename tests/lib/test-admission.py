"""Exercise the generated Erebonia admission policies with the pinned Kyverno CLI."""
import json
import subprocess
import sys
from pathlib import Path

import yaml

source, workflow, image_env = sys.argv[1:]
policies = Path("policies")
policies.mkdir()
for policy in json.loads(Path(source).read_text())["items"]:
    name = policy["metadata"]["name"]
    (policies / f"{name}.yaml").write_text(yaml.safe_dump(policy))
    if name == "restrict-image-registry-in-builds":
        validation = policy["spec"]["rules"][0]["validate"]
        allowed = validation["foreach"][0]["deny"]["conditions"]["all"][0]["value"]
        workspace, = [ref for ref in allowed if ref.startswith("localhost:5000/woodpecker-workspace-init@sha256:")]
        clone, = [ref for ref in allowed if ref.startswith("localhost:5000/woodpecker-plugin-git@sha256:")]

# The manual probe must exercise the CA-enabled plugin and the actual CI toolchain.
server = dict(line.split("=", 1) for line in Path(image_env).read_text().splitlines())
assert server["WOODPECKER_DEFAULT_CLONE_PLUGIN"] == clone
assert server["WOODPECKER_PLUGINS_TRUSTED_CLONE"] == clone + ",plugin-git"
variables = dict(pair.split(":", 1) for pair in server["WOODPECKER_ENVIRONMENT"].split(","))
smoke = yaml.safe_load(Path(workflow).read_text())
for step in smoke["clone"] + smoke["steps"]:
    expression = step["image"]
    assert expression.startswith("${") and expression.endswith("}")
    key, fallback = expression[2:-1].split(":-", 1)
    assert fallback.startswith("unconfigured.invalid/") and fallback not in allowed
    step["image"] = variables[key]
toolchain, = [ref for ref in allowed if ref.startswith("localhost:5000/dotfiles-ci-nix@sha256:")]
assert [step["image"] for step in smoke["clone"]] == [clone]
assert [step["image"] for step in smoke["steps"]] == [toolchain]

# Woodpecker pipeline/backend/kubernetes/pod.go, podInitContainer.
init = {
    "name": "init-clone",
    "image": "busybox:stable-musl",
    "imagePullPolicy": "Always",
    "args": ["mkdir", "-p", "/woodpecker/src"],
}
pinned = dict(init, image=workspace, imagePullPolicy="IfNotPresent")


def admit(initializers, image=clone, namespace="woodpecker-builds", reject=None, **overrides):
    spec = {"runtimeClassName": "runsc", "containers": [{"name": "clone", "image": image}]}
    spec["serviceAccountName"] = "woodpecker-build-step"
    spec.update(overrides)
    if initializers:
        spec["initContainers"] = initializers
    pod = {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "build", "namespace": namespace}, "spec": spec}
    Path("pod.yaml").write_text(yaml.safe_dump(pod))
    output = Path("mutated.yaml")
    output.unlink(missing_ok=True)
    result = subprocess.run(
        ["./kyverno", "apply", "policies", "-r", "pod.yaml", "-o", str(output)],
        check=False, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    if reject:
        assert result.returncode == 1 and f"{reject} validation " in result.stdout, result.stdout
        assert "fail: 1, warn: 0, error: 0" in result.stdout, result.stdout
        return
    assert result.returncode == 0, result.stdout
    if output.exists() and output.stat().st_size:
        return next(yaml.safe_load_all(output.read_text()))["spec"]
    return spec


assert admit([init])["initContainers"] == [pinned]
assert admit([init, dict(init, name="init-build")])["initContainers"] == [pinned, dict(pinned, name="init-build")]
assert admit([pinned])["initContainers"] == [pinned]
assert admit([init], namespace="default")["initContainers"] == [init]
admit([])
admit([dict(init, name="unrelated")], reject="validate-registry")
admit([dict(init, image="busybox:latest")], reject="validate-registry")
admit([dict(pinned, image="localhost:5000/woodpecker-workspace-init:1")], reject="validate-registry")
admit([dict(init, imagePullPolicy="IfNotPresent")], reject="validate-registry")
admit([init], image=init["image"], reject="validate-registry")
admit([], image=clone.replace("localhost:5000/", "localhost/"), reject="validate-registry")
admit([], runtimeClassName="runc-kvm", reject="require-runsc")
admit([], serviceAccountName="default", reject="require-build-identity")
admit([], automountServiceAccountToken=True, reject="require-build-identity")
admit([], automountServiceAccountToken=False, volumes=[{"name": "workspace", "emptyDir": {}}])
admit([], volumes=[
    {"name": "workspace", "emptyDir": {}},
    {"name": "credentials", "projected": {"sources": [{"serviceAccountToken": {"path": "token"}}]}},
], reject="require-build-identity")
