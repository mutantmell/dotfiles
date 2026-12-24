"""Stream a dockerTools archive as OCI using the build-time blob map."""
import io
import json
import sys
import tarfile
from pathlib import Path


def blob_path(checksum):
    return "blobs/" + checksum.replace(":", "/")


def add_bytes(archive, name, data):
    member = tarfile.TarInfo(name)
    member.size = len(data)
    archive.addfile(member, io.BytesIO(data))


metadata = Path(sys.argv[1])
blobs = json.loads((metadata / "blobs").read_text())
checksum = (metadata / "ref").read_text().strip().split("@")[1]
with tarfile.open(fileobj=sys.stdout.buffer, mode="w|", bufsize=1024 * 1024) as out:
    add_bytes(out, "oci-layout", b'{"imageLayoutVersion":"1.0.0"}')
    add_bytes(out, "index.json", (metadata / "index.json").read_bytes())
    add_bytes(out, blob_path(checksum), (metadata / "manifest").read_bytes())
    with tarfile.open(fileobj=sys.stdin.buffer, mode="r|*", bufsize=1024 * 1024) as source:
        for member in source:
            if member.name in blobs and member.isfile():
                entry = tarfile.TarInfo(blob_path(blobs.pop(member.name)))
                entry.size = member.size
                with source.extractfile(member) as stream:
                    out.addfile(entry, stream)
    if blobs:
        raise ValueError(f"missing image blobs: {list(blobs)}")
