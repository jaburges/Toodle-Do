# Toodle-Do system integrations

## Shortcuts and Action Button

Open Toodle-Do once to load the ordinary workspace. In Shortcuts, search for
Toodle-Do. On a supported iPhone, open **Settings → Action Button → Shortcut**
and choose **Quick Add**. If the picker only shows your own shortcuts, make a
shortcut containing Quick Add, set Title to **Ask Each Time**, and select it.

- **Quick Add** prompts for a title. Choose a list in Shortcuts or use the
  configured default (`personal` initially; a remaining list if deleted).
- **My Day** returns open today and overdue tasks as entities. The spoken
  preview includes at most three titles.
- **Complete Task** and **Reschedule Task** accept an entity or prompt for one.
  Rescheduling sets a timed deadline instead of an all-day date. It does not
  move the planned day, start or alert time. Completion is idempotent.

These actions require local device authentication. They use `Store.shared`,
including its local outbox, and don't require a network round trip. Searches
match open task titles and real list names, not notes or private items. Treat
ordinary titles as visible to Apple's Shortcuts and Siri. Repeating successors
are created only by the server after sync.

## iPhone Home Screen

Add **Next up & My Day**. Small shows the first open My Day task, falling
back to the next open task. Medium shows the My Day count, up to three rows
and an Add button. Tap a title to edit it. The circle queues a completion;
**open Toodle-Do to apply it**, even offline. Until then the task is still open
and any scheduled reminder can still fire. WidgetKit controls refresh timing.

The widget sorts by priority first, then deadline. Only bounded previews
(task ID, truncated title, non-normal priority, deadline/time and daily counts)
for seven local days and queued IDs go to the App Group. These are atomic,
complete-protection files. While locked, the extension cannot read protected
files; widget content is marked privacy-sensitive and actions require local
authentication. If the preview expires, open the app to refresh it. The widget
has no API client, credentials, notes, or vault access.

## Alerts and linked copies

App notifications are opt-in per device. The next available slots, up to 64,
are used for open future `remindAt` values, not deadlines. Notifications use
generic text and stable identifiers. Rescheduling replaces the same request;
completion, deletion or disabling app alerts cancels it. Reopen the app to
refill the queue or pick up remote changes.

**Link to Apple Reminders** requires full Reminders permission to maintain a
one-way copy in the default writable list. Apple may sync that list with its
account. The copy contains the ordinary title, start/deadline, completion,
one future alert if set, and a link back. A due date without a start uses the
same start for EventKit. No notes or recurrence rules are exported. Changes in
Reminders don't edit Toodle-Do and may be overwritten. Unlinking or deleting
the source removes the identifiable copy. A new repeat occurrence has a new ID
and is not automatically linked.

Links are device-local. Linked tasks use Reminders as the sole local alert
owner even if app notifications are enabled. If access is revoked or an item
can't be found, no fallback alert or second copy is automatically created.
Restore access or check the destination list before unlinking and relinking.
Choose one device for alerts and linking; other devices, Apple account sync,
Reminders settings and any server webhooks are independent.

## App and project hooks

- Compile `Shared/` in both targets, `App/System/` only in the app and
  `Widget/` only in the iOS WidgetKit extension (`DayWidget` is `@main`).
  Enable `group.com.burgess.toodledo` on both iOS targets. Set the widget's
  Data Protection entitlement `com.apple.developer.default-data-protection`
  to `NSFileProtectionComplete` to protect cached widget presentations too.
- Set `NSRemindersFullAccessUsageDescription` on both apps and
  `com.apple.security.personal-information.calendars` for sandboxed macOS.
  No push entitlement is required for local alerts.
- Route `toodledo://task/<id>`, `toodledo://today` and `toodledo://add`
  in the app. On initial activation and each return to active, after a
  successful load, drain `WidgetSnapshot.consume()`. For each ID, find the
  current open task, set `done = true` and call `store.save`. Ignore deleted
  or already-complete tasks. On a failed local write, surface the error and
  retry `WidgetSnapshot.enqueue(id)` on iOS. The drain removes readable
  requests, so don't drain against a failed load.
- Store publishes on load and task changes. Republish with
  `WidgetSnapshot.publish(store.tasks)` on activation (including unlock or
  timezone changes) to refresh the seven-day window. macOS publication and
  consumption are no-ops.
- Call `await ReminderService.shared.reconcile(store.tasks)` at launch,
  activation, after task changes including sync and after preference changes.
  Only set `notificationsEnabled` after `requestNotifications()` grants
  permission. A preexisting notification delegate takes precedence; it should
  opt into foreground banners if desired. For optional tap routing use
  `notification.request.content.userInfo["taskID"]` and validate against the store.

## Device checks

1. Offline, run Quick Add, reschedule it, then complete it twice. Verify only
   one completion and the normal pending queue; reconnect and sync.
2. Check widget links, a queued completion before/after opening the app,
   duplicate taps, stale/deleted IDs and locked-device redaction on signed iOS.
3. On both platforms test permission denial, a future alert, changing its
   time, linking, editing, completing, unlinking and deleting a test task.
   Confirm only one local alert owner and no changes to unrelated reminders.
