"""HMNews itself with its own suite's invented feeds, for news-follow-probe: run by that checkout's interpreter as
`python news-stand.py <hmnews checkout> <data directory> <port>`. Who asks comes from the probe's proxy (X-Stand)."""
import os
import pathlib
import sys

ROOT, DATA, PORT = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve(), int(sys.argv[3])
os.environ["HMNEWS_BASE_PATH"] = "/demo"
sys.path[:0] = [str(ROOT / "tests"), str(ROOT)]
import conftest  # noqa: E402
import fake_web  # noqa: E402
import hmc  # noqa: E402
import uvicorn  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_topics import LOCAL, build  # noqa: E402

from hmnews import models, runtime  # noqa: E402
from hmnews.main import create_app  # noqa: E402

runtime.reset()
conftest.hold({**LOCAL, "burn_heat": 3})
models.embed = fake_web.embed
web = fake_web.Web()
app = create_app(DATA, hmc.JWKS, hmc.AUD, base_path="/demo", fetcher=web.fetcher)
client = TestClient(app)   # not entered: the worker stays off
client.conn, client.web = app.state.conn, web
build(client)
for title, trouble in (("Example Daily", ""), ("Example Science", "HTTP 503")):
    app.state.conn.execute("INSERT INTO feeds (url, title, section, status, fetched_at, created_at) VALUES (?, ?, 'World', ?, 1, 1)",
                           (f"https://{title.split()[1].lower()}.example/rss", title, trouble))


async def signed(scope, receive, send):
    """HMC's token for the person the proxy names, in the shape the app checks."""
    if scope["type"] == "http":
        named = dict(scope["headers"]).get(b"x-stand", b"").decode()
        kept = [(k, v) for k, v in scope["headers"] if k not in (b"authorization", b"cookie", b"x-stand")]
        if named:
            sub, level = named.split(":")
            kept.append((b"authorization", ("Bearer " + hmc.token(sub, None, apps={"demo": level})).encode()))
        scope = {**scope, "headers": kept}
    await app(scope, receive, send)

uvicorn.run(signed, host="127.0.0.1", port=PORT, log_level="warning", lifespan="off")
