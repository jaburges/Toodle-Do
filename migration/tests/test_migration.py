import io
import json
import os
import stat
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

from migration import graph
from migration.__main__ import main
from migration.mapping import preview
from migration.transfer import transfer, undo
from migration.transport import Destination, HTTPFailure

HERE = Path(__file__).parent
FIXTURE = HERE / "fixtures" / "example.json"


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        self.archive = json.loads(FIXTURE.read_text(encoding="utf-8"))
        self.tasks = self.archive["lists"][0]["tasks"]

    def test_mapping(self):
        report = preview(self.archive)
        self.assertIn("My Day membership", report["unsupported"])
        group, empty = report["lists"]
        self.assertTrue(group["warnings"])
        self.assertEqual(group["counts"], {"total": 2, "open": 1, "completed": 1})
        self.assertEqual(empty["counts"]["total"], 0)
        first, second = group["tasks"]
        task = first["record"]
        self.assertEqual(task["dueDate"], "2026-03-08")
        self.assertIsNone(task["dueAt"])
        self.assertEqual(task["startAt"], "2026-03-07T16:15:00Z")
        self.assertEqual(task["remindAt"], "2026-03-08T15:15:00Z")
        self.assertEqual(task["timeZone"], "America/Los_Angeles")
        self.assertEqual(task["repeatRule"], "weekly")
        self.assertEqual(task["priority"], "high")
        self.assertFalse(task["starred"])
        self.assertIsNone(task["day"])
        self.assertEqual(task["categories"], ["Family", "Food"])
        self.assertEqual(task["tags"], ["home", "weekend"])
        self.assertEqual(task["notes"], "Two coffees\nCheck receipt.")
        self.assertEqual([s["done"] for s in task["steps"]], [True, False])
        self.assertEqual(task["links"][0]["account"], "sample.owner")
        self.assertEqual(task["links"][0]["containerId"], "list/1=")
        self.assertEqual(task["links"][1]["objectId"], "mail-42")
        self.assertEqual(task["links"][1]["url"], "https://example.org/message")
        self.assertEqual(first["files"][0]["size"], 3)
        self.assertNotIn("contentBytes", json.dumps(report))
        self.assertEqual(second["record"]["dueAt"], "2026-11-01T21:15:00Z")
        self.assertTrue(second["record"]["done"])
        self.assertIsNone(second["record"]["remindAt"])
        self.assertIsNone(second["record"]["repeatRule"])
        self.assertIn("Missing attachment", str(second["warnings"]))
        self.assertIn("Unsupported recurrence", str(second["warnings"]))

    def test_midnight_and_dst(self):
        first = preview(self.archive, midnight_timed=True)["lists"][0]["tasks"][0]["record"]
        self.assertEqual(first["dueAt"], "2026-03-08T08:00:00Z")
        self.assertIsNone(first["dueDate"])
        value = self.tasks[0]["dueDateTime"]
        for timestamp in ("2026-03-08T02:15:00", "2026-11-01T01:15:00"):
            value["dateTime"] = timestamp
            with self.assertRaisesRegex(ValueError, "Ambiguous or nonexistent"):
                preview(self.archive)
        value["dateTime"] = "2026-11-01T01:15:00-08:00"
        row = preview(self.archive)["lists"][0]["tasks"][0]["record"]
        self.assertEqual(row["dueAt"], "2026-11-01T09:15:00Z")
        value["timeZone"] = "Unknown/Invalid"
        with self.assertRaisesRegex(ValueError, "Unknown time zone"):
            preview(self.archive)

    def test_invalid_records_rejected(self):
        for changes in ({"title": " "}, {"importance": "loud"}, {"tags": "not an array"},
                        {"isReminderOn": "false"}, {"id": "b"}, {"checklistItems": None},
                        {"attachments": [{"id": "one", "size": 100, "contentBytes": "YQ=="}]}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                archive = deepcopy(self.archive)
                archive["lists"][0]["tasks"][0].update(changes)
                preview(archive)

    def test_account_scope(self):
        first = preview(self.archive)["lists"][0]
        self.archive.update(accountId="other.organization", accountType="work")
        second = preview(self.archive)["lists"][0]
        self.assertNotEqual(first["record"]["id"], second["record"]["id"])
        self.assertNotEqual(first["tasks"][0]["record"]["id"], second["tasks"][0]["record"]["id"])

    @patch("migration.graph.msal")
    def test_device_login(self, msal):
        app = msal.PublicClientApplication.return_value
        app.initiate_device_flow.return_value = {"message": "Sign in", "user_code": "dummy"}
        app.acquire_token_by_device_flow.return_value = {"access_token": "test"}
        app.acquire_token_silent.return_value = {"access_token": "refreshed"}
        app.get_accounts.return_value = [{"home_account_id": "sample.owner"}]
        for kind, tenant in (("personal", "consumers"), ("work", "organizations")):
            with redirect_stderr(io.StringIO()):
                account, token = graph.login("client", kind)
            self.assertEqual(account, "sample.owner")
            self.assertEqual(token(), "refreshed")
            msal.PublicClientApplication.assert_called_with(
                "client", authority="https://login.microsoftonline.com/" + tenant)
            app.initiate_device_flow.assert_called_with(scopes=["Tasks.Read"])

    @patch("migration.graph.login", return_value=("sample.owner", lambda: "test"))
    def test_capture_all_pages_and_files(self, login):
        groups = deepcopy(self.archive["lists"])
        tasks = groups[0].pop("tasks")
        groups[1].pop("tasks")
        root = graph.ROOT
        parent = root + "/list%2F1%3D/tasks"
        replies = {}

        def paginate(url, items):
            replies[url] = {"value": items[:1], "@odata.nextLink": url + "?$skiptoken=x"}
            replies[url + "?$skiptoken=x"] = {"value": items[1:]}

        paginate(root, groups)
        paginate(parent, tasks)
        paginate(root + "/list2/tasks", [])
        for task, key in zip(tasks, ["a%2Fb%2B", "b"]):
            for child in ("checklistItems", "linkedResources", "attachments"):
                paginate(f"{parent}/{key}/{child}", task.pop(child))
        replies[parent + "/a%2Fb%2B/attachments"]["value"][0].pop("contentBytes")

        def get(url, token, *, binary=False):
            self.assertEqual(token, "test")
            if url.endswith("/missing/$value"):
                raise HTTPFailure(403)
            if binary:
                self.assertTrue(url.endswith("/att%2F1/$value"))
                return b"abc"
            return replies.pop(url)

        with patch("migration.graph.request", side_effect=get):
            archive = graph.capture("client", "personal")
        self.assertEqual(replies, {})
        self.assertEqual(archive["lists"], self.archive["lists"])

    def test_pagination_rejects_cross_host_and_loops(self):
        for url in ("https://example.org/untrusted", graph.ROOT):
            page = {"value": [], "@odata.nextLink": url}
            with patch("migration.graph.request", return_value=page) as get:
                with self.assertRaisesRegex(ValueError, "pagination"):
                    list(graph.pages(graph.ROOT, lambda: "test"))
                get.assert_called_once()


class TransferTests(unittest.TestCase):
    def setUp(self):
        self.archive = json.loads(FIXTURE.read_text(encoding="utf-8"))
        folder = tempfile.TemporaryDirectory(dir=HERE)
        self.addCleanup(folder.cleanup)
        self.journal = Path(folder.name) / "import.jsonl"
        self.destination = Destination("https://example.org", "test")
        self.db = {"lists": {"work": {"id": "work", "name": "Work", "version": 1}}, "tasks": {}}
        self.keys = set()
        self.conflict = None
        mock = patch("migration.transport.request", side_effect=self.request)
        self.addCleanup(mock.stop)
        self.http = mock.start()

    def request(self, url, token, *, method="GET", data=None, headers=None):
        self.assertEqual(token, "test")
        _, prefix, collection, *parts = urlsplit(url).path.split("/")
        self.assertEqual(prefix, "v1")
        rows = self.db[collection]
        if method == "GET":
            return deepcopy(list(rows.values()))
        key = headers["Idempotency-Key"]
        self.assertNotIn(key, self.keys)
        self.keys.add(key)
        if method == "POST":
            self.assertNotIn(data["id"], rows)
            if collection == "tasks":
                self.assertIn(data["listId"], self.db["lists"])
            saved = rows[data["id"]] = dict(data, version=1)
            return deepcopy(saved)
        self.assertEqual(method, "DELETE")
        self.assertEqual(headers["If-Match"], "1")
        if self.conflict == parts[0]:
            raise HTTPFailure(412)
        del rows[parts[0]]

    def apply(self, journal=None):
        return transfer(preview(self.archive), self.destination, journal or self.journal)

    def test_dry_run_and_required_arguments(self):
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            self.assertEqual(main(["import", str(FIXTURE)]), 0)
            self.assertEqual(main(["import", str(FIXTURE), "--apply"]), 1)
            self.http.assert_not_called()
            with patch.dict(os.environ, TOODLE_TOKEN="test"):
                self.assertEqual(main(["import", str(FIXTURE), "--server", self.destination.server]), 0)
        self.assertFalse(self.keys)
        self.assertFalse(self.journal.exists())
        self.assertEqual(self.http.call_count, 2)
        with self.assertRaises(ValueError):
            Destination("http://example.org", "test")

    def test_repeat_and_undo_only_this_run(self):
        self.assertTrue(self.apply()["reconciled"])
        self.assertEqual(len(self.keys), 4)
        self.assertEqual(stat.S_IMODE(self.journal.stat().st_mode), 0o600)
        repeat = self.journal.with_suffix(".repeat")
        self.assertTrue(self.apply(repeat)["reconciled"])
        self.assertEqual(len(self.keys), 4)
        self.assertEqual(undo(repeat, self.destination, True)["results"], [])
        plan = undo(self.journal, self.destination)
        self.assertTrue(all(r["state"] == "wouldDelete" for r in plan["results"]))
        self.assertEqual(len(self.keys), 4)
        undo(self.journal, self.destination, True)
        self.assertEqual(list(self.db["lists"]), ["work"])
        self.assertFalse(self.db["tasks"])
        again = undo(self.journal, self.destination, True)
        self.assertTrue(all(r["state"] == "alreadyAbsent" for r in again["results"]))

    def test_undo_skips_edits_even_when_reverted_or_version_unchanged(self):
        self.apply()
        first, second = self.db["tasks"].values()
        first["version"] += 1
        second["notes"] = "keep me"
        plan = self.apply(self.journal.with_suffix(".repeat"))
        self.assertFalse(plan["reconciled"])
        self.assertEqual(second["notes"], "keep me")
        states = [r["state"] for r in undo(self.journal, self.destination, True)["results"]]
        self.assertCountEqual(states, ["keptChanged", "keptChanged", "keptNonempty", "deleted"])
        self.assertEqual(len(self.db["tasks"]), 2)

    def test_undo_race_and_server_binding(self):
        self.apply()
        with self.assertRaisesRegex(ValueError, "destination"):
            undo(self.journal, Destination("https://other.example", "test"), True)
        self.conflict = next(iter(self.db["tasks"]))
        states = [r["state"] for r in undo(self.journal, self.destination, True)["results"]]
        self.assertCountEqual(states, ["keptConflict", "deleted", "keptNonempty", "deleted"])
        self.assertIn(self.conflict, self.db["tasks"])

    def test_possible_move_is_not_duplicated(self):
        self.apply()
        moved = self.archive["lists"][0]["tasks"].pop()
        moved["id"] = "new-id"
        self.archive["lists"][1]["tasks"].append(moved)
        report = self.apply(self.journal.with_suffix(".repeat"))
        self.assertFalse(report["reconciled"])
        self.assertEqual(report["lists"][1]["tasks"][0]["state"], "possibleMove")
        self.assertEqual(len(self.db["tasks"]), 2)


if __name__ == "__main__":
    unittest.main()
