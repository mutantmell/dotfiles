"""Check the actual k3s inputs, Helm hooks and embedded distribution offline."""
import json
import re
import subprocess
import sys
from pathlib import Path

import jsonschema
import yaml

pins, manifest, op, chart, chart_only, old_pins, previous, old_chart, approval = sys.argv[1:]
registry = json.loads(Path(pins).read_text())
operator = registry["operator"]
flux = registry["flux"]
controllers = flux["controllers"]
digest = re.compile("sha256:[a-f0-9]{64}")

assert sorted(controllers) == sorted(yaml.safe_load(Path(approval).read_text())["controllers"])
assert re.fullmatch(r"\d+\.\d+\.\d+", flux["version"])
for pin in registry["charts"].values():
    assert re.fullmatch(r"v?\d+\.\d+\.\d+", pin["version"]), pin
    assert re.fullmatch(r"sha256-[A-Za-z0-9+/]{43}=", pin["hash"]), pin
for name, pin in registry["woodpecker"].items():
    assert digest.fullmatch(pin["imageDigest"]), pin
    assert re.fullmatch(r"sha256-[A-Za-z0-9+/]{43}=", pin["hash"]), pin
assert operator["layer"] in [l["digest"] for l in json.loads(Path(manifest).read_text())["layers"]]
embedded = yaml.safe_load(Path("embedded.yaml").read_text())
images = {i["name"]: i["digest"] for i in embedded["images"]}


def image_name(pin):
    return pin["registry"] + "/" + pin["repository"]


assert image_name(flux["namespace"]) == "ghcr.io/fluxcd"
for name, pin in controllers.items():
    assert image_name(pin) == "ghcr.io/fluxcd/" + name
    assert digest.fullmatch(pin["digest"]) and images[image_name(pin)] == pin["digest"], name


def image_refs(obj):
    if isinstance(obj, list):
        for item in obj:
            yield from image_refs(item)
    elif isinstance(obj, dict):
        for key, value in obj.items():
            if key == "image" and isinstance(value, str):
                yield value
            else:
                yield from image_refs(value)


def inputs(source):
    res, instance = yaml.safe_load(Path(source).read_text())["items"]
    assert res["kind"] == "HelmChart"
    name = res["metadata"]["name"]
    spec = res["spec"]
    assert spec["chart"] == "https://%{KUBERNETES_API}%/static/charts/" + name + ".tgz"
    values = json.loads(spec["valuesContent"])
    identity = values.pop("nixBootstrap")
    spec["valuesContent"] = values
    return identity, (res, instance)


def render(source, package, pins):
    identity, (res, instance) = inputs(source)
    spec = res["spec"]
    values = dict(spec["valuesContent"], nixBootstrap=identity)
    operator = pins["operator"]
    flux = pins["flux"]
    controllers = flux["controllers"]
    expected = [image_name(operator["image"]) + ":v" + operator["version"] + "@" + operator["image"]["digest"]]
    output = subprocess.check_output(
        ["helm", "template", res["metadata"]["name"], package, "-n", spec["targetNamespace"], "-f", "-"],
        input=json.dumps(values), text=True,
    )
    docs = [doc for doc in yaml.safe_load_all(output) if doc]
    # Include installation hooks and init containers.
    refs = list(image_refs(docs))
    assert sorted(refs) == sorted(expected), refs
    assert all(digest.fullmatch(ref.split("@")[-1]) for ref in refs)
    crd, = [doc for doc in docs if doc["metadata"]["name"] == "fluxinstances.fluxcd.controlplane.io"]
    schema, = [v["schema"]["openAPIV3Schema"] for v in crd["spec"]["versions"]
               if v["served"] and instance["apiVersion"] == crd["spec"]["group"] + "/" + v["name"]]
    jsonschema.Draft4Validator(schema).validate(instance)
    assert instance["kind"] == "FluxInstance"
    assert "sync" not in instance["spec"]
    assert instance["spec"]["components"] == sorted(controllers)
    patch, = instance["spec"]["kustomize"]["patches"]
    assert json.loads(patch["patch"]) == [{
        "op": "replace", "path": "/subjects",
        "value": [{"kind": "ServiceAccount", "name": name, "namespace": "flux-system"} for name in sorted(controllers)],
    }]
    assert instance["spec"]["distribution"] == {"registry": "ghcr.io/fluxcd", "version": flux["version"]}
    assert identity == {k: pins["charts"]["flux-operator"][k] for k in ("version", "hash")}
    return identity, (res, instance)


current, resources = render(op, chart, registry)
old, _ = render(previous, old_chart, json.loads(Path(old_pins).read_text()))
# Isolate chart identity in the k3s inputs without requiring the old chart
# to understand the new release's values or FluxInstance schema.
comparison, before = inputs(chart_only)
assert resources == before
assert comparison == old == flux["comparisonChart"]
