"""Cross-check the packaged native policy against the server and smoke workflow.

The woodpecker-integration VM exercises CEL with the pinned Kubernetes API.
"""
import json
import re
import sys
from pathlib import Path

import yaml

source, workflow, image_env = sys.argv[1:]
items = json.loads(Path(source).read_text())["items"]
assert len(items) == 4
validation, = [p["spec"] for p in items if p["kind"] == "ValidatingAdmissionPolicy"]
mutation, = [p["spec"] for p in items if p["kind"] == "MutatingAdmissionPolicy"]
allowed, = [json.loads(v["expression"]) for v in validation["variables"] if v["name"] == "images"]
assert len(allowed) == len(set(allowed)) == 5
assert all(re.fullmatch(r"localhost:5000/[a-z0-9./-]+@sha256:[0-9a-f]{64}", ref) for ref in allowed)
workspace, = [ref for ref in allowed if ref.startswith("localhost:5000/woodpecker-workspace-init@sha256:")]
clone, = [ref for ref in allowed if ref.startswith("localhost:5000/woodpecker-plugin-git@sha256:")]
rewrite, = mutation["mutations"]
assert json.dumps(workspace) in rewrite["applyConfiguration"]["expression"]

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
