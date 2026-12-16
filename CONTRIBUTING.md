# Contributing to Toodle-Do

Pull requests are welcome. This repository is public: never commit tokens,
Cloudflare Access client IDs or secrets, owner tokens, signing material, real
hostnames or private network addresses. Use placeholders such as
`https://todo.example.com` in code, tests and docs.

## Versions

The iPhone, Mac and Windows apps share one calendar version in [`VERSION`](VERSION),
in the style of Home Assistant: `YY.MM.N`.

- `YY.MM` is the year and month of the release, without leading zeros.
- `N` counts releases within that month, starting at 1.
- 26.12.1 → 26.12.2 → (January) 27.1.1 → 27.1.2 → (March) 27.3.1.

Where each copy lives:

| Place | Value for 26.12.1 | Kept in sync by |
| --- | --- | --- |
| `VERSION` | `26.12.1` | the source of truth |
| Apple `MARKETING_VERSION` (`CFBundleShortVersionString`) | `26.12.1` | `scripts/version.py` (project.yml and project.pbxproj) |
| Apple `CURRENT_PROJECT_VERSION` (`CFBundleVersion`) | `26.12.1` in downloads, `<run>.<attempt>` on TestFlight | `scripts/version.py`; CI passes it to `xcodebuild` |
| Windows assembly, file and product versions | `26.12.1.0` / `26.12.1` | `windows/Directory.Build.props` reads `VERSION` at build time |
| Windows `app.manifest` assembly identity | `26.12.1.0` | `scripts/version.py` |

Windows assembly and MSIX versions need four parts, so the Windows copy adds `.0`.
Direct-download builds use the version as their build number. TestFlight
uploads use `<GitHub run number>.<run attempt>` (`scripts/version.py build`),
because App Store Connect requires a higher `CFBundleVersion` for every upload,
and on macOS across all versions. The server image
(`ghcr.io/jaburges/toodle-do:latest`), the Home Assistant integration and the
add-on are versioned separately and do not report the app version.

```sh
python3 scripts/version.py              # current version
python3 scripts/version.py next         # next version for today's date
python3 scripts/version.py set 26.12.2  # update VERSION and every copy
python3 scripts/version.py check        # what CI runs
```

## Continuous integration

The **Clients** workflow (`.github/workflows/clients.yml`) runs on pull requests
and on `main` when client, website or release files change. Nothing is published:

- **Version, release tooling and website:** checks every version copy, runs
  `tests/release` and the website tests, and builds the site.
- **macOS app:** runs the macOS unit tests and builds a universal, ad hoc signed
  `Toodle-Do-<version>-macOS.zip` with Xcode 27.2.
- **iOS app:** builds for devices without a signing team and packages
  `Toodle-Do-<version>-iOS-unsigned.ipa` for sideloading.
- **Windows app:** runs `windows/Tests` and publishes self-contained
  `Toodle-Do-<version>-Windows-x64.zip` and `-arm64.zip`.
- **TestFlight iOS / TestFlight macOS:** archive each app for App Store
  distribution with the TestFlight build number and check its identity,
  versions and (macOS) sandbox entitlements. Uploading happens only on tags.

The packages are kept as workflow artifacts on every run, so a pull request's
builds can be downloaded from its Actions run.

## Releasing

Releases are tagged `v<version>`, for example `v26.12.1`. The tag must match
`VERSION`, so the version change is merged before tagging.

1. Run `python3 scripts/version.py set <next version>` (or keep `VERSION` if
   it has not been released yet), open a pull request and merge it after CI passes.
2. Tag the merge commit and push the tag:

   ```sh
   git switch main && git pull
   git tag -a v26.12.1 -m "Toodle-Do 26.12.1"
   git push origin v26.12.1
   ```

3. The tag runs the same jobs, then publishes the GitHub Release
   **Toodle-Do 26.12.1 (YYYY-MM-DD)** with the macOS, Windows and iOS packages,
   `SHA256SUMS.txt`, install notes and generated change notes.
4. Redeploy the website (`azd deploy` from the repository root) so its Downloads
   section lists the new release. The site build reads GitHub Releases;
   `TOODLE_RELEASES_FILE=<saved API response>` renders offline.

### Signing

The repository has no signing secrets, so releases are unsigned: macOS builds
are ad hoc signed (Gatekeeper's **Open Anyway**), Windows builds trigger
SmartScreen, and iOS ships as an IPA for AltStore or Sideloadly. The README's
[Download the apps](README.md#download-the-apps) section explains opening them.

To also upload each release to **TestFlight for iPhone and Mac**, add these
repository secrets (Settings → Secrets and variables → Actions). Without them,
tag runs still archive both apps but skip signing and uploading:

| Secret | Value |
| --- | --- |
| `APP_STORE_CONNECT_KEY_ID` | Key ID of an App Store Connect API key with the **Admin** role (needed for cloud-managed signing certificates) |
| `APP_STORE_CONNECT_ISSUER_ID` | The Issuer ID shown above the API keys list |
| `APP_STORE_CONNECT_PRIVATE_KEY` | Full contents of the downloaded `AuthKey_<id>.p8` file |

The one-time App Store Connect setup is in [docs/testflight.md](docs/testflight.md).
