"""Check Erebonia against the reviewed flake over SSH."""

import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path

from verify_flux import OPERATOR_QUERY, ready, require, verify_operator

QUERY = """
set -eu
test "$(hostname -s)" = erebonia || { echo "Expected Erebonia" >&2; exit 64; }
root=/var/lib/rancher/k3s/server/manifests/flux-root.yaml
manifest=$(readlink -f "$root")
printf '["%s",' "$manifest"
cat "$manifest"
printf ','
""" + OPERATOR_QUERY + """
printf ','
k3s kubectl --request-timeout=15s -n flux-system get ocirepository.source.toolkit.fluxcd.io/nixos -o json
printf ','
k3s kubectl --request-timeout=15s -n flux-system get kustomizations.kustomize.toolkit.fluxcd.io -o json
printf ','
k3s kubectl --request-timeout=15s -n flux-platform get helmreleases.helm.toolkit.fluxcd.io -o json
test "$manifest" = "$(readlink -f "$root")"
printf ']'
"""


def verify(snapshot, expected, release, roots, platform):
    path, manifest, operator, source, children, releases = snapshot
    require(path == expected, f"expected {expected}, found {path}")
    revision = verify_operator(operator, release)
    ready(source)
    digest = manifest["spec"]["ref"]["digest"]
    artifact = source["status"]["artifact"]["revision"]
    require(re.fullmatch("sha256:[a-f0-9]{64}", digest) and artifact.endswith(digest)
            and source["spec"]["ref"]["digest"] == digest and source["spec"]["url"] == manifest["spec"]["url"],
            f"OCIRepository/nixos has not reached {digest}")
    actual = {child["metadata"]["name"]: child for child in children["items"]}
    require(roots == actual.keys(), f"Kustomization inventory differs: {sorted(roots ^ actual.keys())}")
    for name, child in actual.items():
        ready(child)
        require(child["spec"]["sourceRef"] == {"kind": "OCIRepository", "name": "nixos"} and
                child["status"].get("lastAppliedRevision") == artifact, f"{name} has not applied {artifact}")
    names = {item["metadata"]["name"] for item in releases["items"]}
    require(names == platform, f"HelmRelease inventory differs: {sorted(names ^ platform)}")
    for item in releases["items"]:
        ready(item)
    return (f"Operator {release['chart']['version']}, Helm revision {revision}, Flux {release['distribution']}, "
            f"{len(platform)} HelmReleases Ready, {len(roots)} Kustomizations at {artifact}")


def main():
    expected, pins, inventory = sys.argv[1:4]
    release = json.loads(Path(pins).read_text())["current"]
    roots = {"infrastructure", *Path(inventory, "roots").read_text().splitlines()}
    platform = set(Path(inventory, "releases").read_text().splitlines())
    parser = argparse.ArgumentParser(prog="verify-flux", description=__doc__)
    parser.add_argument("target", nargs="?", default="root@erebonia.internal", help="SSH [user@]host (default user root)")
    parser.add_argument("--timeout", type=int, default=600, help="overall deadline in seconds, default 600")
    args = parser.parse_args(sys.argv[4:])
    if not re.fullmatch(r"([\w.-]+@)?[\w.:-]+", args.target) or args.target.startswith("-") or args.timeout < 1:
        parser.error("provide a valid SSH target and a positive timeout")
    target = args.target if "@" in args.target else "root@" + args.target
    command = ["ssh", "-T", "-o", "ForwardAgent=no", "-o", "ConnectTimeout=10", "--", target,
               "bash -se" if target.startswith("root@") else "sudo -n bash -se"]
    deadline = time.monotonic() + args.timeout
    while True:
        try:
            data = subprocess.check_output(command, text=True, input=QUERY, timeout=max(0.1, deadline - time.monotonic()))
            print(verify(json.loads(data), expected, release, roots, platform))
            return
        except subprocess.TimeoutExpired:
            sys.exit("Timed out querying Erebonia")
        except subprocess.CalledProcessError as error:
            if error.returncode == 64:
                sys.exit("Wrong SSH target")
            if error.returncode == 255:
                sys.exit("SSH connection failed")
            print(f"Remote query failed ({error.returncode})", file=sys.stderr)
        except (ValueError, KeyError, TypeError) as error:
            print(f"Waiting for Flux: {error}", file=sys.stderr)
        if time.monotonic() >= deadline:
            sys.exit("Flux did not converge before the deadline")
        time.sleep(max(0, min(10, deadline - time.monotonic())))


if __name__ == "__main__":
    main()
