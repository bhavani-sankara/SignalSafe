"""Serve a Flutter web build locally with MapLibre module MIME types on Windows."""
import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Preview(SimpleHTTPRequestHandler):
    extensions_map = {
        **SimpleHTTPRequestHandler.extensions_map,
        ".mjs": "application/javascript",
        ".wasm": "application/wasm",
    }

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def do_GET(self):
        # Refresh modules previously cached with an invalid text/plain type.
        del self.headers["If-Modified-Since"]
        super().do_GET()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8846)
    parser.add_argument("--build", default="build/route_preview")
    args = parser.parse_args()
    root = Path(args.build).resolve()
    if not (root / "index.html").is_file() or not (root / "main.dart.js").is_file():
        parser.error(f"Build the web app first: flutter build web --output {root}")
    with ThreadingHTTPServer(
        ("127.0.0.1", args.port), partial(Preview, directory=str(root))
    ) as server:
        server.serve_forever()
