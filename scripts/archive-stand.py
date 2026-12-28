"""HMArchive itself with invented documents, for archive-folders-probe: run by that checkout's interpreter as
`python archive-stand.py <hmarchivist checkout> <data directory> <port>`. Who asks comes from the probe's proxy (X-Stand)."""
import os
import pathlib
import sys

ROOT, DATA, PORT = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve(), int(sys.argv[3])
os.environ["HMARCHIVIST_BASE_PATH"] = "/hmarchivist"
sys.path[:0] = [str(ROOT / "tests"), str(ROOT)]
import hmc  # noqa: E402
hmc.install_env()
import fake  # noqa: E402
import uvicorn  # noqa: E402
from conftest import household  # noqa: E402

from fastapi.testclient import TestClient  # noqa: E402

from hmarchivist import layout, models, notes, reader, runtime, store, worker  # noqa: E402
from hmarchivist.main import create_app  # noqa: E402

PEOPLE = {"alice": "Alice", "bob": "Bob"}
# folder -> (sender, subject, how many months). Three of City water: enough to name a likely folder, too few to file alone.
TREE = {"Home/Bills": ("City water", "Water bill", 3), "Home/Contracts": ("Example Housing", "Contract page", 3), "Home/Repairs": ("Example Sweep", "Chimney inspection", 2),
        "Home": ("Example Housing", "House rules", 3), "Insurance": ("Example Insurance", "Policy letter", 4),
        "School/Alice": ("Example School", "Letter for class 4b", 2), "Taxes": ("Tax office", "Tax letter", 70)}


def paper(sender, subject, day, folder="", sure=0.1):
    """The suite's letter without its closing sentence, which would make every document like every other."""
    return fake.pdf([f"FROM: {sender}", f"SUBJECT: {subject}", f"DATE: {day}", f"FOLDER: {folder}", "KIND: letter", f"SURE: {sure}", f"{subject} of {sender}, invented."])


runtime.reset()
runtime.use({"ai_text": {"backend": "ollama", "model": "fake", "endpoint": None}},
            [{"handle": h, "display": d, "email": None, "level": "admin" if h == "alice" else "user"} for h, d in PEOPLE.items()], household(PEOPLE))
runtime.STATE.siblings = [{"app": "hmtrip", "label": "HMTrip"}]
models._generate = fake.model
app = create_app(DATA, hmc.JWKS, hmc.AUD, base_path="/hmarchivist", worker=False)
root, conn = app.state.root, app.state.conn
for folder, (sender, subject, n) in TREE.items():
    d = root / folder
    d.mkdir(parents=True, exist_ok=True)
    for k in range(n):
        day = f"{2025 - k // 12}-{12 - k % 12:02}-05"
        (d / f"{day} {sender} {subject}.pdf").write_bytes(paper(sender, subject, day, folder))
(root / ".sync").mkdir(exist_ok=True)
store.scan(conn, root)
while store.index_text_one(conn, root, reader.pdf_text) is not None:
    pass

# What came in and waits for an answer: twice City water (the second same answer makes the rule), one without a sender,
# one the reader cannot open, and the text of a new folder.
client = TestClient(app)   # not entered: the worker stays off
signed_in = {"Authorization": "Bearer " + hmc.token("alice", "admin")}
FIRST = [("City water", "Water bill, summer", "2026-06-21"), ("City water", "Water bill, winter", "2026-12-21")]
files = [(f"{s}-{k}.pdf", paper(s, t, d)) for k, (s, t, d) in enumerate(FIRST)]
files += [("scan-0412.pdf", fake.pdf(["xylophone zebra quartz marmalade violet lantern"] * 2)), ("photo-2231.pdf", b"%PDF-1.4 not one")]
for name, data in files:
    got = client.post("/hmarchivist/api/hm/ingest", headers=signed_in, files={"file": (name, data, "application/pdf")})
    assert got.status_code < 300, got.text
while worker.read_one(conn, root, DATA) is not None:
    pass
garden = layout.make(conn, root, "", "Garden")
notes.want(conn, garden)
conn.execute("UPDATE folder_note SET state = 'proposed', text = 'Plants, tools and garden bills' WHERE path = ?", (garden,))


async def signed(scope, receive, send):
    """HMC's token for the person the proxy names, in the shape the app checks."""
    if scope["type"] == "http":
        named = dict(scope["headers"]).get(b"x-stand", b"").decode()
        kept = [(k, v) for k, v in scope["headers"] if k not in (b"authorization", b"cookie", b"x-stand")]
        if named:
            kept.append((b"authorization", ("Bearer " + hmc.token(*named.split(":"))).encode()))
        scope = {**scope, "headers": kept}
    await app(scope, receive, send)

uvicorn.run(signed, host="127.0.0.1", port=PORT, log_level="warning", lifespan="off")
