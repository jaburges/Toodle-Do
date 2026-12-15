"""Validate a complete source snapshot and build a reviewable import plan."""

import base64
import hashlib
import json
import re
from urllib.parse import urlsplit

from . import ARCHIVE, PROVIDER
from .dates import schedule


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def identifier(kind, *source):
    return "ms_" + digest([kind, *source])


def text(value):
    if not isinstance(value, str) or not value.strip() or len(value) > 4096:
        raise ValueError("Expected nonempty text up to 4096 characters")
    return value


def flag(value):
    if not isinstance(value, bool):
        raise ValueError("Expected boolean")
    return value


def array(values):
    if not isinstance(values, list):
        raise ValueError("Expected JSON array")
    return values


def unique(rows):
    seen = set()
    for row in array(rows):
        key = text(row["id"])
        if key in seen:
            raise ValueError(f"Duplicate source ID {key!r}")
        seen.add(key)
        yield row


def files(task, warnings):
    result = []
    for item in unique(task.get("attachments", [])):
        encoded = item.get("contentBytes")
        info = {"id": item["id"], "name": item.get("name"), "size": item.get("size")}
        if encoded is None:
            info["missing"] = item.get("captureError", "Missing contentBytes")
            warnings.append(f"Missing attachment {item['id']}: {info['missing']}")
        else:
            raw = base64.b64decode(encoded, validate=True)
            if info["size"] is not None and info["size"] != len(raw):
                raise ValueError(f"Attachment {item['id']} byte count mismatch")
            info.update(size=len(raw), sha256=hashlib.sha256(raw).hexdigest())
        result.append(info)
    if task.get("attachmentError") or (task.get("hasAttachments") and not result):
        warnings.append("Missing attachments: " + task.get("attachmentError", "empty listing"))
    if result:
        warnings.append("Attachments retained only in archive; v1 cannot store files")
    return result


def links(task, account, source_list, warnings):
    result = [{"provider": PROVIDER, "account": account, "containerId": source_list,
               "objectType": "todoTask", "objectId": task["id"], "url": None}]
    for resource in unique(task.get("linkedResources", [])):
        url = resource.get("webUrl") or None
        if url:
            parsed = urlsplit(url)
            if (parsed.scheme not in ("http", "https") or not parsed.hostname
                    or parsed.username is not None or re.search(r"[\s\\]", url)):
                warnings.append(f"Unsupported link URL archived: {resource['id']}")
                url = None
        link = {"provider": text(resource.get("applicationName") or "Microsoft Graph"),
                "account": account, "containerId": source_list, "objectType": "linkedResource",
                "objectId": text(resource.get("externalId") or resource["id"]), "url": url}
        if any(all(old[k] == link[k] for k in link if k != "url") for old in result):
            warnings.append(f"Duplicate linked resource archived: {resource['id']}")
        else:
            result.append(link)
    return result


def map_task(task, account, source_list, target_list, midnight_timed):
    warnings = []
    source = (account, source_list, task["id"])
    status = task["status"]
    if status not in ("completed", "notStarted"):
        warnings.append(f"Unsupported status {status!r} imported as open")
    priority = task.get("importance", "normal")
    if priority not in ("low", "normal", "high"):
        raise ValueError(f"Invalid importance {priority!r}")
    body = task.get("body") or {}
    notes = body.get("content") or ""
    if not isinstance(notes, str):
        raise ValueError("Expected text in body.content")
    if body.get("contentType", "text").lower() != "text":
        warnings.append("Rich body retained as literal markup in notes")
    for key in ("isAllDay", "isReminderOn", "hasAttachments"):
        if key in task:
            flag(task[key])
    title = text(task["title"])
    tags = [text(tag) for tag in array(task.get("tags", []))]
    tags.extend(re.findall(r"(?<!\S)#([\w-]+)", title))
    steps = [{"id": identifier("steps", *source, item["id"]),
              "title": text(item["displayName"]), "done": flag(item["isChecked"])}
             for item in unique(task["checklistItems"])]
    record = {
        "id": identifier("tasks", *source), "listId": target_list,
        "title": title, "notes": notes, "done": status == "completed",
        "priority": priority, "starred": False, "day": None, "fields": {},
        "tags": list(dict.fromkeys(tags)),
        "categories": [text(c) for c in array(task.get("categories", []))],
        "steps": steps, "links": links(task, account, source_list, warnings),
        **schedule(task, warnings, midnight_timed),
    }
    dates = {key: task[key] for key in ("dueDateTime", "reminderDateTime", "startDateTime",
                                        "completedDateTime", "recurrence") if task.get(key)}
    return {"sourceId": task["id"], "record": record, "sourceDates": dates,
            "files": files(task, warnings), "warnings": warnings}


def counts(rows):
    done = sum(t["done"] for t in rows)
    return {"total": len(rows), "open": len(rows) - done, "completed": done}


def preview(archive, midnight_timed=False):
    if archive["format"] != ARCHIVE or archive["accountType"] not in ("personal", "work"):
        raise ValueError("Unsupported archive format or account type")
    account = text(archive["accountId"])
    report = {
        "accountId": account, "accountType": archive["accountType"], "lists": [],
        "unsupported": ["My Day membership", "List groups", "Sharing and permissions",
                        "Assignments", "Completion history and original metadata",
                        "Attachment upload", "Open extensions and custom properties"],
    }
    for group in unique(archive["lists"]):
        source = group["id"]
        record = {"id": identifier("lists", account, source), "name": text(group["displayName"]),
                  "color": "ocean" if archive["accountType"] == "work" else "iris", "icon": None}
        tasks = []
        for task in unique(group["tasks"]):
            try:
                tasks.append(map_task(task, account, source, record["id"], midnight_timed))
            except (ValueError, TypeError, KeyError, AttributeError, OverflowError) as exc:
                raise ValueError(f"List {source!r}, task {task['id']!r}: {exc}") from exc
        warnings = ["Shared list imported as private"] if group.get("isShared") else []
        report["lists"].append({"sourceId": source, "record": record, "warnings": warnings,
                                "tasks": tasks, "counts": counts([t["record"] for t in tasks])})
    return report
