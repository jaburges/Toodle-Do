"""Optional loopback test. Run with the backend's Python environment."""

import io
import json
import os
import secrets
import socket
import tempfile
import threading
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch
from zoneinfo import ZoneInfo

import uvicorn

from backend.toodle.database import Database
from backend.toodle.main import create_app
from migration.__main__ import main
from migration.transport import Destination, request

HERE = Path(__file__).parent


class LocalBackend(unittest.TestCase):
    def test_import_repeat_edit_undo(self):
        token = secrets.token_hex(24)
        with tempfile.TemporaryDirectory(dir=HERE) as folder, socket.socket() as listener:
            directory = Path(folder)
            listener.bind(("127.0.0.1", 0))
            url = f"http://127.0.0.1:{listener.getsockname()[1]}"
            db = Database(directory / "test.db", token, ZoneInfo("UTC"))
            app = create_app(db, scheduler=False)
            ready = threading.Event()

            class Server(uvicorn.Server):
                async def startup(self, sockets=None):
                    await super().startup(sockets)
                    ready.set()

            server = Server(uvicorn.Config(app, log_level="error"))
            thread = threading.Thread(target=server.run, kwargs={"sockets": [listener]}, daemon=True)
            thread.start()
            try:
                self.assertTrue(ready.wait(10), "Loopback backend failed to start")
                self.exercise(url, token, directory)
            finally:
                server.should_exit = True
                thread.join(10)

    def exercise(self, url, token, folder):
        def run(*args, expected=0):
            output = io.StringIO()
            with patch.dict(os.environ, TOODLE_TOKEN=token), redirect_stdout(output):
                code = main([*map(str, args), "--server", url])
            self.assertEqual(code, expected)
            return json.loads(output.getvalue())

        archive = HERE / "fixtures" / "example.json"
        journal = folder / "first.jsonl"
        destination = Destination(url, token)
        self.assertFalse(run("import", archive)["reconciled"])
        self.assertEqual(destination.read("tasks"), {})
        for path in (journal, folder / "second.jsonl"):
            result = run("import", archive, "--apply", "--journal", path)
            self.assertTrue(result["reconciled"])
            self.assertEqual(len(destination.read("tasks")), 2)
        self.assertEqual(run("undo", folder / "second.jsonl", "--apply")["results"], [])
        task = next(iter(destination.read("tasks")))
        request(url + "/v1/tasks/" + task, token, method="PATCH", data={"notes": "User edit"},
                headers={"If-Match": "1"})
        run("undo", journal)
        self.assertEqual(len(destination.read("tasks")), 2)
        result = run("undo", journal, "--apply", expected=2)
        self.assertCountEqual([r["state"] for r in result["results"]],
                              ["deleted", "deleted", "keptChanged", "keptNonempty"])
        retained = destination.read("tasks")
        self.assertEqual(list(retained), [task])
        self.assertEqual(retained[task]["notes"], "User edit")


if __name__ == "__main__":
    unittest.main()
