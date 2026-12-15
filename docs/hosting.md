# Hosting Toodle-Do

Choose **one** server: Docker Compose, Unraid, or the Home Assistant OS app
(formerly add-on). Each has its own database and scheduler. The Home Assistant
**integration** is a client for any of them; it does not start a server.

The planned `ghcr.io/jaburges/toodle-do:latest` image is **not published yet**.
All three hosts have a source-build path below. Start in the repository root.
Use a private random owner token of at least 32 visible ASCII characters without
spaces. Generate one with `openssl rand -hex 32` and save it in a password
manager. Do not commit it, paste it into a URL, or share rendered Compose config.

## Docker Compose

Export `TOODLE_TOKEN` from your secret manager. Alternatively, create a private
file **outside the repository** containing `TOODLE_TOKEN=...` and use
`docker compose --env-file /path/to/private.env` for every Compose command.
Set `TOODLE_TZ` to your IANA time zone (default `UTC`).

```sh
docker compose config --quiet
docker compose up -d --build --wait
curl --fail http://127.0.0.1:8765/health
```

This builds `toodle-do:local` from `backend/`, runs as UID:GID `10001:10001`,
and persists SQLite at `/data/toodle.db` in `toodle-data`. Keep the Compose
project name stable to reuse its volume. `TOODLE_PORT` changes only the host
port. Stop with `docker compose down` **without** `-v`. Rebuild after updates.
After publication, set `TOODLE_IMAGE=ghcr.io/jaburges/toodle-do:latest` (or a
verified immutable digest), then `docker compose pull` and
`docker compose up -d --no-build --wait`.

Standalone native and multi-architecture builds, neither of which publishes:

```sh
docker build -t toodle-do:local ./backend
docker buildx build --platform linux/amd64,linux/arm64 \
  -t ghcr.io/jaburges/toodle-do:latest \
  --output type=oci,dest=/tmp/toodle-do.oci.tar ./backend
```

The latter requires a local multi-platform builder with OCI export support.
Test both architectures and publish a versioned image separately before a
release; pin the app's base image and Unraid repository to a reviewed release.

## Unraid

1. Build the native image above on the Unraid host, or build with
   `docker buildx build --platform linux/amd64 --load -t toodle-do:local ./backend`
   for an x86-64 host and transfer it via `docker save` / `docker load`.
2. Create a **new** local appdata directory writable by `10001:10001`, e.g.
   `install -d -m 0700 -o 10001 -g 10001 /mnt/user/appdata/toodle-do`.
   Use local storage with SQLite locking, not a network mount.
3. Copy `unraid/toodle-do.xml` to
   `/boot/config/plugins/dockerMan/templates-user/my-Toodle-Do.xml`. In Docker
   → Add Container select this user template. Before publication, replace
   Repository with `toodle-do:local` and use the local image without a pull.
   If your Docker Manager insists on pulling, run the Compose setup instead.
4. Configure the owner token, time zone and `/data` mapping. The token is
   masked in the UI, **not encrypted** in the saved template. Protect flash
   backups. The host port is bound to loopback in Advanced → Extra Parameters.
   Check `/health` on the host, restart and verify a test task survives.

## Home Assistant OS app

**Before publication:** run the following on a development computer with
Python 3. The destination must not exist. This copies just the backend sources,
lockfile and app wrapper into one Supervisor build context.

```sh
python3 add-ons/stage_local.py /tmp/toodle_do
# Optional: verify the generated build locally.
docker build -t toodle-do:ha-local /tmp/toodle_do
```

Copy that generated `toodle_do` folder to the HA OS local apps share
(`/addons/toodle_do`, with `config.yaml` directly inside). Refresh the app
store and install Toodle-Do under Local apps. Supervisor builds it on the
device; it needs access to the Python base image, uv and package index.
To update, stage the new version in a fresh directory, replace the local app
sources and rebuild. Do not copy a working database into the build context.

**Once both this repository and the backend image are available:** add
`https://github.com/jaburges/Toodle-Do` to the app store's Repositories menu.
Install Toodle-Do. The store builds `add-ons/toodle_do/Dockerfile` on top of
the published backend. The local and repository apps have separate storage;
do not switch between them without migrating your data.

In Configuration set `token` to the owner token, save and start. Host
networking shares Core's loopback, so port 8765 must be free. The wrapper
reads Supervisor's options, prepares `/data/db` as root, drops to the image's
non-root user and starts the same backend on **127.0.0.1 only**. It uses the
Supervisor time zone and `/data/db/toodle.db`. There is no ingress panel.
Use `http://127.0.0.1:8765` from HA OS Core.

## Connecting clients

Loopback belongs to the calling machine or network namespace. If Core or a
phone is on a different host or in a separate container, use a trusted HTTPS
reverse proxy that can reach the server's host loopback. Forward the original
paths, query strings, `Authorization`, `If-Match` and `Idempotency-Key`.
Use a certificate trusted by the client; do not expose plain HTTP to the LAN
or internet. Keep `/mcp` private unless separately configured for agent use.

### Home Assistant integration (Core 2026.12 or later)

1. From a local checkout copy `custom_components/toodle_do` into
   `/config/custom_components/toodle_do` and restart Core. Once the code is
   on GitHub, the alternative is HACS → Custom repositories → add
   `https://github.com/jaburges/Toodle-Do` as **Integration**, download
   Toodle-Do and restart. Use one installation method.
2. Prefer a dedicated, revocable agent token from the owner's agent settings
   or [`POST /v1/agents`](api.md). Use `write` and enable `canDelete` only
   if HA may delete tasks. No field-creation grant is needed. A read token
   can view lists but the server will reject edits; action buttons are not
   hidden based on token scope. The owner token grants broader access.
3. Settings → Devices & services → Add integration → Toodle-Do. Enter the
   base URL **without** `/v1`, and the token. Select lists explicitly;
   none are selected by default. Reconfigure to change the selection.
   Revoked access prompts reauthentication.
4. Check To-do lists. Each selection creates a `todo` entity. Use
   `todo.add_item`, `todo.get_items`, `todo.update_item` and
   `todo.remove_item`. To test Assist, explicitly expose a non-sensitive
   shopping list to the assistant, add an item, then complete it on another
   client. Check the open count after the next poll (about 30 seconds).

Selection controls what HA fetches and exposes, **not** server-side
authorization: v1 tokens are account-wide and list discovery returns names.
Do not select private lists. Selected tasks and notes may be visible to other
HA users, automations and backups. There is no encrypted-list support in v1;
the connector skips records marked private or encrypted and never decrypts.

Standard changes patch only changed titles, completion, notes and deadlines.
All-day dates stay local; timed deadlines use UTC. Steps, recurrence, reminder
times, links and custom fields stay in Toodle-Do. To change additional fields,
use the task `uid` from `todo.get_items` and the actual entity ID, for example:

```yaml
action: toodle_do.set_metadata
target:
  entity_id: todo.work
data:
  uid: "replace-with-task-id"
  priority: high
  starred: false
  tags: [shopping, weekend]
```

Omit fields to preserve them; `tags` replaces the complete tag list. Writes
use the displayed task version. If someone changed it, HA refreshes and
reports a conflict. Review before retrying. Bulk deletes are individual
requests, so some can succeed before another fails. After an ambiguous
network failure check the list before resubmitting a create.

## Backups, upgrades and recovery

- Before upgrading, stop the writer and back up the **entire** data directory,
  including any SQLite WAL and shared-memory files, to protected storage.
  Keep the original image version, settings and owner token separately.
  For Compose use `docker compose stop` then `docker compose cp -a
  toodle-do:/data/. /path/to/new-backup/` with a new empty destination.
  For Unraid stop the container and copy its appdata, preserving ownership.
  HA OS uses cold backups: include this app and encrypt the backup.
- Restore into a new empty volume or directory with the service stopped,
  preserving `10001:10001` ownership of the database directory and files.
  For HA OS restore the matching app backup via Supervisor. Start with the
  backed-up version and token before upgrading. Never run two schedulers
  against one database. Test a restore in isolation with outbound delivery
  disabled before replacing a live database.
- Verify `/health`, list membership, completed tasks, alert history and
  agent permissions after restart, upgrade and restore. The integration
  cache is not a backup. Service backups contain plaintext v1 data; they
  do not provide recovery keys for any future encrypted content.

## Local validation

```sh
uv run --no-project --python 3.14 --with homeassistant==2026.12.2 \
  --with pytest --with pytest-asyncio --with pyyaml \
  python -B -m pytest -p no:cacheprovider -o asyncio_default_fixture_loop_scope=function tests/ha
docker build --build-arg BACKEND_IMAGE=toodle-do:local \
  -t toodle-do:ha-wrapper add-ons/toodle_do
docker run --rm --network none \
  --mount "type=bind,source=$PWD/tests/ha/options.json,target=/data/options.json,readonly" \
  toodle-do:ha-wrapper
```

The last command runs in the foreground with disposable storage and a
synthetic token. Stop with Ctrl-C. These checks do not replace testing the
store, real Supervisor backups, Assist or Unraid Docker Manager on target hosts.
