"""A real app behind the pinned mock HMC, for the probes that run one (news-follow-probe, archive-folders-probe): the
mock signs in and lists the app, and every request under the app's path goes to the app's own server."""
import contextlib
import http.client
import json
import os
import pathlib
import plistlib
import re
import runpy
import signal
import socket
import subprocess
import time
from app_bundle import app_bundle_id

ROOT = pathlib.Path(__file__).resolve().parents[1]
DEVICE = os.environ.get("HM_PROBE_DEVICE", "EFCF49F6-4A74-422E-B934-E97F234238B9")
LEVELS = {"alice": "admin"}   # the mock's other people are members


@contextlib.contextmanager
def server(command, log):
    """`command` with a free port after it, until the port answers."""
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    with log.open("w") as f:
        app = subprocess.Popen([*map(str, command), str(port)], stdout=f, stderr=f)
        try:
            for _ in range(160):
                with contextlib.suppress(OSError):
                    socket.create_connection(("127.0.0.1", port), 1).close()
                    break
                if app.poll() is not None:
                    raise SystemExit("The app did not start: " + str(log))
                time.sleep(0.25)
            else:
                raise SystemExit("The app did not answer: " + str(log))
            yield port
        finally:
            app.terminate()
            app.wait(10)


def proxied(port, writes, state, *, app, product, name, watched, icon=None):
    """For pinch-fixture's `configure`. `watched` is what of the paths counts as a write; `/__stand/offline` and
    `/__stand/online` take the connection away and give it back."""
    base = f"/{app}/"

    def configure(mock):
        mock.DEMO_CONTRACT.update(app=app, name=name, base_path="/" + app)
        apps = mock.hmc_apps
        mock.hmc_apps = lambda sub: [{**row, "product": product, "icon": icon} for row in apps(sub)]

        def wrap(method, original):
            def call(handler):
                path = handler.path.split("?")[0]
                if path in ("/__stand/offline", "/__stand/online"):
                    state["offline"] = path.endswith("offline")
                    return handler.send(200, {})
                if state.get("offline"):
                    with contextlib.suppress(OSError):
                        handler.connection.shutdown(2)
                    handler.close_connection = True
                    return None
                if not path.startswith(base):
                    return original(handler) if original else handler.send(405, {})
                who = handler.identity()
                size = int(handler.headers.get("Content-Length") or 0)
                body = handler.rfile.read(size) if size else None
                held = {k: v for k, v in handler.headers.items() if k.lower() not in ("host", "authorization", "cookie", "content-length", "connection", "accept-encoding")}
                if who:
                    held["X-Stand"] = who["sub"] + ":" + LEVELS.get(who["sub"], "user")
                c = http.client.HTTPConnection("127.0.0.1", port, timeout=30)
                c.request(method, handler.path, body, held)
                r = c.getresponse()
                data = r.read()
                if method != "GET" and re.search(watched, path):
                    writes.append({"method": method, "path": path, "body": json.loads(body) if body else None, "status": r.status})
                handler.send_response(r.status)
                for k, v in r.getheaders():
                    if k.lower() not in ("transfer-encoding", "connection", "content-length", "server", "date"):
                        handler.send_header(k, v)
                handler.send_header("Content-Length", str(len(data)))
                handler.end_headers()
                handler.wfile.write(data)
                return None
            return call
        for method in ("GET", "POST", "PUT", "PATCH", "DELETE"):
            setattr(mock.H, "do_" + method, wrap(method, getattr(mock.H, "do_" + method, None)))
    return configure


def serve(out, origin):
    """Keeps the stand up until it is told to stop, for a look by hand or from Android."""
    (out / "origin").write_text(origin)
    print(origin, flush=True)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(SystemExit(0)))   # stops the app's server with it
    while True:
        time.sleep(60)


def checks(runner, out, name, environment, only=None):
    """One class of HMobilePinchUITests on the probe's simulator, with the app installed anew: (exit code, {test: result})."""
    helpers = runpy.run_path(str(ROOT / "scripts/pinch-probe"))
    products = runner.resolve() / "Build/Products"
    config = helpers["expand_testroot"](plistlib.loads(next(products.glob("HMobilePinch_*.xctestrun")).read_bytes()), products)
    target = list(helpers["xctestrun_targets"](config))[0]
    target.setdefault("TestingEnvironmentVariables", {}).update(environment)
    target["UITargetAppPath"] = str(products / "Debug-iphonesimulator/HMobile.app")
    bundle_id = app_bundle_id(target["UITargetAppPath"])
    path = out / "checks.xctestrun"
    path.write_bytes(plistlib.dumps(config))
    for command in [["uninstall", DEVICE, bundle_id], ["install", DEVICE, target["UITargetAppPath"]],
                    ["privacy", DEVICE, "revoke", "photos", bundle_id]]:
        subprocess.run(["xcrun", "simctl"] + command, stdout=subprocess.DEVNULL, check=command[0] != "uninstall")
    with (out / "test.log").open("w") as log:
        code = subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(path),
            "-destination", "platform=iOS Simulator,id=" + DEVICE, "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
            f"-only-testing:HMobilePinchUITests/{name}" + ("/" + only if only else ""),
            "-resultBundlePath", str(out / "checks.xcresult")], stdout=log, stderr=subprocess.STDOUT).returncode
    return code, dict(re.findall(r"Test Case '-\[HMobilePinchUITests." + name + r" (\w+)\]' (passed|failed)", (out / "test.log").read_text()))
