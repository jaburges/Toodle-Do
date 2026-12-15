from concurrent.futures import ThreadPoolExecutor

import pytest
from fastapi.testclient import TestClient

from toodle.main import create_app

TASK = {"title": "Send the launch brief", "listId": "work"}
LINK = {
    "provider": "Outlook",
    "account": "Work",
    "containerId": "001",
    "objectType": "event",
    "objectId": "event-id",
    "url": None,
}
V1 = {"If-Match": "1"}


def test_required_secret(monkeypatch):
    monkeypatch.setenv("TOODLE_TOKEN", "too-short")
    with pytest.raises(ValueError, match="TOODLE_TOKEN"):
        create_app()


def test_contract_seed_and_restart(client, db):
    assert client.get("/health", headers={"Authorization": ""}).status_code == 200
    for auth in ["", "Basic test", "Bearer wrong"]:
        assert client.get("/v1/lists", headers={"Authorization": auth}).status_code == 401
    lists = client.get("/v1/lists").json()
    assert lists == [
        {"id": name.lower(), "name": name, "color": color, "icon": None, "version": 1}
        for name, color in [("Work", "ocean"), ("Personal", "iris"), ("Home", "honey")]
    ]
    assert client.delete("/v1/lists/home", headers=V1).status_code == 204
    response = client.post("/v1/tasks", json=TASK)
    assert response.status_code == 201
    item = response.json()
    assert item == {
        **TASK,
        "id": item["id"],
        "notes": "",
        "done": False,
        "starred": False,
        "priority": "normal",
        "day": None,
        "dueAt": None,
        "dueDate": None,
        "remindAt": None,
        "startAt": None,
        "repeatRule": None,
        "tags": [],
        "categories": [],
        "steps": [],
        "fields": {},
        "links": [],
        "version": 1,
    }
    with TestClient(create_app(db, scheduler=False), headers=client.headers) as restarted:
        assert restarted.get("/v1/lists").json() == lists[:2]
        assert restarted.get("/v1/tasks").json() == [item]


@pytest.mark.parametrize(
    "item_id", ["", "a.b", "today", "planned", "important", "a" * 101, "a b", "a/b"]
)
def test_invalid_list_ids(client, item_id):
    response = client.post("/v1/lists", json={"id": item_id, "name": "New"})
    assert response.status_code == 422 and "detail" in response.json()


def test_complete_record_and_partial_changes(client):
    path = "/v1/tasks/A_1"
    saved = client.post(
        "/v1/tasks",
        json={
            **TASK,
            "id": "A_1",
            "dueAt": "2026-10-01T01:00:01.992+02:00",
            "day": "2026-10-03",
            "remindAt": "2026-09-29T23:00:00Z",
            "startAt": "2026-09-01T00:00:00Z",
            "priority": "low",
            "notes": "Créer",
            "tags": ["ops"],
            "categories": ["work"],
            "steps": [{"id": "s", "title": "Figures", "done": False}],
            "links": [LINK, {**LINK, "account": "personal"}],
        },
    ).json()
    assert saved["dueAt"] == "2026-09-30T23:00:01Z"
    assert client.get(path.lower()).status_code == 404
    assert client.get("/v1/tasks", params={"q": "créer FIGURES personal"}).json() == [saved]
    assert client.get("/v1/tasks?listId=personal").json() == []
    assert client.get("/v1/tasks?listId=work&done=false").json() == [saved]
    assert client.delete("/v1/lists/work", headers=V1).status_code == 409
    assert client.patch(path, json={"dueDate": "2026-10-03"}, headers=V1).status_code == 422
    changes = {"dueAt": None, "dueDate": "2026-10-03", "starred": True, "listId": "home"}
    assert client.patch(path, headers=V1, json=changes).json() == {**saved, **changes, "version": 2}
    assert client.delete("/v1/lists/work", headers=V1).status_code == 204
    assert client.get(path).json()["links"][0] == LINK


@pytest.mark.parametrize(
    "invalid",
    [
        {"title": "  "},
        {"title": None},
        {"done": 1},
        {"priority": "critical"},
        {"version": 2},
        {"day": "2026-02-29"},
        {"dueDate": "20260101"},
        {"dueAt": "2026-04-03T12:00:00"},
        {"remindAt": "2026-04-03T12:00:00+25:00"},
        {"repeatRule": "weekday"},
        {"timeZone": "Wrong"},
        {"tags": [""]},
        {"unknown": 1},
        {"steps": [{"title": "x", "id": "a"}] * 2},
        {"links": [LINK, LINK]},
        {"links": [{**LINK, "objectId": 1}]},
        {"links": [{**LINK, "url": "https://name:pass@example.org"}]},
    ],
)
def test_invalid_tasks(client, invalid):
    assert client.post("/v1/tasks", json={**TASK, **invalid}).status_code == 422
    assert client.get("/v1/tasks").json() == []


@pytest.mark.parametrize(
    "kind,good,bad",
    [
        ("text", "Hi", False),
        ("checkbox", "false", "False"),
        ("number", "-15.4", "nan"),
        ("date", "2024-02-29", "2026-02-29"),
        ("url", "https://example.org", "file:///test"),
    ],
)
def test_custom_fields(client, kind, good, bad):
    definition = {"id": "f", "name": "Project", "kind": kind}
    assert client.post("/v1/fields", json=definition).json() == {**definition, "version": 1}
    assert (
        client.post("/v1/fields", json={**definition, "id": "b", "name": "project "}).status_code
        == 409
    )
    assert client.post("/v1/tasks", json={**TASK, "fields": {"f": bad}}).status_code == 422
    assert client.post("/v1/tasks", json={**TASK, "fields": {"missing": good}}).status_code == 404
    assert (
        client.post("/v1/tasks", json={**TASK, "id": "t", "fields": {"f": good}}).status_code == 201
    )
    assert client.delete("/v1/fields/f", headers=V1).status_code == 409
    assert client.patch("/v1/tasks/t", json={"fields": {}}, headers=V1).status_code == 200
    assert client.delete("/v1/fields/f", headers=V1).status_code == 204


def test_retry_conflicts_and_concurrency(client, db):
    key = {"Idempotency-Key": "same-create"}

    def create(_):
        return client.post("/v1/tasks", json=TASK, headers=key).json()

    with ThreadPoolExecutor(8) as pool:
        items = list(pool.map(create, range(16)))
    assert all(item == items[0] for item in items)
    path = f"/v1/tasks/{items[0]['id']}"
    assert (
        client.post("/v1/tasks", json={**TASK, "title": "different"}, headers=key).status_code
        == 409
    )
    assert client.patch(path, json={"done": True}).status_code == 428
    assert client.delete(path, headers={"If-Match": '"1"'}).status_code == 422
    assert client.patch(path, headers=V1, json={"id": "another"}).status_code == 422

    def update(n):
        return client.patch(
            path, headers={**V1, "Idempotency-Key": f"patch-{n}"}, json={"notes": str(n)}
        )

    with ThreadPoolExecutor(8) as pool:
        results = list(pool.map(update, range(8)))
    assert sorted(r.status_code for r in results) == [200] + [412] * 7
    winner = client.get(path).json()
    assert update(int(winner["notes"])).json() == winner
    assert client.delete(path, headers=V1).status_code == 412
    delete = {"If-Match": "2", "Idempotency-Key": "delete"}
    assert client.delete(path, headers=delete).status_code == 204
    with TestClient(create_app(db, scheduler=False), headers=client.headers) as restarted:
        assert restarted.delete(path, headers=delete).status_code == 204
        assert restarted.post("/v1/tasks", json=TASK, headers=key).json() == items[0]
        assert restarted.get("/v1/tasks").json() == []
        assert [a["version"] for a in restarted.get("/v1/audit").json()] == [1, 2, 3]


def test_token_lifecycle(client, db):
    key = {"Idempotency-Key": "issue"}
    agent = client.post("/v1/agents", json={"name": "Example"}, headers=key).json()
    assert client.post("/v1/agents", json={"name": "Example"}, headers=key).json() == agent
    token = agent.pop("token")
    assert agent["role"] == "off"
    assert client.get("/v1/agents").json() == [agent]
    with db.connection() as conn:
        assert token not in "\n".join(conn.iterdump())
    auth = {"Authorization": f"Bearer {token}"}
    path = f"/v1/agents/{agent['id']}"
    assert client.get("/v1/tasks", headers=auth).status_code == 403
    assert client.patch(path, json={"role": "read"}).status_code == 200
    assert client.get("/v1/tasks", headers=auth).status_code == 200
    for endpoint in ["agents", "alerts", "audit"]:
        assert client.get(f"/v1/{endpoint}", headers=auth).status_code == 403
    assert client.post("/v1/tasks", headers=auth, json=TASK).status_code == 403
    assert client.patch(path, headers=auth, json={"role": "write"}).status_code == 403
    assert client.delete(path).status_code == 204
    assert client.get("/v1/lists", headers=auth).status_code == 401
    assert client.post("/v1/agents", json={"name": "Example"}, headers=key).status_code == 409


def test_independent_grants_and_actor_keys(client, agent):
    agent_id, headers = agent("write")
    path = "/v1/agents/" + agent_id
    first = client.post("/v1/tasks", headers={**headers, "Idempotency-Key": "a"}, json=TASK).json()
    second = client.post("/v1/tasks", headers={"Idempotency-Key": "a"}, json=TASK).json()
    assert first["id"] != second["id"]
    definition = {"name": "Project", "kind": "text"}
    assert client.post("/v1/fields", json=definition, headers=headers).status_code == 403
    client.patch(path, json={"canCreateFields": True})
    assert client.post("/v1/fields", json=definition, headers=headers).status_code == 201
    assert client.delete("/v1/tasks/" + first["id"], headers={**headers, **V1}).status_code == 403
    client.patch(path, json={"canDelete": True})
    assert client.delete("/v1/tasks/" + first["id"], headers={**headers, **V1}).status_code == 204
    assert client.get("/v1/audit").json()[-1]["actor"] == agent_id


@pytest.mark.parametrize("scenario", ["approve", "dismiss", "stale", "revoked"])
def test_atomic_proposals(client, agent, scenario):
    agent_id, headers = agent("suggest")
    _, other = agent("suggest")
    client.post("/v1/tasks", json={**TASK, "id": "t"})
    field = {"id": "f", "name": "Field", "kind": "checkbox"}
    body = {
        "summary": "Add status",
        "changes": {
            "operations": [
                {"collection": "fields", "action": "create", "data": field},
                {
                    "collection": "tasks",
                    "action": "patch",
                    "id": "t",
                    "version": 1,
                    "data": {"fields": {"f": "true"}},
                },
            ]
        },
    }
    key = {**headers, "Idempotency-Key": "submit"}
    proposal = client.post("/v1/proposals", headers=key, json=body).json()
    assert client.post("/v1/proposals", headers=key, json=body).json() == proposal
    assert client.get("/v1/proposals").json() == [proposal]
    assert client.get("/v1/proposals", headers=other).json() == []
    assert client.get("/v1/fields").json() == []
    path = "/v1/proposals/" + proposal["id"]
    assert client.post(path + "/approve", headers=headers).status_code == 403
    if scenario == "stale":
        client.patch("/v1/tasks/t", json={"title": "New title"}, headers=V1)
        assert client.post(path + "/approve").status_code == 412
    if scenario == "revoked":
        client.delete(f"/v1/agents/{agent_id}")
        assert client.post(path + "/approve").status_code == 409
    if scenario == "approve":
        decide = {"Idempotency-Key": "approve"}
        assert client.post(path + "/approve", headers=decide).status_code == 200
        assert client.post(path + "/approve", headers=decide).status_code == 200
        assert client.get("/v1/tasks/t").json()["fields"] == {"f": "true"}
        writes = client.get("/v1/audit").json()[-3:]
        assert all(a["proposalId"] == proposal["id"] and a["actor"] == "owner" for a in writes)
    else:
        assert client.get("/v1/fields").json() == []
        assert client.get("/v1/tasks/t").json()["fields"] == {}
        assert client.post(path + "/dismiss").status_code == 200
    assert client.post(path + "/approve").status_code == 409
    assert client.get("/v1/proposals").json() == []
