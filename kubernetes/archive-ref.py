"""Compute containerd's Docker schema-2 reference for a single dockerTools archive."""
import hashlib
import json
import sys
import tarfile
from pathlib import Path


def digest(blob):
    return "sha256:" + hashlib.sha256(blob).hexdigest()


# Hash the uncompressed dockerTools layers without buffering the worker disk.
blobs = {}
with tarfile.open(fileobj=sys.stdin.buffer, mode="r|*", bufsize=1024 * 1024) as archive:
    for member in archive:
        if not member.isfile():
            continue
        with archive.extractfile(member) as stream:
            if member.name == "manifest.json":
                manifest, = json.load(stream)
                continue
            checksum = hashlib.sha256()
            while chunk := stream.read(1024 * 1024):
                checksum.update(chunk)
            blobs[member.name] = ("sha256:" + checksum.hexdigest(), member.size)


def descriptor(path, media):
    checksum, size = blobs[path]
    return {"mediaType": "application/vnd.docker." + media, "digest": checksum, "size": size}


tag, = manifest["RepoTags"]
if tag != sys.argv[1]:
    raise ValueError(f"expected {sys.argv[1]}, found {tag}")
# Match the Go JSON field order in containerd/core/images/archive/importer.go.
image = {
    "schemaVersion": 2,
    "mediaType": "application/vnd.docker.distribution.manifest.v2+json",
    "config": descriptor(manifest["Config"], "container.image.v1+json"),
    "layers": [descriptor(path, "image.rootfs.diff.tar") for path in manifest["Layers"]],
}
output = Path(sys.argv[2])
output.mkdir()
manifest_bytes = json.dumps(image, separators=(",", ":")).encode()
checksum = digest(manifest_bytes)
(output / "ref").write_text(tag.rsplit(":", 1)[0] + "@" + checksum + "\n")
(output / "manifest").write_bytes(manifest_bytes)
paths = [manifest["Config"], *manifest["Layers"]]
(output / "blobs").write_text(json.dumps({p: blobs[p][0] for p in paths}))
index = {
    "schemaVersion": 2,
    "mediaType": "application/vnd.oci.image.index.v1+json",
    "manifests": [{
        "mediaType": image["mediaType"],
        "digest": checksum,
        "size": len(manifest_bytes),
        "annotations": {"io.containerd.image.name": tag},
    }],
}
(output / "index.json").write_text(json.dumps(index))
