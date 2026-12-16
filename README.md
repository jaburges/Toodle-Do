# Toodle-Do

A self-hosted, single-owner task manager. Capture tasks offline on iPhone, Mac
or Windows. Connect to your own server for sync, recurring tasks and controlled
access by AI agents. This is a development build, not a published release.

## Start with the app

- **iPhone and Mac:** open `Apple/ToodleDo.xcodeproj` and run the shared
  **Toodle-Do iOS** or **Toodle-Do macOS** scheme. Requires OS 26+. See
  [local testing, Apple signing and deferred Xcode Cloud setup](docs/xcode-cloud.md).
- **Windows:** [build and run the native WPF app](windows/README.md) on
  Windows with .NET 10. The desktop UI and notifications require Windows.
- **Microsoft To Do:** [preview a one-way import](migration/README.md).
  Capture uses delegated Graph read access. Review the local archive and dry run
  before applying; attachments stay in the archive.

Today shows tasks chosen for the day, due today, or still overdue. Priority
is independent of the Important star. Tap a list title for all lists and
settings. On iPhone, swipe the scenery to change lists or swipe a row to act
on just that task. Set the five navigation slots and swipe directions under
the avatar → General settings. The landscape follows local time;
[city-based weather](Apple/Weather.md) is optional.

## Add a server

1. Generate a random private owner token, at least 32 visible ASCII characters,
   and save it in a password manager. Export it as `TOODLE_TOKEN`. Set
   `TOODLE_TZ` to your IANA time zone. Run `docker compose up -d --build --wait`
   in this directory. Check `http://127.0.0.1:8765/health`. The volume stores
   the database; don't remove it when updating.
2. Use a trusted HTTPS reverse proxy for other devices. A phone's localhost is
   not your Docker host. See [Compose, Unraid, Home Assistant app and HACS
   integration](docs/hosting.md) for setup, backups and source-build options.
   [Install on Unraid](unraid/README.md) with the private multi-platform
   image `ghcr.io/jaburges/toodle-do:latest` and update from the Docker tab.
3. On Apple platforms select **avatar → General settings → Sync server** and
   enter the base URL without `/v1` and your owner token. First sync uploads
   queued ordinary edits. Review [offline storage and conflicts](Apple/Store.md).
4. In **General settings → AI agents**, issue a separate revocable credential
   for each agent. Start with Read or Suggest and review proposals before
   granting Write, delete or custom field privileges. Point a Streamable HTTP
   MCP client at `/mcp` with that agent's bearer token, **never the owner token**.
   Set `TOODLE_MCP_HOSTS` for your proxy. Clients requiring OAuth discovery
   need an adapter. See [agent setup and tools](backend/README.md) and
   [API and data contract](docs/api.md). Provider IDs and custom fields are
   references; they do not themselves sync Outlook, Google, Monday or GitHub.

## Reminders and private lists

Use [Shortcuts, Siri, the Action Button, widgets, local alerts and linked
Apple Reminders](Apple/System.md) on Apple devices. Widget completion is
queued until the app becomes active. For proactive alerts while clients are
closed, the server can send due, overdue, reminder and daily events to an
opt-in trusted HTTPS webhook. Use that scheduler to wake a persistent agent
or Home Assistant instead of relying on a chat session staying open. Configure
quiet hours, deduplicate by event ID and choose one delivery channel to avoid
duplicate alerts. No webhook is enabled by default; there is no APNs service.

Ordinary tasks are readable by the server. **Privacy & encryption** creates
a separate, opt-in [local Apple vault](Apple/Vault.md) with hybrid post-quantum
key wrapping. Save the recovery code and encrypted backups separately. It
does not convert ordinary tasks, sync encrypted data to the server or expose
them to Siri, widgets or ordinary agents. A [paired Mac bridge](vault/README.md)
can read an authorized projection with its own key. This is experimental and
has not been independently audited. Do not rely on it as your only copy.

Multi-user sharing and signed releases are deferred. The backend publishes
through GitHub Actions independently of Apple builds.
