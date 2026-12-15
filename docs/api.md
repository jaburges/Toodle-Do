# Toodle-Do v1 protocol

One owner, multiple clients. Base URL excludes `/v1`. All `/v1` requests use
`Authorization: Bearer <owner token>` (or a scoped integration token). Use TLS
outside loopback. `GET /health` is public. JSON, camelCase, UTF-8. No real
credentials in the repository. Default port 8765. Server env `TOODLE_TOKEN`
(required, at least 32 characters), `TOODLE_DB` (SQLite file, `/data/toodle.db` in Docker).

## Collections

`GET /v1/lists`, `GET /v1/tasks`, `GET /v1/fields` return bare JSON arrays of
active records. `GET /v1/tasks?listId=work` filters by list. `GET /v1/{collection}/{id}`
returns one. `POST /v1/{collection}` accepts client-generated IDs and returns
the saved record (version 1). `PATCH /v1/{collection}/{id}` sends partial
changes, preserving omitted fields. Explicit null clears an optional field.
`DELETE /v1/{collection}/{id}` returns 204. Both require `If-Match: <version>`
(decimal, unquoted); stale writes return 409 or 412. Don't cascade list deletion:
reject nonempty lists. Errors include `detail`. Accept `Idempotency-Key` on
mutations; retrying the same actor, key and operation returns the original result.
IDs are case-sensitive URL-safe strings `[A-Za-z0-9_-]{1,100}`. Reserve `today`,
`important`, `planned` for virtual views, never use as list IDs.

Seed fresh databases and local stores with these three actual lists:
`work` Work / ocean, `personal` Personal / iris, `home` Home / honey.
`icon: null` means automatic; other icons are SF Symbol names. Palette:
lagoon, ocean, iris, honey, berry, slate. Color and icon belong to the list.

```json
{"id":"work","name":"Work","color":"ocean","icon":null,"version":1}
```

Task creation requires only `title` and `listId`. Defaults below, except for
example IDs. All instants use RFC 3339 with timezone, normalized to UTC seconds
with trailing Z. `day` is a local calendar date (YYYY-MM-DD) selected for My Day
independent of due date. `dueDate` is an optional local date for all-day tasks,
mutually exclusive with `dueAt`. `priority`: low, normal, high, urgent.
`repeatRule`: null, daily, weekly, monthly, yearly. `fields` maps definition
IDs to values encoded as strings (including ISO dates, decimal numbers,
true/false and HTTP(S) URLs). `links` can contain multiple external records,
including those without a registered field definition. No credentials in fields.

```json
{
  "id":"sample","listId":"work","title":"Send the launch brief","notes":"",
  "done":false,"starred":false,"priority":"normal","day":null,
  "dueAt":null,"dueDate":null,"remindAt":null,"startAt":null,"repeatRule":null,
  "tags":[],"categories":[],"steps":[],"fields":{},"links":[],"version":1
}
```

Step: `{"id":"s1","title":"Check figures","done":false}`.
Link: `{"provider":"Outlook","account":"Work","containerId":"calendar-id","objectType":"event","objectId":"event-id","url":null}`.
Field definition: `{"id":"project","name":"Project code","kind":"text","version":1}`.
Kinds: `text`, `number`, `date`, `checkbox`, `url`. External references use `links`.

## Agent controls

Only the owner administers agents. `GET /v1/agents` returns an array:
`{"id":"...","name":"Claude","role":"suggest","canDelete":false,"canCreateFields":false}`.
`POST /v1/agents` accepts name, role and flags and returns that record plus
`token` just once. `PATCH /v1/agents/{id}` accepts role and flags.
`DELETE /v1/agents/{id}` revokes. Account-wide roles `off`, `read`, `suggest`,
`write`. Write does not imply delete or field creation. Off denies reads too.
`GET /v1/proposals` returns pending suggestions, each with at least string
`id`, `agentName`, `summary` and `changes` (JSON object). Owner decisions:
`POST /v1/proposals/{id}/approve` or `/dismiss`, empty body.

`/mcp` is the Streamable HTTP endpoint for agent tokens. The sync service is
not a decryption endpoint. A paired local bridge is a separate trusted recipient.
