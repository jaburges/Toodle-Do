"""Run with `uvicorn toodle.main:create_app --factory --port 8765`."""

import asyncio
import json
import logging
import os
import re
import sqlite3
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated, Literal
from zoneinfo import ZoneInfo

from fastapi import FastAPI, Header, HTTPException, Query, Request, Response
from fastapi.responses import FileResponse, JSONResponse
from starlette.routing import Route

from . import alerts
from .database import Database
from .models import Collection, Id, Operation
from .service import service
from .tools import MCPHandler, bearer

Key = Annotated[str | None, Header(alias="Idempotency-Key")]
Limit = Annotated[int, Query(ge=1, le=1000)]


def expected_version(request):
    values = request.headers.getlist("if-match")
    if not values:
        raise HTTPException(428, "If-Match required")
    if len(values) != 1 or not re.fullmatch(r"[0-9]{1,19}", values[0]):
        raise HTTPException(422, "If-Match must be an unquoted decimal version")
    return int(values[0])


def create_app(db: Database | None = None, *, scheduler=True) -> FastAPI:
    db = db or Database(
        Path(os.getenv("TOODLE_DB", "toodle.db")),
        os.getenv("TOODLE_TOKEN", ""),
        ZoneInfo(os.getenv("TOODLE_TZ", "UTC")),
    )
    config = alerts.Settings.from_env()
    hosts = [host.strip() for host in os.getenv("TOODLE_MCP_HOSTS", "").split(",") if host.strip()]
    mcp = MCPHandler(db, hosts)
    # HTTPX logs outgoing URLs (which can contain a private webhook ID) at INFO.
    logging.getLogger("httpx").setLevel(logging.WARNING)

    @asynccontextmanager
    async def lifespan(app):
        db.initialize()
        stopping = asyncio.Event()
        async with mcp.server.session_manager.run():
            worker = asyncio.create_task(alerts.run(db, config, stopping)) if scheduler else None
            try:
                yield
            finally:
                stopping.set()
                if worker:
                    await worker

    app = FastAPI(
        title="Toodle-Do",
        version="1",
        lifespan=lifespan,
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
    )
    # Mount exactly /mcp; no trailing slash redirect on POST or SDK handshake.
    app.router.routes.append(Route("/mcp", mcp))

    def transaction(request):
        return service(db, bearer(request), write=request.method != "GET")

    @app.exception_handler(sqlite3.OperationalError)
    async def database_unavailable(request, exc):
        return JSONResponse({"detail": "database unavailable; retry with the same key"}, 503)

    @app.get("/health")
    def health():
        with db.connection() as conn:
            conn.execute("SELECT 1 FROM records LIMIT 1")
        return {"status": "ok"}

    @app.get("/icon.png")
    def icon():
        # Docker Manager fetches the logo locally without GitHub credentials.
        return FileResponse(Path(__file__).with_name("icon.png"), media_type="image/png")

    @app.get("/v1/agents")
    def agents(request: Request):
        with transaction(request) as tx:
            return tx.agents()

    @app.post("/v1/agents", status_code=201)
    def create_agent(request: Request, body: dict, key: Key = None):
        with transaction(request) as tx:
            return tx.create_agent(body, key)

    @app.patch("/v1/agents/{agent_id}")
    def patch_agent(request: Request, agent_id: Id, body: dict, key: Key = None):
        with transaction(request) as tx:
            return tx.change_agent(agent_id, body, key)

    @app.delete("/v1/agents/{agent_id}", status_code=204)
    def revoke(request: Request, agent_id: Id, key: Key = None):
        with transaction(request) as tx:
            tx.change_agent(agent_id, None, key)
            return Response(status_code=204)

    @app.get("/v1/proposals")
    def proposals(request: Request):
        with transaction(request) as tx:
            return tx.proposals()

    @app.post("/v1/proposals", status_code=201)
    def propose(request: Request, body: dict, key: Key = None):
        with transaction(request) as tx:
            return tx.propose(body, key)

    @app.post("/v1/proposals/{proposal_id}/{decision}")
    def decide(
        request: Request, proposal_id: Id, decision: Literal["approve", "dismiss"], key: Key = None
    ):
        with transaction(request) as tx:
            return tx.decide(proposal_id, decision, key)

    @app.get("/v1/audit")
    def audit(request: Request, after: int = 0, limit: Limit = 100):
        with transaction(request) as tx:
            tx.require_owner()
            rows = tx.conn.execute(
                "SELECT * FROM audit WHERE seq>? ORDER BY seq LIMIT ?", (after, limit)
            )
            return [dict(row) for row in rows]

    @app.get("/v1/alerts")
    def history(request: Request, limit: Limit = 100):
        with transaction(request) as tx:
            tx.require_owner()
            rows = tx.conn.execute("SELECT * FROM alerts ORDER BY rowid DESC LIMIT ?", (limit,))
            return [{**dict(row), "body": json.loads(row["body"])} for row in rows]

    @app.get("/v1/{collection}")
    def records(
        request: Request,
        collection: Collection,
        listId: Id | None = None,
        q: str | None = None,
        done: bool | None = None,
    ):
        with transaction(request) as tx:
            return tx.records(collection, listId, q, done)

    @app.get("/v1/{collection}/{item_id}")
    def record(request: Request, collection: Collection, item_id: Id):
        with transaction(request) as tx:
            return tx.get(collection, item_id)

    @app.post("/v1/{collection}", status_code=201)
    def create(request: Request, collection: Collection, body: dict, key: Key = None):
        with transaction(request) as tx:
            return tx.mutate(Operation(collection=collection, action="create", data=body), key)

    @app.patch("/v1/{collection}/{item_id}")
    def patch(request: Request, collection: Collection, item_id: Id, body: dict, key: Key = None):
        with transaction(request) as tx:
            op = Operation(
                collection=collection,
                action="patch",
                id=item_id,
                version=expected_version(request),
                data=body,
            )
            return tx.mutate(op, key)

    @app.delete("/v1/{collection}/{item_id}", status_code=204)
    def delete(request: Request, collection: Collection, item_id: Id, key: Key = None):
        with transaction(request) as tx:
            op = Operation(
                collection=collection,
                action="delete",
                id=item_id,
                version=expected_version(request),
            )
            tx.mutate(op, key)
            return Response(status_code=204)

    return app
