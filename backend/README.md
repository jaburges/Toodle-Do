# Toodle-Do backend

Single-owner FastAPI service, SQLite (WAL), built-in reminder worker and official Python MCP SDK
Streamable HTTP transport. One process and one local database per installation. No hosted service,
model, cloud build, third-party account or access token other than your own service secret is required.
See [the shared v1 contract](../docs/api.md) for the exact JSON schema.

## Start locally

Run from `backend/`. Install `uv` and Python 3.12–3.14 (Docker uses 3.13).

```sh
uv sync --locked --python 3.13
export TOODLE_TOKEN="$(uv run python -c 'import secrets; print(secrets.token_urlsafe(48))')"
export TOODLE_DB="$PWD/toodle.db"
export TOODLE_TZ=America/Los_Angeles
uv run uvicorn toodle.main:create_app --factory --host 127.0.0.1 --port 8765 --no-access-log
```

The generated secret is for a temporary shell. For a real installation, generate it once and keep
it in a secret manager. Set the same value on restart. Startup fails without at least 32 visible
ASCII characters, no spaces. Protect the DB directory and credentials. Do not use a network share,
multiple application replicas, a synchronised folder or `:memory:`. The default DB outside Docker is
`./toodle.db`; a new file receives Work, Personal and Home exactly once. The default timezone is UTC.
Use IANA timezone names, not a numeric offset.

### Docker

Use the same exported `TOODLE_TOKEN`. Do not pass the host's `TOODLE_DB` into Docker.

```sh
docker pull ghcr.io/jaburges/toodle-do:latest
docker run --name toodle-do -d --restart unless-stopped \
  -p 127.0.0.1:8765:8765 --cap-drop ALL --security-opt no-new-privileges \
  -v toodle-data:/data -e TOODLE_TOKEN -e TOODLE_TZ \
  ghcr.io/jaburges/toodle-do:latest
curl --fail http://127.0.0.1:8765/health
```

For [Compose or a local build](../docs/hosting.md), use the hosting guide.
The image runs as `toodle` (UID/GID 10001), listens on port 8765 and stores `/data/toodle.db`
and SQLite sidecars on the mounted volume. For bind mounts, prepare a directory owned by 10001:10001,
mode `0700`. Health is a public database-read check, not an assurance that a webhook succeeded.
The image uses architecture-native Python and uv base images; build/test each target before release.
Use loopback or a private TLS reverse proxy; never expose plain HTTP remotely. Preserve `Host`,
`Authorization`, request bodies and response types, set reasonable request-size/rate limits and keep
task queries and secrets out of proxy logs. No built-in TLS or OAuth issuer.

## REST

In a shell with the same token:

```sh
base=http://127.0.0.1:8765
curl --fail -H "Authorization: Bearer $TOODLE_TOKEN" "$base/v1/lists"
curl --fail -H "Authorization: Bearer $TOODLE_TOKEN" -H 'Idempotency-Key: demo-create' \
  -H 'Content-Type: application/json' -d '{"id":"brief","listId":"work","title":"Launch brief"}' \
  "$base/v1/tasks"
curl --fail -X PATCH -H "Authorization: Bearer $TOODLE_TOKEN" -H 'If-Match: 1' \
  -H 'Idempotency-Key: demo-change' -H 'Content-Type: application/json' \
  -d '{"notes":"Check figures","priority":"high"}' "$base/v1/tasks/brief"
```

- `/v1/lists`, `/v1/tasks`, `/v1/fields`: GET bare arrays, POST a JSON object (201). GET,
  PATCH or DELETE `/{id}`. Omit the ID on create to have it generated. `GET /v1/tasks?listId=work&done=false&q=launch`
  combines filters; search is case-insensitive, all terms, across title, notes, tags, categories,
  custom values, steps and external records. The service targets personal-scale data; reads are
  unpaginated and search scans matching records.
- PATCH/DELETE require unquoted decimal `If-Match`; missing is 428, malformed 422, stale 412.
  Send changes only (never `id` or `version`); omitted properties survive. Null clears optional
  dates, repeat, timezone or icon. Arrays and `fields` replace their entire previous value.
  Clear `dueAt` when switching to `dueDate` and vice versa. Nonempty lists and used definitions
  cannot be deleted (409). DELETE returns 204. Deleted record IDs remain reserved against stale
  writes. The service does not implement undelete; use a new ID for a replacement.
- `Idempotency-Key` is optional on REST but strongly recommended on **every** mutation. Generate a
  fresh opaque value (1–255 characters) per logical action. Resend it with identical input including
  the same revision on network failure. The successful response is stored atomically with the action
  per actor, across restarts. A changed request using that key gets 409. An exact replay may return
  an older revision; refresh before further editing. Failed transactions consume no key. Current
  permissions are checked before replay. On 412 fetch current data and reconcile, don't overwrite blindly.
- Collections use case-sensitive IDs, `[A-Za-z0-9_-]{1,100}`. Field names are unique ignoring case
  and surrounding whitespace. Field values are strings: free text, finite decimal notation without
  exponent, `true`/`false`, `YYYY-MM-DD`, or HTTP(S) URL without user info. Definition kind cannot
  change while referenced. Duplicate step IDs or duplicate five-part link identities are rejected.
  A link is metadata, not a provider connection. Never put credentials into text, fields or links.
- Owner-only `GET /v1/audit?after=0&limit=100` returns a sequence of committed mutations with
  actor, time, action, collection, ID, revision and task completion state (0/1), with proposal IDs
  on approved changes. Use `after` with the last sequence number (max 1000 records/request).
  It is an activity log, not immutable storage or a full history of prior text.

### Agents, suggestions and MCP

Use the owner REST token to POST `/v1/agents` with e.g.
`{"name":"Planner","role":"suggest","canDelete":false,"canCreateFields":false}`.
Securely store the response's `token` immediately; it isn't returned by GET `/v1/agents`.
Only retrying the exact issuance with the original idempotency key can reproduce that same
response before revocation or owner-key rotation. SQLite stores token digests, not plaintext tokens.
PATCH `/v1/agents/{id}` to change role or flags. DELETE revokes the agent permanently. Rotating
the owner secret alone does **not** invalidate existing agent tokens; revoke those separately.

Roles are account-wide. `off` (default) denies everything; `read` can read all ordinary records;
`suggest` can also submit changes for owner approval; `write` can also edit records. Direct
record deletion additionally requires `canDelete`; creating or editing a field definition requires
`canCreateFields`. Writers can use existing definitions and edit embedded steps, values and links.
Only the owner manages identities, reviews the full pending queue, makes decisions and reads audit/alerts.

Send a scoped token in `Authorization: Bearer …` on **each** request to
`http://127.0.0.1:8765/mcp`, including initialization and discovery. Owner tokens are rejected
on MCP. The SDK runs stateless Streamable HTTP with JSON responses. The originating request and a
fresh permission check inside the database transaction identify the actor. Tools are discoverable
regardless of role, but denied at execution when outside scope. For a TLS proxy explicitly add
its host (including port if nonstandard) to comma-separated `TOODLE_MCP_HOSTS`, e.g.
`tasks.example.org,tasks.internal:8443`. The SDK allows loopback hosts by default. This is not a
cloud-agent wake-up mechanism; clients requiring OAuth discovery need a separate gateway.

- `whoami`, `list_lists`, `list_fields`, `search_tasks` (empty query lists tasks), `get_record`
  (`collection` = `lists`, `tasks` or `fields`).
- `create_list`, `update_list`, `create_task`, `update_task`, `create_field`, `update_field`,
  `delete_record`. Use `changes: {"done":true}` to complete and `{"done":false}` to reopen.
  Task creation exposes the full schema. `update_task` accepts a partial `changes` object for
  any mutable property, including `listId`, notes, steps, scheduling, priority, star and My Day.
- `set_custom_field` (`null` removes a value), `put_step`, `remove_step`, `put_link`, `remove_link`
  edit individual members without overwriting siblings. `put_step` with no ID appends; supply an
  existing step ID and title to edit it. A link's identity excludes its optional URL.
- `propose_changes`, `list_proposals`. Every MCP mutation requires `idempotencyKey`; edits/deletes
  require the current record `version`, including task version for embedded edits.

The `propose_changes` arguments (minus `idempotencyKey`) are also the JSON body for scoped
`POST /v1/proposals`. Example:

```json
{
  "summary": "Define project code and set it on the launch brief",
  "changes": {
    "operations": [
      {"collection":"fields","action":"create","data":{"id":"project","name":"Project","kind":"text"}},
      {"collection":"tasks","action":"patch","id":"brief","version":2,"data":{"fields":{"project":"Daybreak"}}}
    ]
  }
}
```

Operations are ordered (1–50); deletes use `action: "delete"`, `collection`, `id` and `version`.
The service previews the full batch in a rolled-back savepoint. GET `/v1/proposals` returns
pending proposals (agents see only their own). Review the **actual operations**, not just the
summary: approval explicitly authorizes all operations, including proposed definitions or deletions,
as the owner. POST `/v1/proposals/{id}/approve` or `/dismiss` with an empty body. Approval rechecks
author eligibility and all versions, and commits the changes, audit and decision together. A stale
batch changes nothing and stays pending. Dismiss it and submit a new proposal after reconciliation.

## Scheduler and recurrence

Each poll reconstructs missed work from open tasks and records notifications in a SQLite outbox.
`GET /v1/alerts?limit=100` (owner, newest first, max 1000) shows `pending`, `recorded` (no webhook),
`sent` or `cancelled`, attempts and the event body. Environment options:

- `TOODLE_TZ=UTC`: account clock. An optional task `timeZone` extension (IANA name, omitted when
  null) overrides it for date-only deadlines and repeat arithmetic. Instants remain UTC seconds.
- `TOODLE_POLL_SECONDS=30`; `TOODLE_OVERDUE_MINUTES=60` for timed deadlines.
  `TOODLE_ALL_DAY_AT=09:00` for all-day deadlines, overdue the next local day at the same time.
- `TOODLE_QUIET_START=22:00`, `TOODLE_QUIET_END=07:00` (equal disables quiet hours).
  `TOODLE_DAILY_AT=08:00` sends at most one optional digest of open tasks per account day;
  set to an empty string to disable it. Quiet-hour digests move to wake-up. All times use `HH:MM`.
- `TOODLE_WEBHOOK_URL` unset means **no outbound delivery**. Opt in only with a trusted destination
  such as a private Home Assistant webhook or an approved digest processor. Use HTTPS outside
  loopback. Treat this URL as a secret. It can receive titles and task metadata for the entire
  account independently of agent roles; unset it and restart to disable. Previously recorded
  notifications will not be retroactively delivered.

Webhook POSTs contain `id`, `kind` (`reminder`, `due`, `overdue`, `daily`), `scheduledAt` and
`tasks` (ID, list ID, version, title, priority, due date and instant only). Delivery rechecks open
state and schedule, including after restarts and before retries. Return 2xx and deduplicate by
`Idempotency-Key` (same as event ID). Timeouts/non-2xx retry with exponential delay up to one hour;
redirects are not followed. Claims expire after two minutes if the server crashes. Delivery can
repeat after a lost acknowledgment. A completion after the final check cannot recall an in-flight
message. Superseded events are dropped; after downtime only the latest applicable per-task alert
is delivered, not a backlog. Coincident deadlines and reminders combine. A title-only edit does
not re-notify. Changing `remindAt` reschedules the reminder, not the deadline. Choose a single
alert owner to avoid duplicate local device and webhook notifications; there's no cross-device
snooze/receipt protocol or native push provider here.

Completing an open repeating task creates one open successor in the same transaction. The original
remains completed; reopening/recompleting it does not fork another series. Creating a record already
done (e.g. import) does not spawn work. The successor resets steps and My Day, retains other content,
and advances due/start/reminder by the same local calendar-day delta. Daily/weekly preserve wall
time across DST, monthly/yearly clamp to month end while retaining the intended day. A task with
no dates gets a successor due one interval from completion. Late completion advances one interval,
not necessarily to a future date. This is not a general RRULE engine.

## Recovery, boundaries and verification

Stop the service, back up the **whole** `/data` volume including any WAL/SHM sidecars, and store
the owner secret separately. For a live backup use SQLite's online backup API, not a file copy.
Restore into an empty local volume while stopped, verify ownership, then restart with the same
settings. Verify `/health`, lists, tasks, agents and alert history. Restoring old state can restore
revoked credentials and old jobs; isolate the host, review agents and disable the webhook until
reconciled. Back up before upgrades. No automatic expiration: retry responses, proposals and
notification history may retain deleted content. Protect storage and backups accordingly.

This ordinary v1 store is **not encrypted end-to-end**. Do not submit vault data or keys. No
encrypted-list grant, private-list bridge, file attachments, profile sync or sharing is implemented
here. References do not fetch or sync third-party records. No model or external service is needed
for ordinary notifications.

```sh
uv run --locked ruff check .
uv run --locked ruff format --check .
uv run --locked pytest -q
docker build -t toodle-backend:local-test .
uv run --locked python tests/docker_smoke.py
```

Tests use disposable databases and generated credentials. The MCP test runs Uvicorn and concurrent
official SDK clients on loopback. The clock tests include a local webhook, retries, rechecks, DST
and restart scenarios. The separate Docker smoke script creates and removes its own temporary
containers and volume, checks UID, the running scheduler and persistence after replacement.
