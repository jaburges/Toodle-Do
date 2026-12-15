"""Reconstruct due work from durable tasks. Persist the outbox before any network I/O."""

import asyncio
import json
import logging
import os
import re
from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta
from zoneinfo import ZoneInfo

import httpx

from .database import Database, digest, encode
from .models import timestamp, web_url

logger = logging.getLogger(__name__)


def wall_time(value: str) -> time:
    if not re.fullmatch(r"[0-9]{2}:[0-9]{2}", value):
        raise ValueError("scheduler times must be HH:MM without an offset")
    return time.fromisoformat(value)


@dataclass(frozen=True)
class Settings:
    webhook: str | None = None
    quiet_start: time = time(22)
    quiet_end: time = time(7)
    daily: time | None = time(8)
    all_day: time = time(9)
    overdue_minutes: int = 60
    interval: int = 30

    @classmethod
    def from_env(cls):
        url = os.getenv("TOODLE_WEBHOOK_URL")
        daily = os.getenv("TOODLE_DAILY_AT", "08:00")
        settings = cls(
            webhook=web_url(url) if url else None,
            quiet_start=wall_time(os.getenv("TOODLE_QUIET_START", "22:00")),
            quiet_end=wall_time(os.getenv("TOODLE_QUIET_END", "07:00")),
            daily=wall_time(daily) if daily else None,
            all_day=wall_time(os.getenv("TOODLE_ALL_DAY_AT", "09:00")),
            overdue_minutes=int(os.getenv("TOODLE_OVERDUE_MINUTES", "60")),
            interval=int(os.getenv("TOODLE_POLL_SECONDS", "30")),
        )
        if not 1 <= settings.overdue_minutes <= 525600 or not 1 <= settings.interval <= 86400:
            raise ValueError("invalid scheduler interval")
        return settings

    def quiet(self, local: time):
        if self.quiet_start > self.quiet_end:
            return local >= self.quiet_start or local < self.quiet_end
        return self.quiet_start <= local < self.quiet_end


def event(kind, scheduled, tasks, key):
    return {
        "id": digest(encode(key)),
        "kind": kind,
        "scheduledAt": timestamp(scheduled),
        "tasks": [
            {k: t[k] for k in ("id", "title", "listId", "version", "dueDate", "dueAt", "priority")}
            for t in tasks
        ],
    }


def task_event(task, zone, config, now):
    """Coalesce overdue, due and reminder catch-up to the latest applicable notification."""
    if task.get("timeZone"):
        zone = ZoneInfo(task["timeZone"])
    events = []
    if task["remindAt"]:
        reminder = datetime.fromisoformat(task["remindAt"])
        if reminder <= now:
            events.append((reminder, "reminder"))
    if task["dueAt"] or task["dueDate"]:
        if task["dueAt"]:
            due = datetime.fromisoformat(task["dueAt"])
            overdue = due + timedelta(minutes=config.overdue_minutes)
        else:
            day = date.fromisoformat(task["dueDate"])
            due = datetime.combine(day, config.all_day, zone).astimezone(UTC)
            overdue = datetime.combine(day + timedelta(days=1), config.all_day, zone).astimezone(
                UTC
            )
        if due <= now:
            events.append((due, "due"))
        if overdue <= now:
            events.append((overdue, "overdue"))
    if events:
        # Use the instant, not a task revision; ordinary edits must not re-notify.
        at, kind = max(events, key=lambda pair: (pair[0], pair[1] != "reminder"))
        return event(kind, at, [task], [task["id"], timestamp(at)])
    return None


def open_tasks(conn):
    return [
        json.loads(row[0])
        for row in conn.execute(
            """SELECT body FROM records WHERE collection='tasks' AND deleted=0
           AND json_extract(body,'$.done')=0 ORDER BY rowid"""
        )
    ]


def candidates(tasks, zone, config, now):
    for task in tasks:
        try:
            candidate = task_event(task, zone, config, now)
        except (OverflowError, ValueError):
            logger.warning("Unrepresentable alert date for task %s", task["id"])
            continue
        if candidate:
            yield candidate
    local = now.astimezone(zone)
    if tasks and config.daily:
        # A digest scheduled during overnight quiet hours should not vanish
        # when midnight passes. Deliver at wake-up, once per local delivery day.
        daily = config.quiet_end if config.quiet(config.daily) else config.daily
        if local.time() >= daily:
            at = datetime.combine(local.date(), daily, zone)
            yield event("daily", at, tasks, ["daily", local.date().isoformat()])


def enqueue(db, config, now):
    with db.connection(write=True) as conn:
        for item in candidates(open_tasks(conn), db.zone, config, now):
            task_id = item["tasks"][0]["id"] if item["kind"] != "daily" else None
            conn.execute(
                """INSERT INTO alerts(id,kind,taskId,scheduledAt,createdAt,status,body)
                   VALUES(?,?,?,?,?,'pending',?) ON CONFLICT DO NOTHING""",
                (
                    item["id"],
                    item["kind"],
                    task_id,
                    item["scheduledAt"],
                    timestamp(now),
                    encode(item),
                ),
            )


def claim(db, config, now):
    """Recheck completion, deletion and rescheduling just before dispatch, including retries."""
    with db.connection(write=True) as conn:
        rows = conn.execute(
            """SELECT id,taskId,attempts FROM alerts WHERE status='pending'
               AND (retryAt IS NULL OR retryAt<=?) ORDER BY rowid""",
            (timestamp(now),),
        )
        for row in rows:
            if row["taskId"] is None:
                tasks = open_tasks(conn)
            else:
                task = conn.execute(
                    """SELECT body FROM records WHERE collection='tasks' AND id=?
                       AND deleted=0 AND json_extract(body,'$.done')=0""",
                    (row["taskId"],),
                ).fetchone()
                tasks = [json.loads(task[0])] if task else []
            current = next(
                (
                    item
                    for item in candidates(tasks, db.zone, config, now)
                    if item["id"] == row["id"]
                ),
                None,
            )
            if not current:
                conn.execute("UPDATE alerts SET status='cancelled' WHERE id=?", (row["id"],))
                continue
            # Expiring lease allows crash recovery. Never hold the SQLite lock over a webhook.
            conn.execute(
                "UPDATE alerts SET attempts=attempts+1,retryAt=?,body=? WHERE id=?",
                (timestamp(now + timedelta(minutes=2)), encode(current), row["id"]),
            )
            return current, row["attempts"] + 1
    return None


def deliver(url, item):
    # The URL may itself contain a Home Assistant secret. Never log it or follow redirects.
    with httpx.Client(timeout=10, trust_env=False) as client:
        with client.stream(
            "POST", url, json=item, headers={"Idempotency-Key": item["id"]}
        ) as response:
            response.raise_for_status()


def tick(db: Database, config: Settings, now=None, send=deliver, stopping=None):
    started = now or datetime.now(UTC)
    if config.quiet(started.astimezone(db.zone).time()):
        return
    enqueue(db, config, started)
    for _ in range(100):
        current = now or datetime.now(UTC)
        if config.quiet(current.astimezone(db.zone).time()) or (stopping and stopping.is_set()):
            break
        claimed = claim(db, config, current)
        if not claimed:
            break
        item, attempts = claimed
        try:
            if config.webhook:
                send(config.webhook, item)
        except httpx.HTTPError:
            delay = timedelta(seconds=min(3600, 30 * 2 ** min(attempts - 1, 7)))
            logger.warning("Webhook failed for alert %s; retry scheduled", item["id"])
            with db.connection(write=True) as conn:
                conn.execute(
                    "UPDATE alerts SET retryAt=? WHERE id=? AND attempts=?",
                    (timestamp(current + delay), item["id"], attempts),
                )
        else:
            with db.connection(write=True) as conn:
                conn.execute(
                    "UPDATE alerts SET status=?,deliveredAt=?,retryAt=NULL WHERE id=? AND attempts=?",
                    (
                        "sent" if config.webhook else "recorded",
                        timestamp(current),
                        item["id"],
                        attempts,
                    ),
                )


async def run(db, config, stopping):
    while not stopping.is_set():
        try:
            await asyncio.to_thread(tick, db, config, stopping=stopping)
        except Exception:
            logger.error("Alert poll failed; will retry on the next cycle")
        try:
            await asyncio.wait_for(stopping.wait(), config.interval)
        except TimeoutError:
            pass
