"""Each request reads its actor and performs its work in the same SQLite transaction."""

import hashlib
import hmac
import json
import sqlite3
from collections.abc import Callable, Iterator
from contextlib import closing, contextmanager
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from fastapi import HTTPException

from .models import Agent, TaskList, timestamp

SCHEMA = """
CREATE TABLE IF NOT EXISTS records(
    collection TEXT NOT NULL, id TEXT NOT NULL, body TEXT NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(collection,id)
);
CREATE INDEX IF NOT EXISTS by_list ON records(json_extract(body,'$.listId'))
    WHERE collection='tasks' AND deleted=0;
CREATE TABLE IF NOT EXISTS agents(
    id TEXT PRIMARY KEY, body TEXT NOT NULL, digest TEXT UNIQUE
);
CREATE TABLE IF NOT EXISTS proposals(
    id TEXT PRIMARY KEY, author TEXT NOT NULL, body TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending'
);
CREATE TABLE IF NOT EXISTS audit(
    seq INTEGER PRIMARY KEY, at TEXT NOT NULL, actor TEXT NOT NULL, action TEXT NOT NULL,
    collection TEXT NOT NULL, id TEXT NOT NULL, version INTEGER, proposalId TEXT,
    done INTEGER
);
CREATE TABLE IF NOT EXISTS retries(
    actor TEXT NOT NULL, key TEXT NOT NULL, fingerprint TEXT NOT NULL, result TEXT NOT NULL,
    PRIMARY KEY(actor,key)
);
CREATE TABLE IF NOT EXISTS occurrences(
    predecessor TEXT PRIMARY KEY, successor TEXT NOT NULL UNIQUE, anchor TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS alerts(
    id TEXT PRIMARY KEY, kind TEXT NOT NULL, taskId TEXT, scheduledAt TEXT NOT NULL,
    createdAt TEXT NOT NULL, status TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0,
    retryAt TEXT, deliveredAt TEXT, body TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS pending_alerts ON alerts(status,retryAt);
"""


def digest(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def encode(value) -> str:
    try:
        return json.dumps(value, sort_keys=True, allow_nan=False, separators=(",", ":"))
    except (ValueError, TypeError) as exc:
        raise HTTPException(422, "invalid JSON value") from exc


@dataclass(frozen=True)
class Database:
    path: Path
    owner: str
    zone: ZoneInfo

    def __post_init__(self):
        if (
            len(self.owner) < 32
            or not self.owner.isascii()
            or not self.owner.isprintable()
            or " " in self.owner
        ):
            raise ValueError("TOODLE_TOKEN must contain at least 32 visible ASCII characters")

    @contextmanager
    def connection(self, *, write=False) -> Iterator[sqlite3.Connection]:
        with closing(sqlite3.connect(self.path, timeout=10, isolation_level=None)) as conn:
            conn.row_factory = sqlite3.Row
            conn.execute("BEGIN IMMEDIATE" if write else "BEGIN")
            try:
                yield conn
                conn.commit()
            except BaseException:
                conn.rollback()
                raise

    def initialize(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with closing(sqlite3.connect(self.path, timeout=10)) as conn:
            conn.execute("PRAGMA journal_mode=WAL")
            conn.executescript(SCHEMA)
        with self.connection(write=True) as conn:
            if conn.execute("PRAGMA user_version").fetchone()[0] == 0:
                for name, color in [("Work", "ocean"), ("Personal", "iris"), ("Home", "honey")]:
                    item = TaskList(id=name.lower(), name=name, color=color)
                    conn.execute(
                        "INSERT INTO records(collection,id,body) VALUES('lists',?,?)",
                        (item.id, item.model_dump_json()),
                    )
                conn.execute("PRAGMA user_version=1")

    def issue(self, agent_id: str) -> str:
        # Reproduce an issuance response on an exact idempotent retry without
        # storing a reusable bearer token in SQLite.
        return (
            "td_"
            + hmac.new(self.owner.encode(), f"agent:{agent_id}".encode(), "sha256").hexdigest()
        )

    def authenticate(self, conn: sqlite3.Connection, bearer: str, *, mcp=False) -> Agent:
        if hmac.compare_digest(bearer.encode(), self.owner.encode()):
            if mcp:
                raise HTTPException(403, "MCP requires a scoped agent token")
            return Agent(
                id="owner", name="Owner", role="write", canCreateFields=True, canDelete=True
            )
        row = conn.execute("SELECT body FROM agents WHERE digest=?", (digest(bearer),)).fetchone()
        if not row:
            raise HTTPException(
                401, "invalid or revoked token", headers={"WWW-Authenticate": "Bearer"}
            )
        agent = Agent.model_validate_json(row["body"])
        if agent.role == "off":
            raise HTTPException(403, "agent disabled")
        return agent


@dataclass
class Transaction:
    db: Database
    conn: sqlite3.Connection
    actor: Agent
    proposal_id: str | None = None

    def require_owner(self):
        if self.actor.id != "owner":
            raise HTTPException(403, "owner only")

    def audit(self, action: str, collection: str, item: dict):
        self.conn.execute(
            """INSERT INTO audit(at,actor,action,collection,id,version,proposalId,done)
               VALUES(?,?,?,?,?,?,?,?)""",
            (
                timestamp(datetime.now(UTC)),
                self.actor.id,
                action,
                collection,
                item["id"],
                item.get("version"),
                self.proposal_id,
                item.get("done"),
            ),
        )

    def once(self, key: str | None, operation, perform: Callable):
        if key is None:
            return perform()
        if not key.strip() or len(key) > 255:
            raise HTTPException(
                422, "expected a nonempty Idempotency-Key of at most 255 characters"
            )
        fingerprint = digest(encode(operation))
        previous = self.conn.execute(
            "SELECT fingerprint,result FROM retries WHERE actor=? AND key=?", (self.actor.id, key)
        ).fetchone()
        if previous:
            if previous["fingerprint"] != fingerprint:
                raise HTTPException(409, "idempotency key already used with different input")
            return json.loads(previous["result"])
        result = perform()
        self.conn.execute(
            "INSERT INTO retries VALUES(?,?,?,?)", (self.actor.id, key, fingerprint, encode(result))
        )
        return result
