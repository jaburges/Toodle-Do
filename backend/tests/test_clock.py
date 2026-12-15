import json
from datetime import datetime, time, timedelta
from http.server import BaseHTTPRequestHandler, HTTPServer
from threading import Thread

import httpx
import pytest

from toodle.alerts import Settings, claim, enqueue, tick

NOW = datetime.fromisoformat("2026-12-15T12:00:00Z")
TASK = {"id": "a", "listId": "work", "title": "Check figures"}
V1 = {"If-Match": "1"}


def test_quiet_hours_dedup_and_restart(client, db):
    config = Settings(daily=time(7))
    client.post(
        "/v1/tasks",
        json={**TASK, "remindAt": "2026-12-14T23:00:00Z", "dueAt": "2026-12-15T01:00:00Z"},
    )
    tick(db, config, NOW.replace(hour=6))
    assert client.get("/v1/alerts").json() == []
    tick(db, config, NOW.replace(hour=7))
    db.initialize()
    client.patch("/v1/tasks/a", headers=V1, json={"title": "Still due"})
    tick(db, config, NOW)
    rows = client.get("/v1/alerts").json()
    assert sorted(row["kind"] for row in rows) == ["daily", "overdue"]
    assert all(row["attempts"] == 1 and row["status"] == "recorded" for row in rows)
    tick(db, config, NOW + timedelta(days=1))
    assert [row["kind"] for row in client.get("/v1/alerts").json()].count("daily") == 2


def test_digest_during_overnight_quiet_moves_to_wake_up(client, db):
    config = Settings(daily=time(23))
    client.post("/v1/tasks", json=TASK)
    tick(db, config, NOW.replace(hour=23))
    tick(db, config, NOW.replace(day=16, hour=7))
    tick(db, config, NOW.replace(day=16, hour=9))
    (row,) = client.get("/v1/alerts").json()
    assert row["scheduledAt"] == "2026-12-16T07:00:00Z"


def test_reminder_due_overdue_and_all_day(client, db):
    config = Settings(daily=None)
    client.post(
        "/v1/tasks",
        json={**TASK, "remindAt": "2026-12-15T11:00:00Z", "dueAt": "2026-12-15T12:00:00Z"},
    )
    client.post(
        "/v1/tasks",
        json={**TASK, "id": "b", "dueDate": "2026-12-15", "timeZone": "America/Los_Angeles"},
    )
    for hour in (11, 12, 13, 14, 17):
        tick(db, config, NOW.replace(hour=hour))
    rows = client.get("/v1/alerts").json()
    assert [(r["taskId"], r["kind"]) for r in reversed(rows)] == [
        ("a", "reminder"),
        ("a", "due"),
        ("a", "overdue"),
        ("b", "due"),
    ]
    tick(db, config, NOW.replace(day=16, hour=17))
    assert client.get("/v1/alerts").json()[0]["kind"] == "overdue"


@pytest.mark.parametrize("edit", [{"done": True}, {"remindAt": "2026-12-16T12:00:00Z"}, None])
def test_completion_deletion_and_snooze_before_dispatch(client, db, edit):
    config = Settings(webhook="http://localhost/fake", daily=None)
    client.post("/v1/tasks", json={**TASK, "remindAt": "2026-12-15T12:00:00Z"})
    enqueue(db, config, NOW)
    assert client.get("/v1/alerts").json()[0]["status"] == "pending"
    if edit:
        client.patch("/v1/tasks/a", headers=V1, json=edit)
    else:
        client.delete("/v1/tasks/a", headers=V1)
    assert claim(db, config, NOW) is None
    assert client.get("/v1/alerts").json()[0]["status"] == "cancelled"


def test_webhook_retry_after_crash_and_refresh(client, db):
    config = Settings(webhook="http://localhost/fake", daily=None)
    client.post(
        "/v1/tasks",
        json={**TASK, "dueAt": "2026-12-15T12:00:00Z", "remindAt": "2026-12-15T12:00:00Z"},
    )
    enqueue(db, config, NOW)
    original, _ = claim(db, config, NOW)
    assert original["kind"] == "due"
    db.initialize()
    assert claim(db, config, NOW) is None
    sent = []

    def send(url, item):
        sent.append(item)
        if len(sent) == 1:
            raise httpx.ConnectTimeout("simulated error")

    tick(db, config, NOW + timedelta(minutes=3), send)
    assert len(sent) == 1
    client.patch("/v1/tasks/a", headers=V1, json={"title": "Edited"})
    tick(db, config, NOW + timedelta(minutes=5), send)
    assert len(sent) == 2 and sent[1]["id"] == original["id"]
    assert sent[1]["tasks"][0]["title"] == "Edited"
    assert client.get("/v1/alerts").json()[0]["attempts"] == 3


def test_webhook_http_on_loopback_and_digest_recheck(client, db):
    received = []

    class Webhook(BaseHTTPRequestHandler):
        def do_POST(self):
            received.append(
                (
                    self.headers["Idempotency-Key"],
                    json.loads(self.rfile.read(int(self.headers["Content-Length"]))),
                )
            )
            self.send_response(204)
            self.end_headers()

    with HTTPServer(("127.0.0.1", 0), Webhook) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            config = Settings(webhook=f"http://127.0.0.1:{server.server_port}/hook")
            client.post("/v1/tasks", json={**TASK, "notes": "not in webhook"})
            client.post("/v1/tasks", json={**TASK, "id": "b"})
            enqueue(db, config, NOW)
            client.patch("/v1/tasks/b", json={"done": True}, headers=V1)
            tick(db, config, NOW)
            tick(db, config, NOW)
            assert len(received) == 1
            key, item = received[0]
            assert item["id"] == key and item["kind"] == "daily"
            assert [task["id"] for task in item["tasks"]] == ["a"]
            assert "notes" not in item["tasks"][0]
        finally:
            server.shutdown()
            thread.join(5)


@pytest.mark.parametrize(
    "rule,start,next_due",
    [
        ("daily", "2026-03-07T17:00:00Z", "2026-03-08T16:00:00Z"),
        ("weekly", "2026-10-31T16:00:00Z", "2026-11-07T17:00:00Z"),
        ("yearly", "2024-02-29T17:00:00Z", "2025-02-28T17:00:00Z"),
    ],
)
def test_repeat_wall_clock_and_exactly_one_successor(client, rule, start, next_due):
    item = {
        **TASK,
        "day": "2024-02-29",
        "dueAt": start,
        "repeatRule": rule,
        "timeZone": "America/Los_Angeles",
        "steps": [{"id": "s", "title": "Check", "done": True}],
    }
    client.post("/v1/tasks", json=item)
    for n, done in [(1, True), (1, True), (2, False), (3, True)]:
        headers = {"If-Match": str(n), "Idempotency-Key": str(n)}
        assert client.patch("/v1/tasks/a", json={"done": done}, headers=headers).status_code == 200
    original, following = client.get("/v1/tasks").json()
    assert original["done"] and original["version"] == 4
    assert following["version"] == 1 and following["day"] is None and not following["done"]
    assert following["dueAt"] == next_due and not following["steps"][0]["done"]


def test_monthly_anchor_and_completed_import(client):
    item = {**TASK, "dueDate": "2026-01-31", "repeatRule": "monthly"}
    client.post("/v1/tasks", json={**item, "done": True, "id": "imported"})
    client.post("/v1/tasks", json=item)
    for expected in ("2026-01-31", "2026-02-28", "2026-03-31"):
        (current,) = client.get("/v1/tasks?done=false").json()
        assert current["dueDate"] == expected
        client.patch("/v1/tasks/" + current["id"], headers=V1, json={"done": True})
    (current,) = client.get("/v1/tasks?done=false").json()
    client.patch(
        "/v1/tasks/" + current["id"], headers=V1, json={"dueDate": "2026-04-15", "done": True}
    )
    (rescheduled,) = client.get("/v1/tasks?done=false").json()
    assert rescheduled["dueDate"] == "2026-05-15"
