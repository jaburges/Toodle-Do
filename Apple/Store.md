# Ordinary Apple store

Use `Store.shared` on the main actor for the app and App Intents. The observable
interface is in [Integration.md](Integration.md); wire types and operations are
in [the v1 contract](../docs/api.md). Widgets receive only `WidgetSnapshot.publish`
after load and task changes. The app, not the store, reconciles reminders.

## Local edits

The first launch creates Work, Personal and Home, with no tasks or fields.
All three record types work offline, including before the first connection.
Pass version zero for new records. For changes and deletes use the current
record from `store.tasks`, `store.lists` or `store.fields`; successful saves
advance its local version. A stale editor, invalid input, nonempty list,
in-use field or failed write returns `false` and sets `store.error`.

Application Support/ToodleDo/ordinary-v1.json is an atomic snapshot containing
the ordinary records, server binding, ordered pending mutations and any current
conflict. Each save/delete commits that file before publishing the edit.
An unreadable file blocks writes instead of being replaced by a fresh store.
This is personal-scale, single-writer storage, **not** the encrypted vault.
Do not put secrets or private records here. Pending changes include prior
values until acknowledged; dates have the server's UTC second precision.

## Connection and retry

Enter an HTTPS base URL without `/v1`, credentials, query or fragment, and the
owner token. Local development also accepts HTTP on `localhost`, `127.0.0.1`
or `[::1]`. Redirects are refused, including same-origin redirects. The app
checks owner access with `GET /v1/agents` before assigning any offline work.
The bearer token goes to device-only Keychain storage under the canonical
endpoint, never the snapshot, widget or defaults. An optional Cloudflare Access
service token (Client ID and Client Secret) is stored the same way and sent as
`CF-Access-Client-Id` and `CF-Access-Client-Secret` on every request; both
blank sends neither. It can be changed while connected. An Access login
redirect or HTML 401/403 is reported as a Cloudflare Access rejection. A signed app with working
Keychain access is required. `connected` indicates configured credentials,
not network reachability.

Connecting, saving, deleting and resolving trigger sync when possible. Call
`await store.sync()` on activation or manual refresh to retry a network error
or fetch changes made elsewhere. A disconnected sync is a no-op. Disconnect
removes the credential, invalidates in-flight responses and retains both data
and the original server binding. Requests already sent can still commit on
the server. Reconnect to that same URL to finish pending work. To switch,
finish syncing, disconnect, then connect to the new URL. A successful switch
replaces the clean local cache; it never uploads the previous server's data.

## Replay and conflicts

Each edit has a persistent idempotency key. POST includes the client ID;
PATCH sends changed properties, including explicit nulls for cleared options.
PATCH and DELETE use the previous version as `If-Match`. The queue preserves
order across collections and does not collapse completion events. An
acknowledgment removes only its own mutation; a retry after a lost reply
uses the same body, version and key. All three collections refresh together
after replay. An edit during refresh discards that download and resumes replay.

A rejected mutation (404, 409, 412 or 422) pauses replay at the first
conflict. The UI presents `conflict.summary` and calls `resolve(_:keepMine:)`:

- **Keep mine** uses the local record contents or deletion, rebases subsequent
  edits on the fetched server version and retries with new keys. A remotely
  deleted record needs a fresh ID; queued references are updated too.
- **Use server** discards all pending changes for that record and installs
  the server copy or deletion. Other pending records remain queued.

Another concurrent edit or an unresolved constraint, such as a remotely
nonempty list, can cause a new conflict. Keep mine cannot bypass backend
validation. Admin `request` calls are online-only and are not queued.

`Tests/StoreTests.swift` uses temporary stores, injected credentials and
scripted HTTP responses. It does not require a real account or change the
app's Keychain, widget snapshot or ordinary store.
