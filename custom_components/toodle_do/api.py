"""Minimal client for the Toodle-Do v1 list and task endpoints."""

import re
from dataclasses import dataclass
from datetime import date, datetime
from typing import Any
from uuid import uuid4

from aiohttp import ClientError, ClientSession, ClientTimeout
from homeassistant.components.todo import TodoItem, TodoItemStatus
from homeassistant.exceptions import ConfigEntryAuthFailed, HomeAssistantError
from yarl import URL

DOMAIN = "toodle_do"
CONF_LIST_IDS = "list_ids"
_ID = re.compile(r"[A-Za-z0-9_-]{1,100}")


def normalize_url(value: str) -> str:
    """Allow HTTPS or explicit local loopback, never embedded credentials."""
    url = URL(value.strip())
    if (
        not url.host
        or url.user is not None
        or url.password is not None
        or url.query_string
        or url.fragment
        or url.path.rstrip("/").endswith("/v1")
        or not (
            url.scheme == "https"
            or (url.scheme == "http" and url.host in {"localhost", "127.0.0.1", "::1"})
        )
    ):
        raise ValueError("Invalid server URL")
    return str(url).rstrip("/")


@dataclass(frozen=True)
class Task:
    """Keep the revision with the fields visible to Home Assistant."""

    item: TodoItem
    version: int


@dataclass(frozen=True)
class TaskList:
    name: str
    tasks: dict[str, Task]


class ToodleClient:
    def __init__(self, session: ClientSession, url: str, token: str) -> None:
        self._session = session
        self._url = normalize_url(url)
        self._token = token

    async def _request(
        self,
        method: str,
        path: str,
        *,
        version: int | None = None,
        **kwargs: Any,
    ) -> list[dict[str, Any]]:
        headers = {"Authorization": f"Bearer {self._token}"}
        if version is not None:
            headers["If-Match"] = str(version)
        if method != "GET":
            headers["Idempotency-Key"] = uuid4().hex
        try:
            async with self._session.request(
                method,
                f"{self._url}/v1/{path}",
                headers=headers,
                timeout=ClientTimeout(total=15),
                allow_redirects=False,
                **kwargs,
            ) as response:
                if response.status in (401, 403) and method == "GET":
                    raise ConfigEntryAuthFailed("Toodle-Do access denied")
                if response.status in (409, 412):
                    raise HomeAssistantError("Task changed elsewhere. Review it and retry.")
                if not 200 <= response.status < 300:
                    raise HomeAssistantError(f"Toodle-Do returned HTTP {response.status}")
                if method != "GET":
                    return []
                records = await response.json()
        except (ClientError, TimeoutError, ValueError):
            raise HomeAssistantError("Cannot read the Toodle-Do response") from None
        if not isinstance(records, list) or any(
            not isinstance(row, dict)
            or not isinstance(row.get("id"), str)
            or not _ID.fullmatch(row["id"])
            for row in records
        ):
            raise HomeAssistantError("Invalid Toodle-Do collection")
        return records

    async def lists(self) -> dict[str, str]:
        return {
            row["id"]: row["name"]
            for row in await self._request("GET", "lists")
            if isinstance(row.get("name"), str)
            and not row.get("encrypted")
            and not row.get("private")
        }

    async def tasks(self, list_id: str) -> dict[str, Task]:
        rows = await self._request("GET", "tasks", params={"listId": list_id})
        tasks = {}
        for row in rows:
            if row.get("listId") != list_id or row.get("encrypted") or row.get("private"):
                continue
            try:
                due = None
                if row.get("dueAt"):
                    due = datetime.fromisoformat(row["dueAt"])
                    if due.tzinfo is None:
                        raise ValueError
                elif row.get("dueDate"):
                    due = date.fromisoformat(row["dueDate"])
                if type(row["version"]) is not int or row["version"] < 1:
                    raise ValueError
                item = TodoItem(
                    uid=row["id"],
                    summary=row["title"],
                    status=TodoItemStatus.COMPLETED if row["done"] else TodoItemStatus.NEEDS_ACTION,
                    description=row.get("notes") or None,
                    due=due,
                )
                tasks[row["id"]] = Task(item, row["version"])
            except (KeyError, TypeError, ValueError):
                raise HomeAssistantError("Invalid Toodle-Do task") from None
        return tasks

    async def create(self, list_id: str, values: dict[str, Any]) -> None:
        await self._request("POST", "tasks", json={**values, "listId": list_id})

    async def update(self, uid: str, version: int, changes: dict[str, Any]) -> None:
        await self._request("PATCH", f"tasks/{uid}", version=version, json=changes)

    async def delete(self, uid: str, version: int) -> None:
        await self._request("DELETE", f"tasks/{uid}", version=version)
