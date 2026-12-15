"""Real loopback HTTP, official MCP SDK on both ends. No external accounts."""

import asyncio
import socket
from threading import Event, Thread

import httpx
import pytest
import uvicorn
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client

from toodle.main import create_app


@pytest.fixture
def server_url(db):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        app = create_app(db, scheduler=False)
        server = uvicorn.Server(uvicorn.Config(app, log_level="warning", ws="none"))
        thread = Thread(target=server.run, kwargs={"sockets": [sock]}, daemon=True)
        thread.start()
        try:
            for _ in range(500):
                if server.started:
                    break
                Event().wait(0.01)
            assert server.started
            yield f"http://127.0.0.1:{sock.getsockname()[1]}"
        finally:
            server.should_exit = True
            thread.join(10)
            assert not thread.is_alive()


async def call(session, name, /, **arguments):
    result = await session.call_tool(name, arguments)
    assert not result.isError, result.content
    return result.structuredContent


async def workflow(base, db):
    async with httpx.AsyncClient(
        base_url=base, headers={"Authorization": f"Bearer {db.owner}"}, trust_env=False
    ) as owner:
        assert (await owner.post("/mcp")).status_code == 403
        assert (await owner.post("/mcp", headers={"Authorization": ""})).status_code == 401
        agents = {}
        for role in ("read", "write", "suggest"):
            r = await owner.post(
                "/v1/agents",
                json={"name": role, "role": role, "canCreateFields": True, "canDelete": True},
            )
            assert r.status_code == 201, r.text
            agents[role] = r.json()

        async def exercise(role):
            agent = agents[role]
            headers = {"Authorization": "Bearer " + agent["token"]}
            async with httpx.AsyncClient(headers=headers, trust_env=False) as http:
                async with streamable_http_client(base + "/mcp", http_client=http) as (rx, tx, _):
                    async with ClientSession(rx, tx) as session:
                        await session.initialize()
                        tools = {tool.name for tool in (await session.list_tools()).tools}
                        assert {"list_lists", "search_tasks", "put_step", "create_task"} <= tools
                        for _ in range(3):
                            me = await call(session, "whoami")
                            assert me["id"] == agent["id"] and me["role"] == role
                        args = {
                            "title": "Review",
                            "listId": "work",
                            "idempotencyKey": "create",
                            "steps": [{"title": "Figures"}],
                        }
                        if role != "write":
                            assert (await session.call_tool("create_task", args)).isError
                        if role == "suggest":
                            proposal = await call(
                                session,
                                "propose_changes",
                                summary="New list",
                                changes={
                                    "operations": [
                                        {
                                            "collection": "lists",
                                            "action": "create",
                                            "data": {"id": "future", "name": "Future"},
                                        }
                                    ]
                                },
                                idempotencyKey="suggest",
                            )
                            assert (await owner.get("/v1/lists/future")).status_code == 404
                            assert (
                                await owner.post(f"/v1/proposals/{proposal['id']}/approve")
                            ).status_code == 200
                            assert (await owner.get("/v1/lists/future")).status_code == 200
                        if role == "write":
                            task = await call(session, "create_task", **args)
                            assert task == await call(session, "create_task", **args)
                            await call(
                                session,
                                "create_field",
                                id="project",
                                name="Project",
                                kind="text",
                                idempotencyKey="f",
                            )
                            task_id = task["id"]
                            link = {
                                "provider": "Outlook",
                                "account": "Work",
                                "containerId": "c",
                                "objectType": "event",
                                "objectId": "01",
                            }
                            edits = [
                                ("put_step", {"step": {"title": "Prep", "id": "s"}}),
                                ("put_step", {"step": {"title": "Prep", "id": "s", "done": True}}),
                                ("set_custom_field", {"fieldId": "project", "value": "A"}),
                                ("put_link", {"link": link}),
                                (
                                    "put_link",
                                    {"link": {**link, "url": "https://example.org/event"}},
                                ),
                                ("remove_link", {"link": link}),
                                ("remove_step", {"stepId": "s"}),
                                ("set_custom_field", {"fieldId": "project", "value": None}),
                            ]
                            for version, (name, data) in enumerate(edits, 1):
                                params = dict(
                                    taskId=task_id,
                                    version=version,
                                    idempotencyKey=str(version),
                                    **data,
                                )
                                updated = await call(session, name, **params)
                                assert updated["version"] == version + 1
                                assert updated == await call(session, name, **params)
                                if version == 5:
                                    assert updated["fields"] == {"project": "A"}
                                    assert (
                                        updated["steps"][-1]["done"] and len(updated["links"]) == 1
                                    )
                            assert updated["steps"] == task["steps"] and not updated["links"]
                            assert not updated["fields"]
                            completed = await call(
                                session,
                                "update_task",
                                id=task_id,
                                version=9,
                                changes={"done": True},
                                idempotencyKey="done",
                            )
                            assert completed["done"]
                            found = await call(session, "search_tasks", query="review", done=True)
                            assert found["result"] == [completed]
                            await call(
                                session,
                                "delete_record",
                                collection="tasks",
                                id=task_id,
                                version=10,
                                idempotencyKey="del",
                            )
                        assert (await owner.delete("/v1/agents/" + agent["id"])).status_code == 204
                        assert (await http.post(base + "/mcp")).status_code == 401

        await asyncio.gather(*(exercise(role) for role in agents))


def test_streamable_http_mcp(server_url, db):
    asyncio.run(workflow(server_url, db))
