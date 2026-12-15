"""Shared REST, proposal and MCP wire types. Validate whole records after merging edits."""

import re
from datetime import UTC, date, datetime
from typing import Annotated, Literal, Self
from uuid import uuid4
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import (
    AfterValidator,
    BaseModel,
    ConfigDict,
    Field,
    HttpUrl,
    TypeAdapter,
    model_validator,
)


def new_id() -> str:
    return uuid4().hex


def local_date(value: str) -> str:
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        raise ValueError("expected YYYY-MM-DD")
    return date.fromisoformat(value).isoformat()


def timestamp(dt: datetime) -> str:
    return dt.astimezone(UTC).isoformat(timespec="seconds").replace("+00:00", "Z")


def instant(value: str) -> str:
    if not re.fullmatch(
        r"[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt][0-9]{2}:[0-9]{2}:[0-9]{2}"
        r"(?:\.[0-9]+)?(?:[Zz]|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])",
        value,
    ):
        raise ValueError("expected an RFC 3339 instant with offset")
    try:
        return timestamp(datetime.fromisoformat(value.upper()))
    except OverflowError as exc:
        raise ValueError("instant outside UTC range") from exc


def timezone(value: str) -> str:
    try:
        ZoneInfo(value)
    except (ValueError, ZoneInfoNotFoundError) as exc:
        raise ValueError("invalid IANA time zone") from exc
    return value


def web_url(value: str) -> str:
    if not re.fullmatch(r"https?://[^\s\\]+", value, re.I):
        raise ValueError("expected HTTP(S) URL")
    parsed = HttpUrl(value)
    if parsed.username is not None or parsed.password is not None:
        raise ValueError("URL credentials are not allowed")
    return value


Id = Annotated[str, Field(pattern="^[A-Za-z0-9_-]{1,100}$")]
Title = Annotated[str, Field(pattern=r"\S", max_length=4096)]
Day = Annotated[str, AfterValidator(local_date)]
Instant = Annotated[str, AfterValidator(instant)]
Zone = Annotated[str, AfterValidator(timezone)]
URL = Annotated[str, AfterValidator(web_url)]
Role = Literal["off", "read", "suggest", "write"]
Collection = Literal["lists", "tasks", "fields"]
Kind = Literal["text", "number", "date", "checkbox", "url"]
Color = Literal["lagoon", "ocean", "iris", "honey", "berry", "slate"]
Priority = Literal["low", "normal", "high", "urgent"]
Repeat = Literal["daily", "weekly", "monthly", "yearly"]
Version = Annotated[int, Field(gt=0)]


class Model(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, allow_inf_nan=False)


class Record(Model):
    id: Id = Field(default_factory=new_id)
    version: Version = 1


class TaskList(Record):
    name: Title
    color: Color = "ocean"
    icon: Title | None = None

    @model_validator(mode="after")
    def real_list(self) -> Self:
        if self.id in {"today", "important", "planned"}:
            raise ValueError("reserved list ID")
        return self


class Definition(Record):
    name: Title
    kind: Kind


def validate_value(kind: Kind, value: str) -> None:
    if kind == "date":
        local_date(value)
    if kind == "checkbox" and value not in {"true", "false"}:
        raise ValueError("expected true or false")
    if kind == "number" and not re.fullmatch(r"[+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)", value):
        raise ValueError("expected decimal number")
    if kind == "url":
        web_url(value)


class Step(Model):
    id: Id = Field(default_factory=new_id)
    title: Title
    done: bool = False


class LinkKey(Model):
    provider: Title
    account: Title
    containerId: Title
    objectType: Title
    objectId: Title

    def identity(self) -> tuple:
        return tuple(getattr(self, k) for k in LinkKey.model_fields)


class Link(LinkKey):
    url: URL | None = None


class Task(Record):
    listId: Id
    title: Title
    notes: str = ""
    done: bool = False
    starred: bool = False
    priority: Priority = "normal"
    day: Day | None = None
    dueAt: Instant | None = None
    dueDate: Day | None = None
    remindAt: Instant | None = None
    startAt: Instant | None = None
    repeatRule: Repeat | None = None
    timeZone: Zone | None = Field(default=None, exclude_if=lambda value: value is None)
    tags: list[Title] = []
    categories: list[Title] = []
    steps: list[Step] = []
    fields: dict[Id, str] = {}
    links: list[Link] = []

    @model_validator(mode="after")
    def check_integrity(self) -> Self:
        if self.dueAt and self.dueDate:
            raise ValueError("dueAt and dueDate are mutually exclusive")
        if len({step.id for step in self.steps}) != len(self.steps):
            raise ValueError("duplicate step ID")
        if len({link.identity() for link in self.links}) != len(self.links):
            raise ValueError("duplicate external link")
        return self


RECORDS = {"lists": TaskList, "tasks": Task, "fields": Definition}
ID_ADAPTER = TypeAdapter(Id)


class AgentCreate(Model):
    name: Title
    role: Role = "off"
    canDelete: bool = False
    canCreateFields: bool = False


class Agent(AgentCreate):
    id: Id


class Operation(Model):
    collection: Collection
    action: Literal["create", "patch", "delete"]
    id: Id | None = None
    version: Version | None = None
    data: dict = {}

    @model_validator(mode="after")
    def shape(self) -> Self:
        if self.action == "create":
            if self.id is not None or self.version is not None:
                raise ValueError("put a client-generated ID inside create data")
        elif self.id is None or self.version is None:
            raise ValueError("patch/delete require id and version")
        elif self.action == "delete" and self.data:
            raise ValueError("delete takes no data")
        return self


class Changes(Model):
    operations: list[Operation] = Field(min_length=1, max_length=50)


class Proposal(Model):
    summary: Title
    changes: Changes
