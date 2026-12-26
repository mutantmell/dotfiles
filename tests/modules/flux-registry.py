"""Read-only subset of Registry v2, serving only the test's retained digests."""
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Registry(BaseHTTPRequestHandler):
    def do_HEAD(self):
        match = re.fullmatch(r"/v2/proof/(manifests|blobs)/(sha256:[a-f0-9]{64})", self.path)
        if self.path == "/v2/":
            self.send_response(200)
            self.end_headers()
        elif match and (path := Path(*match.groups())).is_file():
            kind, digest = match.groups()
            self.send_response(200)
            self.send_header("Docker-Content-Digest", digest)
            self.send_header("Content-Length", str(path.stat().st_size))
            self.send_header("Content-Type", "application/vnd.oci.image.manifest.v1+json"
                             if kind == "manifests" else "application/octet-stream")
            self.end_headers()
            return path
        else:
            self.send_error(404)

    def do_GET(self):
        path = self.do_HEAD()
        if path:
            self.wfile.write(path.read_bytes())


ThreadingHTTPServer(("", 5000), Registry).serve_forever()
