"""Loopback-only gallery fixtures layered on the contract-pinned mock, with invented PNGs."""
import collections
import contextlib
import importlib.machinery
import importlib.util
import json
import os
import pathlib
import struct
import subprocess
import sys
import threading
import zlib


def png(width, height, seed):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    # A distinct coloured pattern for each invented item; no external image libraries or data.
    rows = b"".join(b"\0" + bytes(v for x in range(width) for v in
        ((seed * 43 + x // 20 * 50) % 256, (y * 2 + seed * 71) % 256, (seed * 29 + 80) % 256))
        for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


@contextlib.contextmanager
def start(root, output, name, pages=None, configure=None, downloads=None):
    root, output = pathlib.Path(root), pathlib.Path(output)
    pin = sorted((root / "contract").glob("*/PIN"))[-1].read_text().split()[2]
    kit = pathlib.Path(os.environ.get("HMKIT", root.parent / "hmkit"))
    dest = output / "fixture-kit"
    dest.mkdir()
    archive = subprocess.check_output(["git", "-C", str(kit), "archive", pin])
    subprocess.run(["tar", "-xf", "-", "-C", str(dest)], input=archive, check=True)
    sys.path.insert(0, str(dest / "tools"))
    loader = importlib.machinery.SourceFileLoader("pinch_mock", str(dest / "tools/mock-hmc"))
    mock = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(mock)
    photo = next(e for e in mock.DEMO_VIEWS["entities"] if e["kind"] == "photo")
    declaration = {"tile": "whole" if name == "whole" else "square",
                   "columns": [2, 1, 3, 4, 5] if name == "five" else [2, 1, 3]}
    photo["gallery"] = declaration
    photo["list"] = {"path": "api/v1/photos", "page": "none"}
    photo["actions"] = []
    mock.DEMO_VIEWS["entities"] = [photo]
    mock.DEMO_CONTENT["photo"] = [{"id": "p" + str(i), "caption": "Pattern " + str(i),
        "image": "api/v1/pinchthumb/" + str(i) + ".png", "taken": "2026-01-01"}
        for i in range(1, 301)]
    demo_sync = mock.DEMO_CONTRACT.get("sync")
    if configure:
        configure(mock)
    # hmkit's demo declares sync for its own items (hm://demo/..., with place and album since
    # mock-hmc 5.75.0). A fixture that renames the app or swaps the entities without declaring
    # sync of its own reads live: kept, the app rightly refuses the contract or the walk ("sync
    # must name ... declared entity kinds", "Sync includes an undeclared app or kind") and every
    # carried screen fails (hmobile#199, 2026-11-21). A fixture's own sync is left as it set it.
    if demo_sync is not None and mock.DEMO_CONTRACT.get("sync") is demo_sync:
        declared = set(mock.DEMO_CONTRACT.get("entities") or []) & {e.get("kind") for e in mock.DEMO_VIEWS.get("entities") or []}
        kinds = [k for k in demo_sync.get("kinds", []) if k in declared]
        if mock.DEMO_CONTRACT.get("app", "demo") != "demo" or not kinds: mock.DEMO_CONTRACT.pop("sync")
        else: mock.DEMO_CONTRACT["sync"] = dict(demo_sync, kinds=kinds)
    counts = collections.Counter()
    images = {str(i) + ".png": png(200, 140 + i % 3 * 60 if name == "whole" else 200, i)
              for i in range(1, 301)}

    class Handler(mock.H):
        def do_POST(self):
            if self.path == "/_hmc/api/login":
                counts["loginRequests"] += 1
            return super().do_POST()

        def do_GET(self):
            path = self.path.split("?")[0]
            if downloads and path in downloads:
                if not self.identity():
                    return self.send(401, {"error": "unauthenticated"})
                data, mime, filename = downloads[path]
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Content-Disposition", 'attachment; filename="' + filename + '"')
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                counts["downloadRequests"] += 1
                return
            if pages and path in pages:
                if not self.identity():
                    return self.send(401, {"error": "unauthenticated"})
                page = pages[path]
                return self.send(200, page(self) if callable(page) else page, "text/html")
            if path.startswith("/demo/api/v1/pinchthumb/"):
                if not self.identity():
                    return self.send(401, {"error": "unauthenticated"})
                blob = images.get(path.rsplit("/", 1)[-1])
                if blob is None:
                    return self.send(404, {"error": "missing fixture"})
                counts["thumbnailRequests"] += 1
                return self.send(200, blob, "image/png")
            if path.startswith("/demo/api/v1/photos/"):
                counts["detailRequests"] += 1
            return super().do_GET()

    server = mock.http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    origin = "http://127.0.0.1:" + str(server.server_port)
    server.aud = origin
    server.direct_host = "127.0.0.1:" + str(server.server_port)
    server.test_control = False
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    metadata = {"name": name, "declaration": declaration, "pinnedKit": pin,
                "items": 300, "thumbnailWidthPixels": 200, "requests": counts}
    try:
        yield origin, metadata
    finally:
        server.shutdown()
        server.server_close()
        thread.join()
        (output / "fixture.json").write_text(json.dumps(metadata, indent=2) + "\n")
