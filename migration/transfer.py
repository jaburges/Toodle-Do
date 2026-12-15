"""Insert-only transfer and per-run receipts. Never infer ownership from a match."""

import json
import os
from collections import defaultdict
from uuid import uuid4

from . import PROVIDER
from .mapping import counts, digest, identifier
from .transport import HTTPFailure

JOURNAL = "toodle-do.receipts.v1"


def private_output(path):
    return open(path, "x", encoding="utf-8", opener=lambda p, flags: os.open(p, flags, 0o600))


def append(stream, value):
    stream.write(json.dumps(value) + "\n")
    stream.flush()
    os.fsync(stream.fileno())


def compare(item, current):
    expected = item["record"]
    if current is None:
        return "missing"
    changed = [k for k, v in expected.items() if k not in current or current[k] != v]
    if changed:
        item["differentFields"] = changed
        return "different"
    return "matched"


def reconcile(plan, destination):
    lists = destination.read("lists")
    tasks = destination.read("tasks")
    wanted = {t["record"]["id"] for g in plan["lists"] for t in g["tasks"]}
    by_list = defaultdict(list)
    old_titles = defaultdict(set)
    old_ids = defaultdict(set)
    for row in tasks.values():
        by_list[row["listId"]].append(row)
        if row["id"] in wanted:
            continue
        for link in row["links"]:
            if (link["provider"] == PROVIDER and link["account"] == plan["accountId"]
                    and link["objectType"] == "todoTask"):
                old_titles[row["title"].strip().casefold()].add(row["id"])
                old_ids[link["objectId"]].add(row["id"])

    plan["reconciled"] = True
    for group in plan["lists"]:
        key = group["record"]["id"]
        group.pop("differentFields", None)
        group["state"] = compare(group, lists.get(key))
        group["destinationCounts"] = counts(by_list[key])
        group["extraTaskIds"] = [r["id"] for r in by_list[key] if r["id"] not in wanted]
        if group["state"] != "matched" or group["extraTaskIds"]:
            plan["reconciled"] = False
        for item in group["tasks"]:
            record = item["record"]
            item.pop("differentFields", None)
            item.pop("possibleMoves", None)
            item["state"] = compare(item, tasks.get(record["id"]))
            if item["state"] == "missing":
                candidates = old_titles[record["title"].strip().casefold()] | old_ids[item["sourceId"]]
                if candidates:
                    item["state"] = "possibleMove"
                    item["possibleMoves"] = sorted(candidates)
            if item["state"] != "matched":
                plan["reconciled"] = False
    return plan


def transfer(plan, destination, journal=None, allow_moves=False):
    reconcile(plan, destination)
    if journal is None:
        plan["mode"] = "dry-run"
        return plan
    plan["mode"] = "apply"
    run = uuid4().hex
    with private_output(journal) as stream:
        append(stream, {"format": JOURNAL, "server": destination.server,
                        "accountId": plan["accountId"], "run": run})

        def create(collection, item, source):
            if item["state"] != "missing" and not (allow_moves and item["state"] == "possibleMove"):
                return True
            row = item["record"]
            try:
                saved = destination.create(collection, row, digest([run, row["id"]]))
            except HTTPFailure as exc:
                if exc.code not in (409, 412):
                    raise
                item["warnings"].append(f"Creation conflict ({exc}); not claimed by this run")
                return False
            if saved.get("version") != 1 or compare(item, saved) != "matched":
                raise ValueError(f"Unexpected POST result for {row['id']}; review manually")
            append(stream, {"collection": collection, "source": source, "id": row["id"],
                            "version": saved["version"], "digest": digest(saved)})
            item["created"] = True
            return True

        for group in plan["lists"]:
            source = [group["sourceId"]]
            if create("lists", group, source):
                for item in group["tasks"]:
                    create("tasks", item, source + [item["sourceId"]])
    return reconcile(plan, destination)


def undo(journal, destination, apply=False):
    with open(journal, encoding="utf-8") as stream:
        header = json.loads(stream.readline())
        receipts = [json.loads(line) for line in stream]
    if header["format"] != JOURNAL or header["server"] != destination.server:
        raise ValueError("Wrong journal format or destination server")
    # Validate every receipt before issuing any DELETE. A matching record without
    # a POST receipt from this run (including a prior import) is never deleted.
    for entry in receipts:
        collection = entry["collection"]
        source = entry["source"]
        if (collection not in ("lists", "tasks") or entry["version"] != 1
                or len(source) != (1 if collection == "lists" else 2)
                or entry["id"] != identifier(collection, header["accountId"], *source)
                or not entry["digest"]):
            raise ValueError("Invalid receipt")
    snapshot = {key: destination.read(key) for key in ("tasks", "lists")}
    results = []
    for entry in sorted(receipts, key=lambda r: r["collection"] == "lists"):
        kind, key = entry["collection"], entry["id"]
        current = snapshot[kind].get(key)
        if current is None:
            state = "alreadyAbsent"
        elif current["version"] != entry["version"] or digest(current) != entry["digest"]:
            state = "keptChanged"
        elif kind == "lists" and any(t["listId"] == key for t in snapshot["tasks"].values()):
            state = "keptNonempty"
        else:
            state = "wouldDelete"
            if apply:
                try:
                    destination.delete(kind, current, digest(["undo", header["run"], key]))
                    state = "deleted"
                except HTTPFailure as exc:
                    if exc.code not in (404, 409, 412):
                        raise
                    state = "keptConflict"
            if state != "keptConflict":
                del snapshot[kind][key]
        results.append({"collection": kind, "id": key, "state": state})
    return {"mode": "apply" if apply else "dry-run", "results": results}
