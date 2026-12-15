"""Start a disposable instance of the repository API, never an existing server."""

import os
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from zoneinfo import ZoneInfo

import uvicorn

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT.parent / "backend"))
from toodle.database import Database
from toodle.main import create_app


def run():
    os.environ.pop("TOODLE_WEBHOOK_URL", None)
    token = secrets.token_urlsafe(32)
    local = ROOT / ".local"
    local.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=local) as tmp, socket.socket() as sock:
        db = Database(Path(tmp) / "test.db", token, ZoneInfo("UTC"))
        sock.bind(("127.0.0.1", 0))
        app = create_app(db, scheduler=False)
        server = uvicorn.Server(uvicorn.Config(app, log_level="warning"))
        worker = threading.Thread(target=server.run, kwargs={"sockets": [sock]}, daemon=True)
        worker.start()
        try:
            deadline = time.monotonic() + 10
            while not server.started:
                if not worker.is_alive() or time.monotonic() > deadline:
                    raise RuntimeError("Test API did not start")
                time.sleep(0.02)
            subprocess.run(
                ["dotnet", "run", "--project", "Tests", "--", "--loopback", str(sock.getsockname()[1])],
                cwd=ROOT, env={**os.environ, "TOODLE_TEST_TOKEN": token}, check=True,
            )
        finally:
            server.should_exit = True
            worker.join(timeout=10)


if __name__ == "__main__":
    run()
