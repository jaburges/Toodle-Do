# Microsoft To Do → Toodle-Do

One-way, insert-only Python 3.11+ CLI. Run from the repository root. Only
`capture` contacts Microsoft. `import` and `undo` **never write to Toodle-Do
without `--apply`**. No command changes Microsoft data.

## Try it without accounts

```sh
python3 -m migration preview migration/tests/fixtures/example.json
python3 -m unittest discover -s migration/tests -v
```

These use the standard library and system IANA time zone data. The fixture is
synthetic and includes a missing file and an unsupported recurrence on purpose.
Tests mock MSAL, Graph paging/file responses and the v1 API.

With backend dependencies installed, also run
`backend/.venv/bin/python -B -m migration.tests.backend_smoke -v`. This starts
the real API on an ephemeral loopback port, with a temporary SQLite database
and scheduler disabled, then tests import, repeat, user edit and guarded undo.

## Capture personal and work accounts separately

Use a Microsoft public client app registration supporting the intended account
types, with **Allow public client flows** enabled and only Microsoft Graph
**delegated `Tasks.Read`**. Remove default `User.Read` if present. No client
secret or application permissions. Device login may require organizational
approval. Do not move work data without authorization.

```sh
python3 -m venv migration/.venv
source migration/.venv/bin/activate
python -m pip install -r migration/requirements.txt
export MS_CLIENT_ID='<public application ID>'
umask 077
mkdir -p "$HOME/toodle-private"
P="$HOME/toodle-private"
python -m migration capture "$P/personal.json" --account personal > "$P/personal-preview.json"
python -m migration capture "$P/work.json" --account work > "$P/work-preview.json"
```

Follow the device prompt on stderr. `personal` uses `consumers`, `work` uses
`organizations`. MSAL handles sign-in scopes and refresh in memory; no token
cache on disk. Graph requests are GET only against the public v1.0 To Do API.
Lists, tasks (including completed), steps, linked resources and attachment
collections follow `@odata.nextLink`. Missing file bodies are fetched with
[`/$value`](https://learn.microsoft.com/en-us/graph/api/taskfileattachment-get?view=graph-rest-1.0);
denied or unavailable files are flagged. Page errors outside file access stop
capture. A capture is not an atomic mailbox snapshot: avoid edits during it.

Use a private, encrypted directory. Archives, reports and journals contain
personal data in **plaintext**. Never commit them or share console output.
Archives and journals use exclusive creation (0600 on POSIX); shell redirection
can overwrite reports. A completed capture saves its archive before mapping so
even validation failures can be reviewed. The full archive must fit in memory.

## Review and apply an offline archive

```sh
python -m migration preview "$P/personal.json"
python -m migration import "$P/personal.json"  # also fully offline
```

Both validate and show the mapped records, per-list open/completed totals,
original dates and zones, file names, sizes and SHA-256, and warnings. Review
every warning. Compare totals with Microsoft and spot-check DST boundaries,
all-day dates, recurring tasks, links and files before relying on the result.
Keep a verified original and correct any invalid input on a separate copy.

With `TOODLE_TOKEN` supplied in the environment by your secret manager, use
the [v1 API](../docs/api.md) base URL **without** `/v1`. HTTPS is required
except on loopback. Use a trusted destination and back up its database first.
The destination can run locally without internet access.

```sh
S=http://127.0.0.1:8765
python -m migration import "$P/personal.json" --server "$S"
python -m migration import "$P/personal.json" --server "$S" --apply --journal "$P/run-1.jsonl"
python -m migration import "$P/personal.json" --server "$S"  # reconcile again
```

`--server` alone reads lists and tasks. Apply creates missing records and reads
back the result. Compare `counts` and `destinationCounts`, `state`,
`differentFields`, `extraTaskIds` and `reconciled`. Reconciliation covers the
mapped fields and lists, not archive-only features. Existing IDs are never
updated, even when contents differ. Same-named lists (including built-ins) are
not merged. Stable IDs hash the source account, list and, where applicable,
task and step IDs. Each task also has a Microsoft To Do provenance link.
Reapplying uses a **new** journal, skips existing records and does not claim
them for undo. HTTP retries within a run reuse idempotency keys.

Graph IDs can change on moves. A missing task matching an old same-account
source ID or title outside the new snapshot is flagged `possibleMove` and
skipped. This heuristic can miss simultaneous moves and renames or flag two
unrelated tasks. `--allow-moves` with `--apply` creates **all** flagged tasks
as new copies; it does not move or delete old records.

## Undo

```sh
python -m migration undo "$P/run-1.jsonl" --server "$S"
python -m migration undo "$P/run-1.jsonl" --server "$S" --apply
```

Use only trusted original journals against the same installation. Undo checks
the server URL, deterministic IDs, original version and full returned record
digest. It deletes tasks before empty lists, sending the original version in
`If-Match`. Changed records, conflicts and nonempty lists stay. The server
reserves deleted IDs, so undo is not a way to reset and re-import on the same
database. Use a disposable installation for trials.

Each successful create receipt is flushed independently. This is not a
transaction: after interruption, reconcile and use a new journal for missing
records. Preserve all journals and undo newest first. If the server committed
but a receipt was never saved, undo deliberately leaves that record for manual
review. Exit 0 means the request completed (including previews with warnings);
1 means validation/runtime failure; 2 indicates CLI usage error or an applied
run with unresolved differences or retained records.

## Archive format and limits

See [the example](tests/fixtures/example.json). `format` is
`toodle-do.graph.v1`; `accountId` is MSAL's stable home account ID,
`accountType` is `personal` or `work`. `lists` contains Graph list objects
with nested `tasks`; every task needs `id`, `title`, `status` and
`checklistItems` (possibly empty). Keep `linkedResources`, `attachments` and
the remaining Graph fields intact. Attachment `contentBytes` is standard
base64; validation checks decoding and provided byte length. No filenames are
extracted. Only this JSON format is accepted, not PST or a hypothetical
retirement export. [Microsoft's transition page](https://support.microsoft.com/en-us/planner/to-do-to-planner)
had not finalized the new export format when checked on 2026-12-15. See also
[Graph task properties](https://learn.microsoft.com/en-us/graph/api/resources/todotask?view=graph-rest-1.0).

- `completed` maps to done, other statuses to open. Importance maps directly
  to priority, never to a star. Notes retain literal text/markup, steps keep
  check state, categories remain separate, and title `#hashtags` supplement
  optional archive `tags`. Links keep external IDs and supported HTTP(S) URLs.
- Timed values normalize to UTC seconds. Windows zones map to IANA via Babel;
  install requirements for full coverage. The backend's optional `timeZone`
  uses recurrence, then due, start or reminder zone. Unknown zones and
  ambiguous/nonexistent local times fail validation; supply an explicit offset
  for ambiguous times. Disabled reminders do not fire.
- Graph lacks an all-day flag. Midnight due values default to **local calendar
  dates**, with a warning; use `--midnight-timed` consistently on preview and
  import for timed midnight, or set `isAllDay` per task on an archive copy.
- Unbounded interval-one daily, weekly, absolute monthly and absolute yearly
  rules map when their selectors match the task date. Complex rules remain in
  the archive without activating a misleading schedule.
- My Day, list groups, sharing, assignments, original timestamps, extensions
  and completion history have no full migration. Shared lists become private.
  The API has no file upload; keep the archive for file content.
