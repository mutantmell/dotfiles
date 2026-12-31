"""Resolve a Flux release into reviewed, deterministic bootstrap inputs."""
import argparse
import difflib
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

import yaml

PINS = Path("lib/common/data/flux-releases.json")
OPERATOR = "ghcr.io/controlplaneio-fluxcd/flux-operator"
CHART = "oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator"


def digest(value):
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", value):
        raise ValueError(f"Invalid digest {value!r}")
    return value


def version(value):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value):
        raise argparse.ArgumentTypeError("expected a release version such as 0.66.0")
    return value


def policy(explicit):
    config = Path(os.getenv("XDG_CONFIG_HOME") or Path.home() / ".config")
    candidates = [explicit] if explicit else [
        config / "containers/policy.json", Path("/etc/containers/policy.json"),
        Path(os.environ["FLUX_DEFAULT_POLICY"]),
    ]
    for path in candidates:
        if explicit or path.exists() or path.is_symlink():
            if not path.is_file() or not os.access(path, os.R_OK):
                raise ValueError(f"Cannot read Skopeo signature policy: {path}")
            return path
    raise ValueError("No Skopeo signature policy available")


def embedded(layout, manifest, distribution, controllers):
    blobs = layout / "blobs/sha256"
    target = f"data/flux-images/v{distribution}/upstream-alpine.yaml"
    for layer in reversed(json.loads((blobs / manifest[7:]).read_text())["layers"]):
        ref = digest(layer["digest"])
        with tarfile.open(blobs / ref[7:]) as archive:
            try:
                member = archive.getmember(target)
            except KeyError:
                continue
            if not member.isfile():
                raise ValueError(f"Expected regular file {target}")
            images = yaml.safe_load(archive.extractfile(member))["images"]
            selected = {}
            for name in controllers:
                pin, = [image for image in images if image["name"] == "ghcr.io/fluxcd/" + name]
                selected[name] = digest(pin["digest"])
            return ref, selected
    raise ValueError(f"Operator image lacks {target}")


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def resolve(directory, operator, distribution, controllers, signature_policy):
    subprocess.run(["helm", "pull", CHART, "--version", operator], cwd=directory, check=True)
    chart, = directory.glob("*.tgz")
    index = json.loads(output("skopeo", "inspect", "--raw", f"docker://{OPERATOR}:v{operator}"))
    manifest, = [digest(entry["digest"]) for entry in index["manifests"]
                 if entry.get("platform", {}).get("os") == "linux"
                 and entry["platform"].get("architecture") == "amd64"]
    hashes = {}

    def preload(name, repo, ref):
        if not re.fullmatch(r"[a-z][a-z0-9-]+", name):
            raise ValueError(f"Invalid component name {name!r}")
        layout = directory / name
        subprocess.run([
            "skopeo", "--policy", signature_policy, "copy", "--retry-times", "3",
            "--multi-arch", "linux/amd64", "--preserve-digests",
            f"docker://{repo}@{ref}", f"oci:{layout}:latest",
        ], check=True, stdout=sys.stderr)
        hashes[name] = output("nix", "hash", "path", layout)
        return layout

    image = preload("flux-operator", OPERATOR, manifest)
    layer, pins = embedded(image, manifest, distribution, controllers)
    for name, ref in pins.items():
        preload(name, "ghcr.io/fluxcd/" + name, ref)
    return {
        "chart": {"version": operator, "hash": output("nix", "hash", "file", chart)},
        "operator": {"digest": manifest, "layer": layer},
        "distribution": distribution,
        "controllerDigests": pins,
        "preloadHashes": hashes,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--operator", type=version, help="Operator and chart version")
    parser.add_argument("--distribution", type=version, help="embedded Flux version")
    parser.add_argument("--policy", type=Path, help="Skopeo signature policy")
    parser.add_argument("--write", action="store_true", help="replace the pins after all downloads succeed")
    args = parser.parse_args()
    if not PINS.is_file() or PINS.is_symlink():
        parser.error(f"run at repository root with a regular {PINS}")
    before = PINS.read_text()
    current = json.loads(before)["current"]
    with tempfile.TemporaryDirectory() as tmp:
        release = resolve(Path(tmp), args.operator or current["chart"]["version"],
                          args.distribution or current["distribution"],
                          current["controllerDigests"], policy(args.policy))
    if release == current:
        print("Flux pins already match. Previous release preserved.")
        return
    after = json.dumps({"current": release, "previous": current}, sort_keys=True, indent=2) + "\n"
    print("".join(difflib.unified_diff(before.splitlines(True), after.splitlines(True),
                                       fromfile=str(PINS), tofile=str(PINS))), end="")
    if args.write:
        with tempfile.TemporaryDirectory(dir=PINS.parent) as tmp:
            new = Path(tmp) / PINS.name
            new.write_text(after)
            if PINS.read_text() != before:
                raise ValueError("Pins changed while downloading. Retry with the updated checkout.")
            new.replace(PINS)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, tarfile.TarError, yaml.YAMLError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Flux refresh failed: {error}") from error
