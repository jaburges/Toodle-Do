"""One Home Assistant to-do entity for each selected list."""

from contextlib import asynccontextmanager
from datetime import UTC, datetime
from typing import Any

from homeassistant.components.todo import (
    TodoItem,
    TodoItemStatus,
    TodoListEntity,
    TodoListEntityFeature,
)
from homeassistant.core import HomeAssistant
from homeassistant.exceptions import ServiceValidationError
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback
from homeassistant.helpers.update_coordinator import CoordinatorEntity

from . import ToodleCoordinator, ToodleEntry
from .api import Task

PARALLEL_UPDATES = 1


async def async_setup_entry(
    hass: HomeAssistant, entry: ToodleEntry, async_add_entities: AddConfigEntryEntitiesCallback
) -> None:
    async_add_entities(ToodleList(entry, key) for key in entry.runtime_data.list_ids)


def _values(item: TodoItem) -> dict[str, Any]:
    """Map only fields that HA owns, including explicit clears."""
    due = item.due
    if isinstance(due, datetime):
        if due.tzinfo is None:
            raise ServiceValidationError("A timed deadline needs a time zone")
        instant = due.astimezone(UTC).isoformat(timespec="seconds").replace("+00:00", "Z")
        day = None
    else:
        instant = None
        day = due.isoformat() if due else None
    return {
        "title": item.summary,
        "done": item.status == TodoItemStatus.COMPLETED,
        "notes": item.description or "",
        "dueAt": instant,
        "dueDate": day,
    }


class ToodleList(CoordinatorEntity[ToodleCoordinator], TodoListEntity):
    _attr_supported_features = (
        TodoListEntityFeature.CREATE_TODO_ITEM
        | TodoListEntityFeature.UPDATE_TODO_ITEM
        | TodoListEntityFeature.DELETE_TODO_ITEM
        | TodoListEntityFeature.SET_DESCRIPTION_ON_ITEM
        | TodoListEntityFeature.SET_DUE_DATE_ON_ITEM
        | TodoListEntityFeature.SET_DUE_DATETIME_ON_ITEM
    )

    def __init__(self, entry: ToodleEntry, list_id: str) -> None:
        super().__init__(entry.runtime_data)
        self._list_id = list_id
        self._attr_unique_id = f"{entry.entry_id}:{list_id}"

    @property
    def name(self) -> str:
        record = self.coordinator.data.get(self._list_id)
        return record.name if record else "Toodle-Do"

    @property
    def available(self) -> bool:
        return super().available and self._list_id in self.coordinator.data

    @property
    def todo_items(self) -> list[TodoItem] | None:
        if not self.available:
            return None
        return [task.item for task in self.coordinator.data[self._list_id].tasks.values()]

    def _task(self, uid: str | None) -> Task:
        if self.available and uid and (task := self.coordinator.data[self._list_id].tasks.get(uid)):
            return task
        raise ServiceValidationError("Task not found in this list")

    @asynccontextmanager
    async def _writing(self):
        if not self.available:
            raise ServiceValidationError("List is not available")
        try:
            yield self.coordinator.client
        finally:
            # Also replace stale versions after conflicts or a partial batch delete.
            await self.coordinator.async_refresh()

    async def async_create_todo_item(self, item: TodoItem) -> None:
        async with self._writing() as client:
            await client.create(self._list_id, _values(item))

    async def async_update_todo_item(self, item: TodoItem) -> None:
        task = self._task(item.uid)
        previous = _values(task.item)
        changes = {key: value for key, value in _values(item).items() if value != previous[key]}
        if changes:
            async with self._writing() as client:
                await client.update(item.uid, task.version, changes)

    async def async_delete_todo_items(self, uids: list[str]) -> None:
        versions = {uid: self._task(uid).version for uid in uids}
        async with self._writing() as client:
            for uid, version in versions.items():
                await client.delete(uid, version)

    async def async_set_metadata(self, uid: str, **changes: Any) -> None:
        task = self._task(uid)
        if not changes:
            raise ServiceValidationError("Specify priority, starred or tags")
        async with self._writing() as client:
            await client.update(uid, task.version, changes)
