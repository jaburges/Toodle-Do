import secrets
from zoneinfo import ZoneInfo

import pytest
from fastapi.testclient import TestClient

from toodle.database import Database
from toodle.main import create_app


@pytest.fixture
def db(tmp_path, monkeypatch):
    monkeypatch.delenv("TOODLE_WEBHOOK_URL", raising=False)
    return Database(tmp_path / "test.db", secrets.token_urlsafe(32), ZoneInfo("UTC"))


@pytest.fixture
def client(db):
    with TestClient(
        create_app(db, scheduler=False), headers={"Authorization": f"Bearer {db.owner}"}
    ) as owner:
        yield owner


@pytest.fixture
def agent(client):
    def create(role="off", **flags):
        response = client.post("/v1/agents", json={"name": f"test-{role}", "role": role, **flags})
        assert response.status_code == 201, response.text
        data = response.json()
        return data["id"], {"Authorization": "Bearer " + data["token"]}

    return create
