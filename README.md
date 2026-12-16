# Toodle-Do

Toodle-Do is a personal task manager for iPhone, Mac and Windows. Work offline,
or run your own server to sync devices and let AI agents help with your lists.
Give an agent permission to **suggest** changes and you can review the exact
edits before anything changes.

[Run with Docker](#self-host-with-docker) · [Download the apps](#download-the-apps) ·
[Run the app](#run-the-app) ·
[Connect an agent](#connect-an-agent) · [Home Assistant](#home-assistant) ·
[Import Microsoft To Do](#import-microsoft-to-do)

![iPhone showing Today, agent proposals, a packing checklist and starred tasks at night, using sample data](docs/daybreak.png)

## Self-host with Docker

Pull the public server image for Linux AMD64 or ARM64. No GitHub login or build required.

```sh
docker pull ghcr.io/jaburges/toodle-do:latest
```

**First install:** in a private folder on the Docker host, run this once
using a POSIX shell with OpenSSL:

```sh
(umask 077; set -C; printf 'TOODLE_TOKEN=%s\n' "$(openssl rand -hex 32)" > toodle.env) &&
docker run -d --name toodle-do --restart unless-stopped \
  --env-file toodle.env -v toodle-data:/data \
  -p 127.0.0.1:8765:8765 --cap-drop ALL --security-opt no-new-privileges \
  ghcr.io/jaburges/toodle-do:latest
```

Check [server health](http://127.0.0.1:8765/health) on the host for `{"status":"ok"}`.
Save the owner token from `toodle.env` privately. Reuse that file and the
`toodle-data` volume on updates. For another device, [set up HTTPS](docs/hosting.md#connecting-clients).

[Docker updates](https://github.com/jaburges/Toodle-Do/wiki/Server-care#update) ·
[Docker Compose](docs/hosting.md#docker-compose) · [Unraid](unraid/README.md) ·
[Home Assistant](#home-assistant) · [Hostinger VPS](https://github.com/jaburges/Toodle-Do/wiki/Docker-and-Hostinger)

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

## Download the apps

Each [release](https://github.com/jaburges/Toodle-Do/releases) has ready-made
builds, also listed on the project website's Downloads section. Versions follow
the calendar: `26.12.1` is the first release of December 2026. The builds are
not signed by Apple or Microsoft yet, so each system asks once before opening them.
Check files against the release's `SHA256SUMS.txt`.

- **Mac (macOS 26+):** download `Toodle-Do-<version>-macOS.zip`, unzip it and
  move **Toodle-Do** to Applications. Open it once; macOS says it can't verify
  the app, so choose **Done**. Then open **System Settings → Privacy & Security**,
  choose **Open Anyway** next to the Toodle-Do message and confirm. Mac builds
  are ad hoc signed, so they keep the owner token and Access secret in the login
  keychain instead of the data protection keychain.
- **Windows 10/11:** download `Toodle-Do-<version>-Windows-x64.zip`
  (`-arm64` for Windows on Arm), right-click it → **Extract All** to a folder you
  keep, such as `%LOCALAPPDATA%\Programs\Toodle-Do`, and run `ToodleDo.exe`. The
  .NET runtime is included. If SmartScreen shows "Windows protected your PC",
  choose **More info → Run anyway**. Keep the folder in place so reminder
  notifications can reopen the app; replace its contents to update.
- **iPhone (iOS 26+):** Apple doesn't allow installing a downloaded app directly.
  `Toodle-Do-<version>-iOS-unsigned.ipa` can be sideloaded with
  [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io), which
  sign it with your own Apple Account (free accounts must refresh every 7 days).
  You can also build it yourself, below. Tagged releases are also uploaded to
  TestFlight for iPhone and Mac once the maintainer's App Store Connect setup is done.

## Run the app

The native apps are also distributed as source. There is no hosted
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

If the server sits behind Cloudflare Access, also enter the Access service
token's **Client ID** and **Client Secret**; leave them blank otherwise.
[Cloudflare Access setup](docs/hosting.md#behind-cloudflare-access)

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
  [add-on installation instructions](docs/hosting.md#home-assistant-os-app), then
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

## Contributing and releases

App versions use `YY.MM.N` calendar numbers kept in [`VERSION`](VERSION).
See [CONTRIBUTING.md](CONTRIBUTING.md) for the versioning scheme, CI and how a
`v<version>` tag publishes a release.

## License

[Apache License 2.0](LICENSE). You may use, modify and redistribute the
software under its terms. The license does not grant trademark rights.
