# ToodleVault

Opt-in, offline, single-owner private lists for iOS and macOS 26+. This directory
is a local Swift 6.2 package, **not** an endpoint or extension of `/v1` or `/mcp`.
The ordinary server never participates. There is no implicit vault creation,
network client, background sync, key upload, or plaintext fallback.

## Add to the Apple app

In Xcode add `vault/` as a local package and link only **ToodleVault** to the
app. For SwiftPM use `.package(path: "../vault")` (adjust the relative path)
and `.product(name: "ToodleVault", package: "vault")` as a target dependency.
Use a signed app with working Data Protection Keychain access. The default
`KeychainVaultStore()` uses non-synchronizing `WhenUnlockedThisDeviceOnly`
generic passwords. A locked or unavailable Keychain is an error; never substitute
a plaintext store or auto-create a replacement vault. Calls are synchronous;
run file and cryptographic work off the UI thread.

```swift
import Foundation
import ToodleVault

// Inside a throwing function, after the owner explicitly chooses private storage:
let directory = URL.applicationSupportDirectory.appendingPathComponent("PrivateLists")
try FileManager.default.createDirectory(
    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
)
let url = directory.appendingPathComponent("owner.vault")
let (vault, recoveryCode) = try PrivateVault.create(at: url)
// Show recoveryCode once in protected UI. Require verified offline safekeeping
// before importing data. Never log it, store it beside the vault or send it to MCP.
let listID = UUID().uuidString  // stable opaque ID; do not put the title here
let payload = Data(#"{"name":"Trip","tasks":[{"id":"t1","title":"Pack","done":false}]}"#.utf8)
try vault.seal(payload, listID: listID)

// On a later launch:
let existing = try PrivateVault(at: url)
let ids = try existing.listIDs()
let revision = try existing.revision()  // capture BEFORE reading for an edit
let bytes = try existing.open(listID: listID)
// Replace bytes with the edited encoded list; .conflict requires reread/merge.
try existing.seal(bytes, listID: listID, expectedRevision: revision)
// To explicitly delete a private list: try existing.remove(listID: listID)
```

`seal` replaces a whole list, accepting arbitrary `Data`. Include **all** private
metadata, list name/appearance, task titles, dates, notes, tags, links, custom
values and actual attachment bytes in that data. For example, `JSONEncoder`
encodes `Data` as base64. A file path does not encrypt the referenced file.
IDs accept `[A-Za-z0-9_-]{1,100}`. For the optional bridge, supply a JSON
object containing `tasks: [{id: String, title: String, done: Bool}]`. Extra
fields are ignored by that projection. Binary or incompatible payloads remain
openable by the owner but cannot be returned by `private_tasks`.

Keep private items out of normal persistence, sync queues, `/v1`, server MCP,
Home Assistant, notification previews, widgets, Spotlight, Siri, reminders,
telemetry and crash logs. Authenticate before showing decrypted data; discard
it on lock/background. Before conversion, explain retained metadata and prior
copies. Verify recovery and read-back before removing old plaintext deliberately.
Conversion cannot recall previous backups, exports or remote copies.

## Backup, recovery and trusted devices

Back up the complete `.vault` file after changes, separately from the `TD1…`
recovery code. The `.lock` sidecar has no vault data. For restoration, copy a
known-current backup into a fresh device's protected directory first:

```swift
// restoredURL is a writable COPY of the latest encrypted snapshot.
let restored = try PrivateVault.recover(at: restoredURL, recoveryCode: offlineCode)
let restoredBytes = try restored.open(listID: listID)
```

Recovery adds a new owner key, rewrites the snapshot and retains existing grants.
It is for a **fresh** Keychain slot. If the old device or recovery code was lost,
immediately use `resetTrust()` below before making further edits or distributing
the snapshot. If no owner key and no recovery code remain, there is no reset
that recovers the data.

Enrollment without the recovery code:

```swift
// New device: obtain a trusted copy of the snapshot first.
let request = try PrivateVault.prepareDevice(at: copiedURL)
let publicRequest = try JSONEncoder().encode(request)
// Show request.confirmation on this device; transfer only publicRequest.

// Existing owner: compare the full confirmation via an independent trusted channel.
let incoming = try JSONDecoder().decode(PairingRequest.self, from: publicRequest)
guard incoming.confirmation == independentlyVerifiedFingerprint else { throw VaultError.denied }
try vault.enrollDevice(incoming)

// Copy the UPDATED snapshot back to the new device at copiedURL, then:
let enrolled = try PrivateVault(at: copiedURL)
```

Keep the public request until enrollment completes. Device enrollment grants
**full owner authority**, including signing and grants. List device fingerprints
with `try vault.devices()` and identify the current one with `vault.deviceFingerprint`.
To revoke a lost device, use `let (newVault, newCode) = try vault.resetTrust()`.
This re-encrypts everything in place with a new signing identity, device, recovery
code and list keys. It invalidates **all** previous devices and agents on the new
snapshot. Save the replacement code, use the returned handle, retire the old
snapshot and explicitly re-pair trusted peers. There is no selective owner removal.

## Optional local MCP bridge (macOS only)

One trusted host process per agent. Use a secure, owner-only directory on the
same Mac as the authoritative snapshot. The bridge must be able to read that
file and open its `.lock` sidecar. Stop if that access is unavailable. Do not
run it against an exported copy that could miss revocations. Use a stable
signed binary for normal operation; the CLI uses a separate, non-synchronizing
macOS login Keychain service, which may prompt for access after rebuilds.

```sh
cd vault
swift build -c release --product toodle-vault-mcp
BRIDGE="$(swift build -c release --show-bin-path)/toodle-vault-mcp"
# VAULT is the absolute snapshot path. LOCAL is an existing 0700 private directory.
umask 077
"$BRIDGE" pair "$VAULT" planner "$LOCAL/planner.launch" > "$LOCAL/planner.public.json"
```

`pair` generates an independent X-Wing identity and prints a **public** request
to stdout plus a confirmation fingerprint to stderr. It grants nothing by
itself. Each `*.launch` file is an exclusive 0600 secret capability protecting
that agent's private Keychain entry. Do not commit, sync, back it up beside the
vault, display or pass its contents as arguments. Configure the trusted MCP
launcher with paths only; the model should have **no filesystem, shell or
Keychain access** to the launcher or vault. Same-user processes are not
isolated by 0600: use separate OS isolation for untrusted clients. This is
local capability authentication, not remote OAuth or a server bearer token.

```swift
// On the owner device: explicitly enable private access AFTER verifying identity.
let pairing = try JSONDecoder().decode(PairingRequest.self, from: Data(contentsOf: publicRequestURL))
guard pairing.agentID == "planner", pairing.confirmation == fingerprintFromTrustedTerminal
else { throw VaultError.denied }
try vault.grantAgent(pairing, role: .read)
let roles = try vault.agents()
// On a later permission change:
try vault.setRole(.off, for: "planner") // suspend, remove wraps and rotate keys
try vault.revokeAgent("planner")       // remove grant; re-pair to grant again
```

While enabled, point the MCP client's stdio `command` at the absolute binary
path, and `args` at `["serve", "/absolute/owner.vault", "/absolute/planner.launch"]`.
No keys or tokens go in prompts, MCP arguments or the sync service. Never combine
multiple agents behind one stdio connection. After revoking on the owner, stop
the client's process and run `"$BRIDGE" forget "$LOCAL/planner.launch"` to
delete the encrypted Keychain entry and launch file. `forget` alone does not
rotate list keys; always revoke on the owner first.

- The bridge checks the pinned snapshot path, signature, identity, public key
  and **local account-wide role** on every message, including initialization
  and tool discovery. There is no server lookup: changes to `/v1/agents` alone
  do **not** propagate. The host app must mirror role and revocation decisions
  to this local policy or keep the bridge disabled.
- Missing, off, mismatched, revoked or unreadable grants close stdio on the
  next request. No plaintext or content keys are intentionally cached across
  requests. Revocation re-encrypts every current list and removes that
  recipient's wraps; all future saves use fresh keys. Already-authorized
  responses in flight and prior copies cannot be recalled.
- `read`, `suggest` and `write` are all capped at **read only** in this bridge.
  `private_lists` returns IDs; `private_tasks` requires `listID` and returns
  only `id`, `title`, `done`. Both accept a zero-based `offset`, 50 items per
  page. No arbitrary decryption, mutation, suggestions, attachments or admin
  tools. Access applies to all current and future private lists. A hosted
  model may retain plaintext it receives; use a local model to keep it local.

## Cryptography and limits

CryptoKit generates independent random AES-256-GCM content keys and nonces.
Per-recipient wraps use Apple's native
`HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256` (hybrid
ML-KEM-768 + X25519); no custom KEM or downgrade. Contexts bind format,
vault signing fingerprint, list and recipient. Since HPKE base mode alone
does not authenticate the sender, Ed25519 signs the exact manifest bytes.
Only owner devices and the recovery recipient can unwrap the signing key.
The recovery code includes the verifier pin and CryptoKit recovery private
representation. Signatures are **classical**, not post-quantum. The application
protocol is not independently audited or claimed to be certified.

The signed snapshot is authenticated, **not entirely opaque**: count, list
IDs, public recipient keys/fingerprints, agent IDs and roles, revision, sizes
and filesystem timestamps are visible. Local locking and atomic replacement
coordinate cooperating processes; they are not a distributed sync protocol.
Old valid signed snapshots can be replayed. Maintain one trusted authoritative
copy; do not merge or overwrite divergent offline edits blindly. Never restore
an old policy over a live bridge. No anti-rollback service, selective device
revocation, Windows interoperability, secure memory erasure, streaming large
files or unattended remote bridge are provided. Rotation rewrites the full
snapshot and scales with list size and recipient count.

## Local verification

From the repository root:

```sh
swift test --package-path vault
swift build --package-path vault -c release --product toodle-vault-mcp
xcrun --sdk iphoneos swiftc -typecheck -swift-version 6 -target arm64-apple-ios26.0 \
  vault/Sources/ToodleVault/*.swift -package-name ToodleVault
```

Tests generate disposable keys, inject an in-memory store and create snapshots
under `vault/.build/`. They exercise real CryptoKit and the stdio loop via pipes,
not a real Keychain, external MCP client or physical iPhone. Verify signing,
Keychain behavior, app sandbox access and recovery on intended devices before
using real data.
