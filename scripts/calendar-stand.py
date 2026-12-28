"""HMBI itself with invented events and tasks, for calendar-repeats-probe: run by that checkout's interpreter as
`python calendar-stand.py <hmbi checkout> <data directory> <port>`. Who asks comes from the probe's proxy (X-Stand)."""
import datetime
import os
import pathlib
import sys

ROOT, DATA, PORT = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve(), int(sys.argv[3])
os.environ.update(HMBI_BASE_PATH="/hmbi", HMBI_ALLOW_WEAK_KEY="1", TZ="Europe/Berlin", DATABASE_URL=f"sqlite+aiosqlite:///{DATA}/hmbi.db",
                  DOCUMENTS_DIR=str(DATA / "documents"), INCOMING_FOLDER=str(DATA / "incoming"))
make = os.makedirs   # the image's /data is not this machine's
os.makedirs = lambda path, *a, **k: None if str(path).startswith("/data/") else make(path, *a, **k)
sys.path.insert(0, str(ROOT))
from tests import hmc  # noqa: E402
hmc.install_env()
import uvicorn  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from hmbi import runtime  # noqa: E402
runtime.use({"timezone": "Europe/Berlin"}, [{"handle": h, "display": h.title(), "email": None, "level": "user"} for h in ("alice", "bob")])
from hmbi.main import app  # noqa: E402

today = datetime.date.today()


def at(days, clock):
    return f"{today + datetime.timedelta(days)}T{clock}"


# The series began three weeks ago with one day already left out, so an edit has a first date and a skipped one to keep.
EVENTS = [dict(title="Invented swimming", dtstart=at(-21, "10:00"), dtend=at(-21, "11:00"), rrule="FREQ=DAILY", exdates=[at(-14, "10:00")], location="Pool"),
          dict(title="Invented dentist", dtstart=at(0, "13:00"), dtend=at(0, "14:00"))]
TASKS = [dict(title="Water the invented plants", due_date=at(1, "14:00")), dict(title="Return invented books", due_date=at(2, "09:00"))]
with TestClient(app, headers={"Authorization": "Bearer " + hmc.token("alice"), "X-Requested-With": "hmbi"}) as client:
    for path, rows in (("events", EVENTS), ("tasks", TASKS)):
        for row in rows:
            got = client.post("/hmbi/api/" + path, json={"timezone": "Europe/Berlin", **row} if path == "events" else row)
            assert got.status_code == 201, got.text


async def signed(scope, receive, send):
    """HMC's token for the person the proxy names, in the shape the app checks."""
    if scope["type"] == "http":
        named = dict(scope["headers"]).get(b"x-stand", b"").decode()
        kept = [(k, v) for k, v in scope["headers"] if k not in (b"authorization", b"cookie", b"x-stand")]
        if named:
            kept.append((b"authorization", ("Bearer " + hmc.token(*named.split(":"))).encode()))
        scope = {**scope, "headers": kept}
    await app(scope, receive, send)

uvicorn.run(signed, host="127.0.0.1", port=PORT, log_level="warning")
