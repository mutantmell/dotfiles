"""Generate digest-only Nginx routes for explicitly selected OCI layouts."""

import hashlib
import json
import re
import sys
from pathlib import Path

MANIFEST_TYPES = {
    "application/vnd.docker.distribution.manifest.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
}


def checked_blob(root, descriptor):
    digest = descriptor["digest"]
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError(f"unsupported digest {digest}")
    path = root / "blobs" / "sha256" / digest[7:]
    if path.resolve(strict=True) != path or not path.is_file():
        raise ValueError(f"expected regular blob {path}")
    with path.open("rb") as stream:
        if path.stat().st_size != descriptor["size"] or hashlib.file_digest(stream, "sha256").hexdigest() != digest[7:]:
            raise ValueError(f"corrupt blob {path}")
    return path


def routes(repository, root):
    if not re.fullmatch(r"[a-z0-9]+(?:[._/-][a-z0-9]+)*", repository):
        raise ValueError(f"unsupported repository {repository}")
    if not re.fullmatch(r"/nix/store/[a-zA-Z0-9+._?-]+", str(root)):
        raise ValueError("expected a whole Nix store output")
    index = json.loads((root / "index.json").read_bytes())
    descriptor, = index["manifests"]
    path = checked_blob(root, descriptor)
    manifest = json.loads(path.read_bytes())
    media = descriptor["mediaType"]
    if media not in MANIFEST_TYPES or manifest.get("mediaType") != media or manifest["schemaVersion"] != 2:
        raise ValueError(f"unsupported manifest {path}")
    yield "manifests", descriptor["digest"], path, media
    seen = set()
    for blob in [manifest["config"], *manifest["layers"]]:
        # Multiple layers can have the same content digest.
        path = checked_blob(root, blob)
        if path not in seen:
            yield "blobs", blob["digest"], path, "application/octet-stream"
            seen.add(path)


def main(repositories):
    print('''if ($request_method !~ ^(GET|HEAD)$) { return 405; }
max_ranges 1;
gzip off;
location = /v2/ { default_type application/json; return 200 '{}'; }
location / { return 404; }''')
    for name, root in repositories.items():
        for kind, digest, path, media in routes(name, Path(root)):
            print(f'''location = /v2/{name}/{kind}/{digest} {{
  alias {path};
  default_type {media};
  add_header Docker-Content-Digest {digest};
}}''')


if __name__ == "__main__":
    main(json.loads(sys.argv[1]))
