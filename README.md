# Toodle-Do

Toodle-Do is a personal task manager for iPhone, Mac and Windows. Work offline,
or run your own server to sync devices and let AI agents help with your lists.
Give an agent permission to **suggest** changes and you can review the exact
edits before anything changes.

[Run the app](#run-the-app) · [Self-host](#self-host-with-docker) ·
[Connect an agent](#connect-an-agent) · [Home Assistant](#home-assistant) ·
[Import Microsoft To Do](#import-microsoft-to-do)

![iPhone showing Today, agent proposals, a packing checklist and starred tasks at night, using sample data](docs/daybreak.png)

## What you can do

- **Plan today.** See tasks you chose for today alongside due and overdue work.
  Star important items independently of their priority. Break a task into steps,
  attach notes and links, and organize lists with colors, icons and tags.
- **Capture on the go.** On iPhone, swipe the landscape to switch lists or a
  row to complete or delete a task. Customize the five navigation slots and
  swipe actions under **Profile → General settings**. The landscape follows
  local time and [optional weather](Apple/Weather.md).
- **Get reminders.** Set a reminder separately from the deadline. Use
  [Siri, Shortcuts, the Action Button, widgets or Apple Reminders](Apple/System.md).
  Widget completions apply when the app reopens. Apple Reminders copies are one-way.
- **Automate follow-up.** The server schedules recurring tasks and can send
  [reminders, overdue alerts and daily summaries](backend/README.md#scheduler-and-recurrence)
  to a trusted HTTPS webhook, even when the apps are closed.

## Run the app

This is a single-owner project distributed as source. There is no hosted
account, web dashboard or multi-user sharing. **No server is required to start.**

- **iPhone and Mac (OS 26+):** clone the whole repository, open
  `Apple/ToodleDo.xcodeproj`, choose **Toodle-Do iOS** or **Toodle-Do macOS**
  and press ⌘R. Start with an iPhone simulator. For your own device use your
  own team, bundle IDs and App Group. [Apple build guide](docs/xcode-cloud.md)
- **Windows:** install the .NET 10 SDK, then run
  `dotnet run --project windows/ToodleDo -c Release` on Windows.
  [Windows setup and shortcuts](windows/README.md)

On Apple devices, choose **Continue offline** or enter your server address
and owner token at first launch. To connect later, open **Profile → Sync server**.
On Windows, select **Connect**. The first sync uploads queued ordinary edits;
check the address before connecting. [Offline changes and conflicts](Apple/Store.md)

## Self-host with Docker

The following builds from source with Docker Compose. No GitHub package access
is required. Run from a **fresh checkout** in a POSIX shell:

```sh
git clone https://github.com/jaburges/Toodle-Do.git
cd Toodle-Do
(umask 077; set -C; printf 'TOODLE_TOKEN=%s\nTOODLE_TZ=UTC\n' "$(openssl rand -hex 32)" > .env)
docker compose up -d --build --wait
curl -fsS http://127.0.0.1:8765/health
```

Expect `{"status":"ok"}`. Save the generated `TOODLE_TOKEN` from `.env` in a
password manager. Keep it private and reuse it on restarts. Set `TOODLE_TZ`
to your IANA time zone and rerun Compose to apply changes. The SQLite database
lives in a named volume; **`docker compose down -v` deletes it**.

The server listens on the Docker host's loopback interface. For an iPhone or
another computer, use a [trusted HTTPS reverse proxy](docs/hosting.md#connecting-clients)
and enter a base URL such as `https://tasks.example.org` without `/v1` or `/mcp`.
`localhost` on a phone means the phone, not your server.

**Unraid:** the [Docker Manager template](unraid/README.md) tracks
`ghcr.io/jaburges/toodle-do:latest`. That prebuilt image is private. Without
package access, build locally using the [hosting guide](docs/hosting.md).
Back up the entire data directory before upgrading.

## Connect an agent

Try asking: *“Look at my errands and suggest a Saturday shopping checklist.
Don't change any existing deadlines.”*

1. On Apple devices, open **Profile → General settings → AI agents**. Create
   a separate token for each agent and save it when shown. **Read** can inspect
   all ordinary lists. **Suggest** can also submit proposals. **Write** allows
   direct edits; deletion and field-definition changes require extra grants.
2. Configure an MCP client that supports Streamable HTTP with
   `https://tasks.example.org/mcp` and `Authorization: Bearer <agent-token>`.
   **Never use the owner token for MCP.** Set `TOODLE_MCP_HOSTS` to the proxy
   hostname on the server. OAuth-only clients need an adapter.
3. Open **Review suggestions** in General settings. Inspect the operations,
   then approve or dismiss the proposal. Revoke an agent when you no longer use it.

An agent can store a calendar event ID, issue link or other provider reference
in a custom field. The reference itself does not sync the third-party service.
[MCP tools and permissions](backend/README.md#agents-suggestions-and-mcp) ·
[REST API and data model](docs/api.md)

## Home Assistant

- **Already running a server?** In HACS, add `https://github.com/jaburges/Toodle-Do`
  as a custom **Integration** repository. Install Toodle-Do, restart Home
  Assistant Core (2026.12+) and add the integration under **Devices & services**.
  Use a dedicated agent token. Selected lists become `todo` entities for
  dashboards, automations and Assist. List selection is not an access boundary.
- **Want Home Assistant OS to host the server?** Follow the
  [local app build instructions](docs/hosting.md#home-assistant-os-app), then
  install the integration. Use only one backend per workspace.

## Import Microsoft To Do

Preview a sample import with Python 3.11+ without signing in or writing data:

```sh
python3 -m migration preview migration/tests/fixtures/example.json
```

The [one-way importer](migration/README.md) reads Microsoft Graph using delegated
`Tasks.Read`. Review the dry run before applying it. Attachments remain in the
local archive. The importer never changes your Microsoft lists.

## Privacy and encryption

The server can read synced tasks. Agent roles apply across all ordinary lists.
On Apple devices, **Privacy & encryption** opens a separate, optional
[local vault](Apple/Vault.md) with hybrid post-quantum key protection.
It does not encrypt existing tasks or send private lists to sync, widgets,
Siri or Home Assistant. A [paired Mac agent](vault/README.md) can read a
separately authorized view. The vault is experimental and has not been
independently audited. Keep encrypted backups and the recovery code separately.

## License

[Apache License 2.0](LICENSE). You may use, modify and redistribute the
software under its terms. The license does not grant trademark rights.
