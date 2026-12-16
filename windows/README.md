# Toodle-Do for Windows

Native WPF application on .NET 10, with Windows Fluent controls, Daybreak artwork and
scheduled Windows notifications. WPF lets the XAML and Windows executable be
cross-compiled from macOS. The UI itself requires Windows; there is no web view.

## Download

Release builds (`Toodle-Do-<version>-Windows-x64.zip` and `-arm64.zip`) are
self-contained and unsigned; see [Download the apps](../README.md#download-the-apps).

## Build and run

From `windows/`, with a .NET 10 SDK and access to NuGet for the first restore:

```powershell
dotnet build ToodleDo.slnx -c Release
dotnet run --project ToodleDo -c Release
```

Run on Windows 11 as a normal user, not elevated. The project targets Windows
10.0.19041 or later. In Visual Studio, use the .NET Desktop workload and choose
`ToodleDo` as the startup project.

To cross-build from macOS or produce a framework-dependent Windows folder:

```sh
dotnet publish ToodleDo -c Release -r win-x64 --no-self-contained -o .local/win-x64
```

Copy that **whole directory** to a stable local folder on Windows with the
.NET 10 Desktop Runtime installed. Start `ToodleDo.exe`. For native ARM64 use
`win-arm64` instead. Use `--self-contained true` instead of `--no-self-contained`
to bundle the runtime. This is an unpackaged, unsigned executable, not an installer.
Keep its path stable for notification activation.

## First use

1. Work offline immediately, or select **Connect** (also bottom-left avatar →
   General settings). Enter the server root, e.g. `https://tasks.example.org` or
   `http://localhost:8765` without `/v1`, and the server's owner token. HTTP is
   accepted only on loopback; redirects are disabled. Saving connects and sends
   any queued edits. Check the address first: a workspace is bound to one server.
   If the server is behind Cloudflare Access, also enter the service token's
   Access Client ID and Client Secret; every request then sends
   `CF-Access-Client-Id` and `CF-Access-Client-Secret`. Leave both blank
   otherwise. Clearing the Client ID stops sending them.
2. Ctrl+N focuses quick entry. Enter a title and press Enter; a blank Add task
   opens the full editor. Capture from a real list targets that list. My Day
   selects today's date; Important stars the task. Planned opens scheduling.
   The other views use your default list. My Day also shows outstanding overdue
   tasks without changing their selected day. Ctrl+F searches across lists.
3. Open a title for the editor. Move tasks between lists, choose Low, Normal,
   High or Urgent independently of the star, and add steps, notes, tags and
   categories. Pick a local all-day deadline **or** enter a timed deadline.
   Start and reminder are independent. Times use local `yyyy-MM-dd HH:mm[:ss]`.
   New skipped/ambiguous DST times are rejected. Instants travel as UTC seconds;
   the optional IANA zone controls server-side recurrence. The next occurrence
   arrives from the server after completion syncs, not from a second client timer.
4. Use the gear beside a named list to set color and icon. Automatic follows
   the name. Symbol identifiers sync as SF names; Windows shows Segoe equivalents
   with a folder fallback. Only empty lists can be deleted. Avatar → Custom fields
   manages reusable types. Dates use `YYYY-MM-DD`, numbers use a decimal point,
   and URLs require HTTP(S). Connected records store multiple sets of string IDs
   and optional URLs; linking never signs in to or changes another service.
5. Avatar → Notifications enables reminders on this PC. Leave title previews
   off for generic alerts. Choose one alerting device to avoid duplicate delivery.
   Windows schedules the next 64 future reminders, reconciled on edits, launch
   and refresh. Done and Snooze (10 minutes from activation) use the same offline
   queue as the editor. Windows can deliver already scheduled alerts while the
   app is closed; it cannot learn about remote changes until the next sync.

## Storage, sync and recovery

- `%LOCALAPPDATA%\Toodle-Do\workspace.dat` stores the cached lists, tasks,
  definitions, outbox, profile and credentials (owner token and optional
  Cloudflare Access service token). Each save uses current-user DPAPI,
  flushes an encrypted temporary file and replaces the previous file. One
  process holds the workspace lock. The profile photo is re-encoded as PNG.
  Local protection is not end-to-end encryption or protection from other
  programs running as the same Windows user. Windows separately manages notifications.
- Disconnect removes the stored tokens but retains local data, reminders and edits.
  To rotate the token enter a new one. To change servers, first sync all pending
  edits, turn off reminders, disconnect, close the app and move the entire local
  workspace folder to a safe backup location. Start again with a fresh workspace.
  Do not remove a workspace with unsent edits; DPAPI backups need the same user keys.
- Sync runs on launch, shortly after edits, every minute while open, or with F5.
  The client sends ordered changes with stable idempotency keys, partial PATCHes
  and unquoted `If-Match` revisions, then fetches the three collections per
  [the v1 protocol](../docs/api.md). A local edit arriving during a pull prevents
  snapshot replacement. The store uses full snapshots, intended for personal data.
- A stale write pauses sync. **Resolve** shows both records. **Use server**
  discards all queued edits for this record only. **Keep mine** reapplies edited
  properties against the displayed server revision, including whole changed
  arrays/maps or an intentional deletion. A remotely deleted task can be
  restored as a new ID. A second intervening change prompts again. Validation
  and missing dependency errors can also pause sync. Retrying unchanged invalid
  data will not fix it: copy any needed values before discarding a rejected edit
  and re-enter it against a valid list/definition. There is no automatic merge
  of independently edited entries within the same array or map.

## Tests

The dependency-free `Tests` executable exits nonzero on failed assertions:

```sh
dotnet run --project Tests
```

Optional integration run from `windows/` (macOS/Linux shell, `uv` and Python
3.12–3.14). Uses the repository's locked backend dependencies, a random
loopback port and test token, a disposable SQLite file and no scheduler or
webhook. Never points at a configured user server.

```sh
UV_PROJECT_ENVIRONMENT="$PWD/.local/venv" uv sync --frozen --project ../backend --no-dev
.local/venv/bin/python -B Tests/loopback.py
```

This also runs the local checks and exercises two clients, idempotent replay,
partial patches, explicit null, stale versions, restoration and guarded deletes.
On Windows use the same Python script with a Python environment containing the
backend dependencies.

Windows-only acceptance checks still required: launch and restart with an
offline edit, verify DPAPI readback and sync after reconnect, try Narrator,
keyboard focus, dark/high-contrast themes and display scaling, and schedule an
alert a few minutes ahead. Check delivery with the app closed, activation,
Snooze, Done, edits and cancellation. The portable tests verify reminder
planning/actions, not delivery by the OS. Profile and settings are device-local.
No weather service, agent administration, attachments, import or encrypted-list
protocol is included in this client.
