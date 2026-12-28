"""HMTree itself with invented people in two trees, for trees-probe: run by that checkout's interpreter as
`python tree-stand.py <hmtree checkout> <data directory> <port>`. Who asks comes from the probe's proxy (X-Stand)."""
import os
import pathlib
import sys

ROOT, DATA, PORT = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve(), int(sys.argv[3])
for part in ("media", "inbox", "i18n", "frontend/assets"):
    (DATA / part).mkdir(parents=True)
(DATA / "frontend/index.html").write_text('<!doctype html><html lang="en"><title>Invented</title>')
(DATA / "frontend/assets/icon.svg").write_text('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" fill="#2e7d6b"/><circle cx="32" cy="32" r="16" fill="#fff"/></svg>')
os.environ.update(HMTREE_BASE_PATH="/hmtree", HMTREE_DB=str(DATA / "hmtree.sqlite"), HMTREE_MEDIA_DIR=str(DATA / "media"), HMTREE_INBOX_DIR=str(DATA / "inbox"),
                  HMTREE_I18N_DIR=str(DATA / "i18n"), HMTREE_FRONTEND=str(DATA / "frontend"), HMTREE_MAP_STYLE="", HMTREE_WEBHOOK_URL="")
sys.path[:0] = [str(ROOT), str(ROOT / "tests")]
import hmc  # noqa: E402
hmc.install_env()
import uvicorn  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from backend import runtime  # noqa: E402
runtime.use({}, [{"handle": h, "display": h.title(), "email": None, "level": "user"} for h in ("alice", "bob")])
from backend.main import app  # noqa: E402

# One name stands in both trees: only the year and the tree tell the two apart.
TREES = {"Invented Harbour": [("Ada", "Sample", "1901"), ("Bruno", "Sample", "1899"), ("Clara", "Pattern", "1930")],
         "Invented Hill": [("Ada", "Sample", "1955"), ("Dora", "Model", "1950")],
         "Invented Meadow": []}
with TestClient(app, headers={"Authorization": "Bearer " + hmc.token("alice", "user"), "X-Requested-With": "hmtree"}) as client:
    def send(path, body):
        got = client.post("/hmtree/api/hm/" + path, json=body)
        assert got.status_code in (200, 201), got.text
        return got.json()
    for name, people in TREES.items():
        tree = send("trees", {"name": name})["id"]
        ids = [send("people?tree=" + tree, {"given": g, "surname": s, "sex": "U", "birth": b})["id"] for g, s, b in people]
        if ids:
            send(f"people/{ids[0]}/parent", {"given": "Parent", "surname": name.split()[1], "sex": "U", "birth": "1870"})


async def signed(scope, receive, send):
    """HMC's token for the person the proxy names, in the shape the app checks."""
    if scope["type"] == "http":
        named = dict(scope["headers"]).get(b"x-stand", b"").decode()
        kept = [(k, v) for k, v in scope["headers"] if k not in (b"authorization", b"cookie", b"x-stand")]
        if named:
            kept.append((b"authorization", ("Bearer " + hmc.token(named.split(":")[0], "user")).encode()))
        scope = {**scope, "headers": kept}
    await app(scope, receive, send)

uvicorn.run(signed, host="127.0.0.1", port=PORT, log_level="warning")
