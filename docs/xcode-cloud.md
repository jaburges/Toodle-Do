# Toodle-Do: Apple signing and Xcode Cloud

**Development policy: local builds only.** No Xcode Cloud minutes are needed to work
on this branch. Do not accept a suggested workflow or click Start Build during
development. There is no build-on-push script in this tree. Cloud workflows are
managed in Apple’s service; a workflow created outside this repo can still run.

## Run now without the cloud

Open `Apple/ToodleDo.xcodeproj` from this checkout. Select **Toodle-Do iOS**
and an iPhone simulator, or **Toodle-Do macOS** and My Mac. Run with ⌘R.
Use a recent Xcode with Swift 6.2 or newer and SDKs for iOS and macOS 26+
(local development used Xcode 27.2). Both apps require OS 26 or later. The
vault library is a relative Swift package at `vault/`; check out the whole repo.
The project and shared schemes are generated files that belong in Git. After
changing `Apple/project.yml` or adding sources, regenerate in `Apple/` using
`xcodegen generate` (tested with 2.45.3). Xcode Cloud need not install XcodeGen.

From the repo root, these are local commands:

```sh
xcodebuild -project Apple/ToodleDo.xcodeproj -scheme 'Toodle-Do macOS' \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=- test
xcodebuild -project Apple/ToodleDo.xcodeproj -scheme 'Toodle-Do iOS' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5' \
  -parallel-testing-enabled NO test
```

Substitute an installed simulator. The UI tests use a Debug-only isolated workspace.
An unsigned binary or ad hoc signature does not prove team signing, Keychain,
App Group, widget, Action Button or system permission behavior. Test those locally
on a signed device and Mac using [the device checklist](../Apple/System.md).

### Optional server and Face ID regression test

Use a **disposable iPhone simulator and test backend**. The test exercises
real Keychain writes and the simulator's system authentication prompt. Never
use a production owner token; test recordings and logs are not private storage.

1. On a fresh simulator, choose **Features → Face ID → Enrolled**. Start a
   disposable backend on `127.0.0.1:18765` using a generated test owner token.
2. Run the iOS `xcodebuild` command above with the simulator as the destination
   and `TEST_RUNNER_TOODLE_UI_TEST_TOKEN` set to that test token in the shell.
   Without this variable the live test skips; the offline tests still run.
3. At the Face ID prompt choose **Features → Face ID → Matching Face**.
   The test must open the vault, lock it again, return to Sync server and
   disconnect. It does not create a vault or submit any tasks.

## What the account owner needs to do

These steps do not require giving an agent an Apple password, signing key,
certificate, recovery code, or GitHub token.

1. **Signing can be done locally before cloud onboarding.** Sign in to Xcode
   with the Apple Developer Program team that should distribute the apps.
   Have the Account Holder accept outstanding agreements. Use an account with
   permission to manage identifiers, create the app record and configure Cloud.
2. In Certificates, Identifiers & Profiles, confirm or register the explicit app
   ID `com.burgess.toodledo` for the multiplatform app and the extension ID
   `com.burgess.toodledo.widgets`. Register `group.com.burgess.toodledo`
   and associate it with **both** the iPhone app and widget. Enable the widget's
   Complete Data Protection capability. Confirm the macOS App Sandbox allows
   outgoing network, user-selected read/write files and calendars for EventKit.
   Local notifications don't require APNs.
3. `Apple/project.yml` sets automatic signing for team `X25R9XDCN3`. Confirm
   this team in Signing & Capabilities for `ToodlePhone`, `ToodleWidgets` and
   `ToodleMac`. Check the resulting entitlements on both platforms. A change
   of bundle ID creates a separate installation; sync ordinary tasks and save
   private vault backups and recovery codes before removing an older build.
4. Create or confirm the **Toodle-Do** App Store Connect app for iOS and macOS
   with the shared bundle ID, primary language, internal SKU and team access.
   The widget does not get a separate store listing. Check app name availability
   and review privacy, encryption/export compliance and weather licensing before
   distribution. Do not mark encryption exempt without evaluating the vault.

## TestFlight from GitHub Actions

Tagged releases upload the iPhone and Mac apps to TestFlight from GitHub
Actions, not Xcode Cloud, using an App Store Connect API key. The App Store
Connect setup (universal purchase record, identifiers, API key, GitHub secrets
and testers) is in [testflight.md](testflight.md).

## Existing Cloud workflow

The **ToodlePhone → Default** workflow uses `Apple/ToodleDo.xcodeproj` in
[jaburges/Toodle-Do](https://github.com/jaburges/Toodle-Do). The product ID
is the `ToodlePhone` target ID in `xcshareddata/xcodecloud/manifest.json`
inside the project, not the top-level project ID. Keep that manifest, both
shared schemes and the local `vault/` package in Git.

Use **Manual Start → exact branch `main`** only during development. One run
performs two required Build actions: `Toodle-Do iOS` for Any iOS Device and
`Toodle-Do macOS` for Any Mac. Neither action runs tests or creates a
TestFlight archive. Run the tests locally before requesting a Cloud build.

When a run is approved, confirm the intended revision is at the tip of
`main` and start a new build there. Retrying the original run would reuse
the README-only commit, which does not contain the project.

Later, to implement **merge to main only**, require pull requests on GitHub
`main` with direct pushes restricted. Only after explicit approval, enable a
branch-change condition matching `main` exactly on Default. A branch
condition alone also builds direct pushes. Avoid duplicate PR/schedule triggers.
Each enabled platform consumes compute time.

Apple references: [First workflow](https://developer.apple.com/documentation/xcode/configuring-your-first-xcode-cloud-workflow)
and [Connecting GitHub](https://developer.apple.com/documentation/xcode/connecting-xcode-cloud-to-github).
