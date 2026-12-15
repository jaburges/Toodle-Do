# Private lists on Apple platforms

Present `.sheet(isPresented: $showPrivacy) { VaultView() }` from **Privacy &
encryption**. `VaultView` owns its `NavigationStack`. It needs no `Store`, token,
App Group or environment object. Compile `App/Private/` with `Shared/Models.swift`
and link the local `ToodleVault` product in the iOS/macOS apps only (26+, Swift 5
app mode). Do not add it to the widget. The iOS app needs an
`NSFaceIDUsageDescription`, e.g. “Use Face ID to unlock private lists and backups.”
Verify the signed apps' Data Protection Keychain access and user-selected file
read/write access for sandboxed Mac imports/exports.

## User flow and boundaries

- Device owner authentication uses `LAContext.deviceOwnerAuthentication`
  (biometric or system passcode/password). Authentication opens the sheet;
  it does **not** create a vault. Creation requires an explicit choice, saving
  the full recovery code offline, hiding it, entering its final eight non-padding
  characters and acknowledging safe storage. This checks a suffix, not proof
  of a complete backup. Copying the code can expose it via clipboard history.
- The working snapshot is `Application Support/ToodlePrivate/owner.vault` in
  the app's own container, not the widget group. The private directory requests
  exclusion from OS backups. The key uses the app's non-synchronizing, unlocked,
  device-only Keychain service `com.burgess.toodledo.private.v1`. Setup uses
  temporary encrypted files and in-memory keys until confirmation. No device
  key, recovery material or plaintext is exported by the backup command.
- `VaultFiles` is an actor. Each encrypted payload is `PrivateList` schema 1
  with opaque ID, name and `tasks: [Toodle]` encoded using ISO 8601 instants.
  Only the shared value type is reused. Tasks support title, notes, priority,
  timed start/due, completion, editing and deletion. Dates schedule nothing.
  There is no ordinary database, REST, MCP server, widget, notification,
  external reminder, Siri, weather, search-index or automation integration.
  Existing ordinary records and backups are not converted or erased.
- Inactive scenes conceal content. Backgrounding, dismissal, manual lock and
  Mac scene deactivation discard the workspace, including unsaved edits.
  Accepted disk operations may finish. This is an app UI gate, not a
  per-key biometric ACL, screenshot protection, a guarantee of secure memory
  erasure, or protection from an untrusted keyboard, compromised device or
  already-authorized independent bridge.

## Back up and restore

Export the encrypted file after changes. Save the recovery code separately.
Only content is confidential: recipient information, IDs, roles, counts, sizes
and revision metadata can remain visible. Use a trusted current backup. There
is no rollback detection or automatic encrypted sync.

On a device without an existing vault, choose **Restore encrypted backup**,
enter the original recovery code and select a regular file (up to 128 MiB).
The app restores to a staging location, immediately resets trust and validates
the list schema. Save and confirm the **new** code, then export a new backup.
The resulting copy is independent, with new keys and no prior agents or
other owners. The source file, old credentials, old copies and their access
are not revoked. Existing vaults are not overwritten, merged or reset by the
sheet. There is no UI for multi-owner enrollment, in-place repair, lost-device
revocation or recovery-code replacement. Losing both the key and the code
means losing access. This implementation loads all lists in memory and is for
small local task collections, not large file archives.

## Optional Mac bridge

Use **Local agent access** to locate the authoritative vault path. Follow
[`../vault/README.md`](../vault/README.md) to build the standalone CLI and
run `pair` on this trusted Mac. The launcher needs permission to access the
active snapshot and its `.lock` sidecar. Do not use a backup as the live
bridge source. Keep the `.launch` capability and login Keychain independent
from both the app Keychain and server tokens.

1. Obtain the full 64-character confirmation from the trusted terminal before
   returning to the app. Switching apps locks the sheet.
2. Authenticate again, choose the **public pairing JSON**, verify the local
   identity, enter the independent terminal fingerprint and explicitly consent
   to all current and future lists. Only then grant read access. Never import
   the launch file or give its contents, local shell access or keys to a model.
3. Configure that agent's own stdio `serve` process. The trusted recipient
   receives list-key wraps; its tools expose only list IDs, task IDs, titles
   and completion. A hosted model can retain returned plaintext.
4. Suspend or revoke **locally**. Both rotate list keys and deny new requests;
   revoke removes the identity. To resume, revoke and re-pair with a fresh key.
   Stop the process and run `forget` on the old launch file. Existing responses,
   old snapshots and previously received plaintext cannot be recalled.

The sheet does not run the CLI, create credentials on an agent's behalf or
mirror REST roles. Server grants and revocations have no bearing on this
bridge. Locking or quitting the app does not disable its independent access.

## Verification

Type-check `Shared/Models.swift` and `App/Private/*.swift` together with
`swiftc -swift-version 5 -warnings-as-errors -typecheck` against matching
`ToodleVault` modules for `arm64-apple-macos26.0` and `arm64-apple-ios26.0`.
The actor accepts an injected `VaultKeyStore` and directory for isolated
tests. Before release, exercise real authentication, lock/background transitions,
Mac open/save panels, sandbox and Keychain access, backup recovery on a second
device, and revocation against a live CLI. Never use production data for tests.
