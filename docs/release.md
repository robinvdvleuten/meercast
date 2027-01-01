# Releasing to TestFlight

- **Trigger**: run `.github/workflows/testflight.yml` manually (`workflow_dispatch`) from the Actions tab to upload the tvOS build.
- **Versions and build numbers**:
  - `BUILD_NUMBER` is `GITHUB_RUN_NUMBER + 5` (App Store Connect rejects previously seen numbers; the offset covers manual uploads 1–3, 6, and 7 — raise it by 1 for any future manual upload).
  - `CURRENT_PROJECT_VERSION` in `project.yml` is only the local default; `MARKETING_VERSION` matches App Store Connect and is bumped by hand.
- **Archiving and signing**:
  - Archives with `CODE_SIGNING_ALLOWED=NO` because signed tvOS archives require a development profile (unavailable while the team has no registered Apple TV).
  - `xcodebuild -exportArchive -allowProvisioningUpdates` signs for distribution with a cloud-managed certificate and uploads using `.github/ExportOptions.plist`.
  - CI authenticates via an App Store Connect team API key (Admin role) stored in secrets `APP_STORE_CONNECT_KEY` (`.p8` contents), `APP_STORE_CONNECT_KEY_ID`, and `APP_STORE_CONNECT_ISSUER_ID`.
  - The same two `xcodebuild` commands work locally from a Mac signed in to team `2QECHVMRS3` in Xcode › Settings › Accounts without the key flags.
