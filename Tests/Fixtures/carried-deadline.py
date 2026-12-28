"""Invented loopback wire: accept a request, then hold its incomplete body."""
import hashlib
import json
import pathlib
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, parse_qs

root = pathlib.Path(sys.argv[1])
lock = threading.Lock()
stages, answers = {}, {}
events = {"writes": 0, "replays": 0, "stages": 0, "stageReplays": 0, "held": []}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass

    def reply(self, value, phase, mime="application/json", headers=None):
        config = json.loads((root / "config.json").read_text())
        body = value if isinstance(value, bytes) else json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        for key, value in (headers or {}).items(): self.send_header(key, value)
        self.end_headers()
        if config.get("hang") == phase:
            with lock:
                events["held"].append(phase)
                (root / "events.json").write_text(json.dumps(events))
            try:
                # Keep the inactivity timer alive while never finishing the body.
                for byte in body[:40]:
                    self.wfile.write(bytes([byte])); self.wfile.flush()
                    threading.Event().wait(0.1)
            except (BrokenPipeError, ConnectionResetError): pass
            return
        self.wfile.write(body)

    def do_GET(self):
        config = json.loads((root / "config.json").read_text())
        revision = config.get("revision", 1)
        body = ("Invented resource " + str(revision)).encode()
        path = "files/" + str(revision) + ".txt"
        if urlsplit(self.path).path == "/api/sync":
            since = parse_qs(urlsplit(self.path).query).get("since", ["-1"])[0]
            changes = [] if int(since) >= revision else [{
                "uri": "hm://demo/person/1", "rev": revision, "item": {"id": "1", "name": "Invented person"},
                "resources": [{"path": path, "sha256": hashlib.sha256(body).hexdigest(), "bytes": len(body), "mime": "text/plain", "optional": False}]}]
            self.reply({"as_of": revision, "scope": "invented", "next": None, "changes": changes}, "sync")
        elif self.path.startswith("/files/"):
            self.reply(body, "file", "text/plain")
        else: self.send_error(404)

    def do_PUT(self):
        from email.parser import BytesParser
        from email import policy
        raw = self.rfile.read(int(self.headers["Content-Length"]))
        message = BytesParser(policy=policy.default).parsebytes(("Content-Type: " + self.headers["Content-Type"] + "\r\n\r\n").encode() + raw)
        part = next(p for p in message.iter_parts() if p.get_filename())
        body = part.get_payload(decode=True)
        identity = self.path.rsplit("/", 1)[1]
        with lock:
            if identity in stages: events["stageReplays"] += 1
            else:
                stages[identity] = {"id": identity, "sha256": hashlib.sha256(body).hexdigest(), "bytes": len(body), "mime": part.get_content_type(), "name": part.get_filename(), "expires": "2099-01-01T00:00:00Z", "attached": None}
                events["stages"] += 1
            value = stages[identity]
            (root / "events.json").write_text(json.dumps(events))
        self.reply(value, "stage")

    def do_PATCH(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        identity = self.headers["Idempotency-Key"]
        with lock:
            if identity in answers:
                assert answers[identity] == body
                events["replays"] += 1
            else: answers[identity] = body; events["writes"] += 1
            (root / "events.json").write_text(json.dumps(events))
        self.reply(dict(id="1", **json.loads(body)), "action", headers={"ETag": '"2"'})


    def do_POST(self):
        # An item action that creates a child: the parent answers, Location names the child.
        body = self.rfile.read(int(self.headers["Content-Length"]))
        identity = self.headers["Idempotency-Key"]
        with lock:
            if identity in answers:
                assert answers[identity] == body
                events["replays"] += 1
            else: answers[identity] = body; events["writes"] += 1
            (root / "events.json").write_text(json.dumps(events))
        self.reply({"id": "1", "name": "Invented person"}, "action",
                   headers={"ETag": json.loads((root / "config.json").read_text()).get("etag", '"1118"'), "Location": "hm://demo/record/46"})


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
(root / "port").write_text(str(server.server_port))
server.serve_forever()
