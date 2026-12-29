"""Expose only the verified manifest and its referenced blobs from a single OCI layout."""

# Build the links here to avoid import from derivation (IFD).
# OCI digests are only known after the layout is built. Reading them
# during Nix evaluation would force intermediate builds and restrict
# build parallelism.
#
# Revisit this helper if a portable Nix-native builder can construct
# and validate these trees without requiring IFD.

import hashlib
import json
import re
import sys
from pathlib import Path


def checked_blob(root, descriptor):
    digest = descriptor["digest"]
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError(f"unsupported digest {digest}")
    path = root / "blobs" / "sha256" / digest[7:]
    if path.resolve(strict=True) != path or not path.is_file():
        raise ValueError(f"expected regular blob {path}")
    size = descriptor["size"]
    if type(size) is not int or path.stat().st_size != size:
        raise ValueError(f"corrupt blob size {path}")
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest[7:]:
            raise ValueError(f"corrupt blob {path}")
    return path


def link_repository(root, target, manifest_type):
    if not re.fullmatch(r"/nix/store/[0-9a-z]{32}-[a-zA-Z0-9+._?-]+", str(root)):
        raise ValueError("expected a whole Nix store output")
    index_path = root / "index.json"
    if index_path.resolve(strict=True) != index_path or not index_path.is_file():
        raise ValueError(f"expected regular index {index_path}")
    index = json.loads(index_path.read_bytes())
    descriptor, = index["manifests"]
    path = checked_blob(root, descriptor)
    manifest = json.loads(path.read_bytes())
    if (
        descriptor["mediaType"] != manifest_type
        or manifest.get("mediaType") != manifest_type
        or manifest["schemaVersion"] != 2
        or not isinstance(manifest["layers"], list)
    ):
        raise ValueError(f"unsupported manifest {path}")
    (target / "manifests").mkdir(parents=True)
    (target / "blobs").mkdir()
    (target / "manifests" / descriptor["digest"]).symlink_to(path)
    for blob in [manifest["config"], *manifest["layers"]]:
        # Repeated layers share a single link. Check every descriptor.
        path = checked_blob(root, blob)
        link = target / "blobs" / blob["digest"]
        if not link.is_symlink():
            link.symlink_to(path)


if __name__ == "__main__":
    link_repository(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
