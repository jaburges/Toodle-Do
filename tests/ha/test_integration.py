"""Run the custom integration inside Home Assistant against a loopback v1 server."""

import pytest
import pytest_asyncio
from aiohttp import ThreadedResolver, web
from aiohttp.test_utils import TestServer
from homeassistant import bootstrap, config_entries, loader
from homeassistant.core import HomeAssistant
from homeassistant.exceptions import HomeAssistantError
from homeassistant.helpers import aiohttp_client

from custom_components.toodle_do.api import DOMAIN, normalize_url

TOKEN = "test-only-" * 4


class Server:
    def __init__(self):
        self.lists = [
            {"id": "work", "name": "Work"},
            {"id": "home", "name": "Home"},
            {"id": "secret", "name": "Hidden", "encrypted": True},
        ]
        self.tasks = {
            "a": {
                "id": "a",
                "listId": "work",
                "title": "Bread",
                "notes": "Rye",
                "dueDate": "2026-11-01",
                "done": False,
                "version": 7,
                "tags": ["shop"],
                "priority": "high",
                "fields": {"custom": "keep"},
                "links": [{"objectId": "x"}],
                "repeatRule": "weekly",
                "steps": [{"id": "s1", "title": "Compare", "done": False}],
            },
            "b": {"id": "b", "listId": "home", "title": "Private", "done": False, "version": 1},
        }
        self.reads = []
        self.writes = []
        self.keys = set()

    async def handle(self, request):
        if request.headers.get("Authorization") != f"Bearer {TOKEN}":
            raise web.HTTPUnauthorized()
        if request.path == "/v1/lists":
            return web.json_response(self.lists)
        if request.method == "GET":
            self.reads.append(request.query["listId"])
            # A buggy server returns unrelated rows: still filter by selected list.
            return web.json_response(list(self.tasks.values()))
        key = request.headers["Idempotency-Key"]
        assert key and key not in self.keys
        self.keys.add(key)
        body = await request.json() if request.can_read_body else None
        self.writes.append((request.method, request.path, body))
        if request.method == "POST":
            self.tasks["new"] = dict(body, id="new", version=1)
            return web.json_response(self.tasks["new"], status=201)
        uid = request.match_info["uid"]
        task = self.tasks[uid]
        if request.headers["If-Match"] != str(task["version"]):
            raise web.HTTPPreconditionFailed()
        if request.method == "DELETE":
            del self.tasks[uid]
            return web.Response(status=204)
        task.update(body, version=task["version"] + 1)
        return web.json_response(task)


@pytest_asyncio.fixture
async def server():
    api = Server()
    app = web.Application()
    app.router.add_get("/v1/lists", api.handle)
    app.router.add_route("*", "/v1/tasks", api.handle)
    app.router.add_route("*", "/v1/tasks/{uid}", api.handle)
    async with TestServer(app) as http:
        api.url = str(http.make_url("/"))
        yield api


@pytest_asyncio.fixture
async def hass(tmp_path, monkeypatch):
    # No hardware discovery or multicast DNS for the loopback server.
    monkeypatch.setattr(aiohttp_client, "_async_make_resolver", lambda _: ThreadedResolver())
    instance = HomeAssistant(str(tmp_path))
    loader.async_setup(instance)
    instance.config.skip_pip = True
    # The todo platform only registers a panel and websocket commands. Skip the
    # unrelated inbound HTTP listener, which would need real auth providers.
    instance.config.components.add("http")
    instance.config_entries = config_entries.ConfigEntries(instance, {})
    assert await bootstrap.async_load_base_functionality(instance)
    try:
        yield instance
    finally:
        await instance.async_stop(force=True)


@pytest_asyncio.fixture
async def entry(hass, server):
    flow = hass.config_entries.flow
    result = await flow.async_init(DOMAIN, context={"source": "user"})
    flow_id = result["flow_id"]
    result = await flow.async_configure(flow_id, {"url": server.url, "token": "incorrect"})
    assert result["errors"] == {"base": "invalid_auth"}
    result = await flow.async_configure(flow_id, {"url": server.url, "token": TOKEN})
    assert result["step_id"] == "lists"
    assert result["data_schema"]({}) == {"list_ids": []}
    result = await flow.async_configure(flow_id, {"list_ids": []})
    assert result["errors"] == {"list_ids": "select_lists"}
    assert not server.reads
    result = await flow.async_configure(flow_id, {"list_ids": ["work"]})
    entry = result["result"]
    await hass.async_block_till_done()
    assert entry.state == config_entries.ConfigEntryState.LOADED
    assert hass.states.get("todo.work").state == "1"
    assert hass.states.get("todo.home") is None
    assert server.reads == ["work"]
    yield entry
    await hass.config_entries.async_unload(entry.entry_id)


async def action(hass, name, **data):
    domain, service = name.split(".")
    return await hass.services.async_call(
        domain,
        service,
        {"entity_id": "todo.work", **data},
        blocking=True,
        return_response=service == "get_items",
    )


@pytest.mark.asyncio
async def test_todo_actions(hass, server, entry):
    response = await action(hass, "todo.get_items")
    items = response["todo.work"]["items"]
    assert len(items) == 1 and items[0]["uid"] == "a"
    assert items[0]["description"] == "Rye"
    assert str(items[0]["due"]) == "2026-11-01"
    await action(hass, "todo.update_item", item="a", status="completed")
    assert server.writes[-1] == ("PATCH", "/v1/tasks/a", {"done": True})
    assert hass.states.get("todo.work").state == "0"
    await action(hass, "todo.update_item", item="a", status="needs_action", rename="Flour")
    assert server.writes[-1][2] == {"done": False, "title": "Flour"}
    await action(hass, "todo.update_item", item="a", due_datetime="2026-11-01T01:30:00-08:00")
    assert server.writes[-1][2] == {"dueDate": None, "dueAt": "2026-11-01T09:30:00Z"}
    await action(hass, "todo.update_item", item="a", due_datetime=None, description=None)
    assert server.writes[-1][2] == {"dueAt": None, "notes": ""}
    await action(hass, "toodle_do.set_metadata", uid="a", priority="low", starred=True, tags=[])
    assert server.writes[-1][2] == {"priority": "low", "starred": True, "tags": []}
    assert server.tasks["a"]["fields"] == {"custom": "keep"}
    assert server.tasks["a"]["repeatRule"] == "weekly"
    await action(hass, "todo.add_item", item="Jam", due_date="2027-01-01")
    assert server.tasks["new"]["listId"] == "work"
    assert server.tasks["new"]["dueDate"] == "2027-01-01"
    await action(hass, "todo.remove_item", item=["a", "new"])
    assert list(server.tasks) == ["b"]
    assert set(server.reads) == {"work"}


@pytest.mark.asyncio
async def test_stale_and_cross_list_writes(hass, server, entry):
    with pytest.raises(HomeAssistantError):
        await action(hass, "toodle_do.set_metadata", uid="b", priority="urgent")
    assert not server.writes
    server.tasks["a"].update(version=8, title="Edited elsewhere", done=True)
    with pytest.raises(HomeAssistantError, match="changed elsewhere"):
        await action(hass, "todo.update_item", item="a", rename="Stale")
    assert len(server.writes) == 1
    assert server.tasks["a"]["title"] == "Edited elsewhere"
    assert hass.states.get("todo.work").state == "0"
    server.lists[0]["encrypted"] = True
    await entry.runtime_data.async_refresh()
    assert hass.states.get("todo.work").state == "unavailable"
    assert len(server.reads) == 2


@pytest.mark.asyncio
async def test_reconfigure_and_reauth(hass, server, entry):
    flow = hass.config_entries.flow
    context = {"source": "reconfigure", "entry_id": entry.entry_id}
    result = await flow.async_init(DOMAIN, context=context)
    assert result["data_schema"]({}) == {"list_ids": ["work"]}
    result = await flow.async_configure(result["flow_id"], {"list_ids": ["work", "home"]})
    assert result["reason"] == "reconfigure_successful"
    await hass.async_block_till_done()
    assert hass.states.get("todo.home").state == "1"
    assert hass.states.get("todo.work").state == "1"
    assert "secret" not in server.reads

    context = {"source": "reauth", "entry_id": entry.entry_id}
    result = await flow.async_init(DOMAIN, context=context, data=entry.data)
    result = await flow.async_configure(result["flow_id"], {"token": TOKEN})
    assert result["step_id"] == "lists"
    result = await flow.async_configure(result["flow_id"], {"list_ids": ["home"]})
    assert result["reason"] == "reauth_successful"
    await hass.async_block_till_done()
    server.reads.clear()
    await entry.runtime_data.async_refresh()
    assert server.reads == ["home"]
    assert hass.states.get("todo.home").state == "1"


@pytest.mark.parametrize(
    "url", ["http://server.lan:8765", "https://user:x@host", "https://host/v1", "file:///tmp"]
)
def test_invalid_server_urls(url):
    with pytest.raises(ValueError):
        normalize_url(url)
