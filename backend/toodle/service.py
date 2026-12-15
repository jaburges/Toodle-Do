"""One permission, revision and mutation path for HTTP, MCP and proposal decisions."""

import json
from contextlib import contextmanager
from datetime import UTC, datetime

from fastapi import HTTPException
from pydantic import ValidationError

from .database import Database, Transaction, digest, encode
from .models import (
    ID_ADAPTER,
    RECORDS,
    Agent,
    AgentCreate,
    Collection,
    Operation,
    Proposal,
    new_id,
    validate_value,
)
from .recurrence import successor


@contextmanager
def service(db: Database, bearer: str, *, write=False, mcp=False):
    try:
        with db.connection(write=write) as conn:
            yield Service(db, conn, db.authenticate(conn, bearer, mcp=mcp))
    except ValidationError as exc:
        first = exc.errors(include_input=False, include_context=False)[0]
        path = ".".join(map(str, first["loc"]))
        raise HTTPException(422, f"{path}: {first['msg']}".lstrip(": ")) from exc


class Service(Transaction):
    def get(self, collection: Collection, item_id: str) -> dict:
        ID_ADAPTER.validate_python(item_id)
        row = self.conn.execute(
            "SELECT body FROM records WHERE collection=? AND id=? AND deleted=0",
            (collection, item_id),
        ).fetchone()
        if row is None:
            raise HTTPException(404, f"{collection} record not found")
        return json.loads(row["body"])

    def records(self, collection: Collection, list_id=None, q=None, done=None) -> list[dict]:
        sql = "SELECT body FROM records WHERE collection=? AND deleted=0"
        params = [collection]
        if list_id is not None:
            sql += " AND json_extract(body,'$.listId')=?"
            params.append(ID_ADAPTER.validate_python(list_id))
        if done is not None:
            sql += " AND json_extract(body,'$.done')=?"
            params.append(done)
        items = [
            json.loads(row["body"]) for row in self.conn.execute(sql + " ORDER BY rowid", params)
        ]
        if q:
            terms = q.casefold().split()
            items = [item for item in items if matches(item, terms)]
        return items

    def _check_references(self, collection, item):
        if collection == "tasks":
            self.get("lists", item["listId"])
            for field_id, value in item["fields"].items():
                definition = self.get("fields", field_id)
                try:
                    validate_value(definition["kind"], value)
                except ValueError as exc:
                    raise HTTPException(
                        422, f"invalid {definition['kind']} value for {field_id}"
                    ) from exc
        elif collection == "fields":
            for other in self.records("fields"):
                if (
                    other["id"] != item["id"]
                    and other["name"].strip().casefold() == item["name"].strip().casefold()
                ):
                    raise HTTPException(409, "field name in use")

    def _in_use(self, field_id):
        return (
            self.conn.execute(
                """SELECT 1 FROM records,json_each(records.body,'$.fields') AS field
               WHERE collection='tasks' AND deleted=0 AND field.key=? LIMIT 1""",
                (field_id,),
            ).fetchone()
            is not None
        )

    def _insert(self, collection, item):
        self._check_references(collection, item)
        # A deleted ID is never recycled: an old version 1 cannot edit an unrelated new record.
        inserted = self.conn.execute(
            "INSERT INTO records(collection,id,body) VALUES(?,?,?) ON CONFLICT DO NOTHING",
            (collection, item["id"], encode(item)),
        )
        if not inserted.rowcount:
            raise HTTPException(409, "record ID already used")
        self.audit("create", collection, item)
        return item

    def mutate(self, op: Operation, key: str | None):
        if self.actor.role != "write":
            raise HTTPException(403, "write role required; suggest agents can submit a proposal")
        if op.action == "delete" and not self.actor.canDelete:
            raise HTTPException(403, "delete grant required")
        if op.collection == "fields" and op.action != "delete" and not self.actor.canCreateFields:
            raise HTTPException(403, "field management grant required")
        return self.once(key, op.model_dump(), lambda: self._apply(op))

    def _apply(self, op: Operation):
        collection = op.collection
        model = RECORDS[collection]
        if op.action == "create":
            item = model.model_validate(op.data).model_dump()
            if item["version"] != 1:
                raise HTTPException(422, "records start at version 1")
            return self._insert(collection, item)
        old = self.get(collection, op.id)
        if op.version != old["version"]:
            raise HTTPException(412, "stale version")
        if op.action == "delete":
            if collection == "lists" and self.records("tasks", op.id):
                raise HTTPException(409, "list is not empty")
            if collection == "fields" and self._in_use(op.id):
                raise HTTPException(409, "field still in use")
            self.conn.execute(
                "UPDATE records SET deleted=1,body='{}' WHERE collection=? AND id=?",
                (collection, op.id),
            )
            self.audit("delete", collection, {**old, "version": op.version + 1})
            return None
        if not op.data or {"id", "version"} & op.data.keys():
            raise HTTPException(422, "supply changes without id or version")
        item = model.model_validate({**old, **op.data, "version": op.version + 1}).model_dump()
        if collection == "fields" and item["kind"] != old["kind"] and self._in_use(op.id):
            raise HTTPException(409, "cannot change kind while field is in use")
        self._check_references(collection, item)
        self.conn.execute(
            "UPDATE records SET body=? WHERE collection=? AND id=?",
            (encode(item), collection, op.id),
        )
        self.audit("patch", collection, item)
        if collection == "tasks" and item["repeatRule"]:
            schedule = ["dueAt", "dueDate", "repeatRule", "timeZone"]
            if not (item["dueAt"] or item["dueDate"]):
                schedule.extend(["startAt", "remindAt"])
            if any(item.get(k) != old.get(k) for k in schedule):
                # A user reschedule establishes a new day-of-month anchor.
                self.conn.execute(
                    "UPDATE occurrences SET anchor=0 WHERE successor=?", (item["id"],)
                )
            if item["done"] and not old["done"]:
                self._repeat(item)
        return item

    def _repeat(self, item):
        if self.conn.execute(
            "SELECT 1 FROM occurrences WHERE predecessor=?", (item["id"],)
        ).fetchone():
            return
        previous = self.conn.execute(
            "SELECT anchor FROM occurrences WHERE successor=?", (item["id"],)
        ).fetchone()
        try:
            following, anchor = successor(
                item, self.db.zone, int(previous[0]) if previous else None, datetime.now(UTC)
            )
        except (ValueError, OverflowError) as exc:
            raise HTTPException(422, "next occurrence outside supported dates") from exc
        self._insert("tasks", following)
        self.conn.execute(
            "INSERT INTO occurrences VALUES(?,?,?)", (item["id"], following["id"], anchor)
        )

    def agents(self):
        self.require_owner()
        return [
            json.loads(row[0])
            for row in self.conn.execute("SELECT body FROM agents WHERE digest IS NOT NULL")
        ]

    def create_agent(self, body, key):
        self.require_owner()
        config = AgentCreate.model_validate(body)

        def create():
            agent = Agent(id=new_id(), **config.model_dump())
            self.conn.execute(
                "INSERT INTO agents VALUES(?,?,?)",
                (agent.id, agent.model_dump_json(), digest(self.db.issue(agent.id))),
            )
            self.audit("create", "agents", agent.model_dump())
            return agent.model_dump()

        agent = self.once(key, ["create_agent", body], create)
        token = self.db.issue(agent["id"])
        if not self.conn.execute(
            "SELECT 1 FROM agents WHERE digest=?", (digest(token),)
        ).fetchone():
            raise HTTPException(409, "token revoked or owner secret rotated")
        return {**agent, "token": token}

    def change_agent(self, agent_id, body, key):
        self.require_owner()

        def perform():
            row = self.conn.execute(
                "SELECT body FROM agents WHERE id=? AND digest IS NOT NULL", (agent_id,)
            ).fetchone()
            if not row:
                raise HTTPException(404, "agent not found")
            old = json.loads(row[0])
            if body is None:
                self.conn.execute("UPDATE agents SET digest=NULL WHERE id=?", (agent_id,))
                self.audit("revoke", "agents", old)
                return None
            if not body or set(body) - {"role", "canDelete", "canCreateFields"}:
                raise HTTPException(422, "only role and grants can be changed")
            agent = Agent.model_validate({**old, **body})
            self.conn.execute(
                "UPDATE agents SET body=? WHERE id=?", (agent.model_dump_json(), agent_id)
            )
            self.audit("patch", "agents", agent.model_dump())
            return agent.model_dump()

        return self.once(key, ["change_agent", agent_id, body], perform)

    def proposals(self):
        sql = "SELECT body FROM proposals WHERE status='pending'"
        args = ()
        if self.actor.id != "owner":
            sql += " AND author=?"
            args = (self.actor.id,)
        return [json.loads(row[0]) for row in self.conn.execute(sql, args)]

    def propose(self, body, key):
        if self.actor.id == "owner" or self.actor.role not in ("suggest", "write"):
            raise HTTPException(403, "suggest or write agent required")
        proposal = Proposal.model_validate(body)

        def submit():
            # Validate dependencies, versions and field values together. Nothing
            # from this preview (including audit or repeat jobs) may escape.
            self.conn.execute("SAVEPOINT preview")
            for op in proposal.changes.operations:
                self._apply(op)
            self.conn.execute("ROLLBACK TO preview")
            self.conn.execute("RELEASE preview")
            item = {
                "id": new_id(),
                "agentName": self.actor.name,
                "agentId": self.actor.id,
                **proposal.model_dump(exclude_unset=True),
            }
            self.conn.execute(
                "INSERT INTO proposals(id,author,body) VALUES(?,?,?)",
                (item["id"], self.actor.id, encode(item)),
            )
            self.audit("submit", "proposals", item)
            return item

        return self.once(key, ["propose", body], submit)

    def decide(self, proposal_id, decision, key):
        self.require_owner()

        def perform():
            row = self.conn.execute("SELECT * FROM proposals WHERE id=?", (proposal_id,)).fetchone()
            if not row:
                raise HTTPException(404, "proposal not found")
            if row["status"] != "pending":
                raise HTTPException(409, "already decided")
            item = json.loads(row["body"])
            if decision == "approve":
                author = self.conn.execute(
                    "SELECT body FROM agents WHERE id=? AND digest IS NOT NULL", (row["author"],)
                ).fetchone()
                if not author or json.loads(author[0])["role"] not in ("suggest", "write"):
                    raise HTTPException(409, "author can no longer suggest")
                self.proposal_id = proposal_id
                for op in item["changes"]["operations"]:
                    self._apply(Operation.model_validate(op))
            self.conn.execute("UPDATE proposals SET status=? WHERE id=?", (decision, proposal_id))
            self.audit(decision, "proposals", item)
            return {"id": proposal_id, "status": decision}

        return self.once(key, ["decide", proposal_id, decision], perform)


def matches(item: dict, terms: list[str]) -> bool:
    text = [
        item.get("name", ""),
        item.get("title", ""),
        item.get("notes", ""),
        *item.get("tags", []),
        *item.get("categories", []),
        *item.get("fields", {}).values(),
        *(s["title"] for s in item.get("steps", [])),
        *(value for link in item.get("links", []) for value in link.values() if value),
    ]
    haystack = " ".join(text).casefold()
    return all(term in haystack for term in terms)
