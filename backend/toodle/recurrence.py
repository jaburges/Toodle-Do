"""Advance one calendar occurrence without modifying completion history."""

from calendar import monthrange
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

from .models import new_id, timestamp


def successor(task: dict, zone: ZoneInfo, anchor: int | None, now: datetime) -> tuple[dict, int]:
    zone = ZoneInfo(task["timeZone"]) if task.get("timeZone") else zone
    rule = task["repeatRule"]
    times = {
        key: datetime.fromisoformat(task[key]).astimezone(zone)
        for key in ("dueAt", "remindAt", "startAt")
        if task[key]
    }
    if task["dueDate"]:
        base = datetime.fromisoformat(task["dueDate"]).date()
    else:
        base = next(iter(times.values()), now.astimezone(zone)).date()
    anchor = anchor or base.day
    if rule in ("daily", "weekly"):
        delta = timedelta(days=1 if rule == "daily" else 7)
    else:
        year, month = divmod(base.year * 12 + base.month - 1 + (1 if rule == "monthly" else 12), 12)
        delta = (
            base.replace(
                year=year, month=month + 1, day=min(anchor, monthrange(year, month + 1)[1])
            )
            - base
        )
    item = {
        **task,
        "id": new_id(),
        "version": 1,
        "day": None,
        "done": False,
        "steps": [{**step, "done": False} for step in task["steps"]],
    }
    if task["dueDate"] or not times:
        item["dueDate"] = (base + delta).isoformat()
    for key, dt in times.items():
        item[key] = timestamp(dt + delta)
    return item, anchor
