# TestFlight for iPhone and Mac

Tagged releases (`v<version>`) archive the iPhone and Mac apps, sign them with
the team's distribution certificates through an App Store Connect API key and
upload them to App Store Connect: an `.ipa` for iOS and an installer-signed
`.pkg` for macOS. The GitHub Release with the direct-download zips is published
either way. Until the three secrets below exist, the TestFlight jobs archive
and check both apps but skip signing and uploading.

Toodle-Do is one **universal purchase** app: the iPhone app, its widget and the
Mac app share the bundle ID `com.burgess.toodledo` and one App Store Connect
record. Team `X25R9XDCN3` comes from `Apple/project.yml`.

## One-time setup

Do these as the Account Holder or an Admin of the Apple Developer Program team.
Nothing here is committed to the repository.

### 1. Agreements

In [App Store Connect](https://appstoreconnect.apple.com) → **Business**, accept
the current **Free Apps** agreement (the Apple Developer Program License
Agreement). Uploads fail while an agreement is pending.

### 2. Identifiers

In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list):

1. **App ID `com.burgess.toodledo`** (explicit, App IDs → App). Turn on
   **App Groups** and assign `group.com.burgess.toodledo`. If the App ID
   already exists, check that it is explicit, not a wildcard.
2. **App ID `com.burgess.toodledo.widgets`** for the iPhone widget, also with
   **App Groups** → `group.com.burgess.toodledo`.
3. **App Group `group.com.burgess.toodledo`** (Identifiers → App Groups), if
   it doesn't exist yet.
4. Under **Devices**, keep at least one iPhone registered. Automatic signing
   needs a device for the iOS development profile used while archiving. An
   iPhone that has run the app from Xcode is already registered. The Mac build
   does not register the CI runner.

Xcode creates the App Store provisioning profiles itself during each upload.

### 3. The app record (iOS and macOS)

App Store Connect → **Apps** → **+** → **New App**:

- **Platforms:** tick **iOS** and **macOS**. This makes it a universal purchase.
- **Name:** Toodle-Do (or an available variant); **Primary language**.
- **Bundle ID:** `com.burgess.toodledo`.
- **SKU:** any internal value, for example `toodle-do`.
- **User Access:** Full Access.

If a record already exists for iOS only, open it and add **macOS** with the
**+** next to the platform list on the left (Add Platform) instead of creating
a second app.

### 4. API key

App Store Connect → **Users and Access** → **Integrations** → **App Store
Connect API** → **Team Keys** → **+**:

- **Name:** `GitHub Actions Toodle-Do`
- **Access:** **Admin**. Xcode needs it to create cloud-managed Apple
  Distribution and Mac Installer Distribution certificates and App Store
  profiles. App Manager or Developer keys can upload but cannot sign on a fresh runner.

Download the `.p8` file (it can be downloaded only once) and note the **Key ID**
and the **Issuer ID** shown above the keys list.

### 5. GitHub secrets

In GitHub → the repository → **Settings** → **Secrets and variables** →
**Actions** → **New repository secret**:

| Secret | Value |
| --- | --- |
| `APP_STORE_CONNECT_KEY_ID` | Key ID, for example `ABC123DEFG` |
| `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID (a UUID) |
| `APP_STORE_CONNECT_PRIVATE_KEY` | Entire contents of `AuthKey_<KeyID>.p8`, including the `BEGIN`/`END PRIVATE KEY` lines |

Delete the downloaded `.p8` from your computer afterwards, or keep it in a
password manager. Revoking the key in App Store Connect stops all uploads.

### 6. TestFlight testers

In the app record → **TestFlight**:

1. **Internal Testing → +** to create a group (for example `Family`), add team
   members, and enable **Automatic Distribution** so new builds reach them.
   Internal groups can include both iOS and macOS builds.
2. Testers install **TestFlight** from the App Store on iPhone and on Mac.
3. For people outside the team, use **External Testing**. Fill in **Test
   Information** (description, feedback email) first; the first build of each
   version goes through Beta App Review.

## Each release

1. Merge the version change and push the tag as described in
   [CONTRIBUTING.md](../CONTRIBUTING.md#releasing). The tag must include the
   TestFlight jobs, so the first TestFlight builds arrive with the first release
   tagged after this setup.
2. The **TestFlight iOS** and **TestFlight macOS** jobs upload builds named
   `<version> (<run>.<attempt>)`, for example `26.12.2 (57.1)`. The build number
   comes from the GitHub run number, so it increases on every upload, including
   re-runs; App Store Connect rejects a build number it has seen before.
3. Processing takes a few minutes to an hour. Builds then show **Missing
   Compliance**: answer the export compliance questions for each build under
   **TestFlight → Builds**. The private vault uses encryption, so do not mark
   the app exempt without reviewing it. Once reviewed, adding
   `ITSAppUsesNonExemptEncryption` (and, if required, the compliance code) to
   the app's Info.plist settings in `Apple/project.yml` skips the question.

## What the build includes for review

- The Mac app is sandboxed (`com.apple.security.app-sandbox`) with only
  outgoing network, user-selected files and calendars/reminders
  (`Apple/Config/Mac.entitlements`), hardened runtime, a 1024-pixel icon and
  the Productivity category. CI fails if a Mac archive lacks the sandbox or
  carries the debug `get-task-allow` entitlement.
- The iPhone app and widget share the App Group in `Apple/Config/Phone.entitlements`
  and `Apple/Config/Widget.entitlements`; the widget has Complete data protection.
- Both include `PrivacyInfo.xcprivacy` and usage descriptions for Reminders,
  Face ID and local network access.
- Team-signed builds keep the owner token and Cloudflare Access secret in the
  data protection keychain.

## Troubleshooting

- **"No signing certificate" or "Cloud signing permission error":** the API key
  is not an Admin key, or the Free Apps agreement is pending.
- **"No profiles for 'com.burgess.toodledo' were found" (iOS):** register an
  iPhone under Devices, or check the App ID and App Group above.
- **"The bundle version must be higher than the previously uploaded version":**
  the workflow was renamed or recreated, which restarts GitHub's run number.
  Upload once from Xcode with a higher build number, or change the prefix in
  `scripts/version.py build`.
- **No macOS build in TestFlight:** check that the app record lists macOS
  (step 3).
