# Agent Notes

## Non-negotiables

This is a 100% native Swift app for iPhone, iPad, and Apple TV: SwiftUI, AVKit/AVFoundation, Observation, and Swift 6 strict concurrency. There are no third-party dependencies; do not add one (including a Jellyfin SDK) unless explicitly requested.

Before changing Jellyfin integration behavior, verify the contract against the Jellyfin OpenAPI schema (`https://api.jellyfin.org`) for the server versions you target, not against memory, endpoint descriptions, or observed UI behavior:

1. Check the endpoint's query parameters and request body for the call being made.
2. Check the response schema for every field being read, and add it to the wire model in `Models.swift` with its exact PascalCase key.
3. Check enum values (`ItemFields`, `BaseItemKind`, `ImageType`, `PlayMethod`) in the schema instead of copying option lists from descriptions. The values the app uses are typed in `Models.swift` (`BaseItemKind`, `ImageType`, `MediaStreamType`, `SubtitleDeliveryMethod`); wire fields stay `String?` and compare through `rawValue`, so a value a newer server adds never fails decoding.
4. Assert the serialized request shape in a `MockJellyfin` test when field or query behavior is unclear.

## Enforced by tooling

CI (`.github/workflows/ci.yml`) runs these; do not restate them as prose elsewhere.

- Lint: `swift format lint --strict --recursive Meercast MeercastKit` (config in `.swift-format`). Fix with `swift format -i -r Meercast MeercastKit`.
- Tests: `swift test --package-path MeercastKit` (Swift Testing, runs on macOS without a simulator).
- Workflows: `actionlint` and `zizmor .` (both pinned in `mise.toml`), and `gh actions-lock --verify` against `.github/workflows/actions.lock`. Workflows reference actions by version tag; after changing a `uses:` line run `gh actions-lock` to repin the lockfile.
- Commit messages: every commit in a pull request goes through `.githooks/commit-msg`, which runs Vale (rules in `.vale.ini` and `.vale/styles/Meercast/`).
- String catalogs: `python3 scripts/check-localization-keys.py` fails when a localized literal is missing from its catalog or a catalog key is unused.
- Build: XcodeGen project (installed through `jdx/mise-action`, so CI uses the version pinned in `mise.toml`), then `xcodebuild build` for the iOS and tvOS simulators in Debug and Release, and an unsigned `xcodebuild archive` for each platform (as `testflight.yml` does). Swift 6 language mode makes data races compile errors.
- Linked frameworks: `scripts/check-linked-frameworks.sh <app binary>` fails when the archived binary does not link a framework the code needs at runtime (AVKit). Add a framework there when code uses it only through Objective-C categories, and link it by name in `project.yml`.

## Contracts

The contracts live in `docs/`. Read the doc that owns the area before changing it, and update that doc in the same change whenever its contract changes.

- [docs/architecture.md](docs/architecture.md): what each file in `MeercastKit/` and `Meercast/` owns, the player presentation, setup and preview screens, assets and the privacy manifest. Read before adding, moving or restructuring files or screens.
- [docs/sessions.md](docs/sessions.md): server setup, Quick Connect, local discovery, recent servers, persistence (Keychain, `UserDefaults`), switch user, change server. Read before touching `Session/`, setup, or anything persisted.
- [docs/jellyfin-client.md](docs/jellyfin-client.md): the HTTP transport, device identity, the `JellyfinClient` actor, and which `fields`/`enable*` flags each read needs. Read before adding or changing a Jellyfin request.
- [docs/playback-and-queue.md](docs/playback-and-queue.md): `PlaybackModel`/`PlayerDriver`, source selection, device profile, tracks, failure recovery, AirPlay, playstate reporting, skip and Up Next, startup resume, Shuffle and the ranking order. Read before touching playback, preview suggestions or `PlaybackCandidateRanker`.
- [docs/tvos-interaction.md](docs/tvos-interaction.md): Siri Remote and focus rules. Read before changing any view.
- [docs/localization.md](docs/localization.md): string catalogs and how user-facing text is written. Read before adding or changing text the user sees.
- [docs/logging.md](docs/logging.md): event names, redaction, English-only logs. Read before adding a log line or an error type.
- [docs/testing.md](docs/testing.md): `MockJellyfin`, fixtures, timing. Read before writing tests.
- [docs/release.md](docs/release.md): the TestFlight workflow, build numbers, signing. Read before releasing or changing `.github/workflows/testflight.yml`.
- [CODING_STANDARDS.md](CODING_STANDARDS.md): the judgement rules applied to a diff. Read when reviewing a diff.

## Commands

Lint, format and test commands are under Enforced by tooling.

- Install tools: `mise install` (XcodeGen, actionlint, zizmor, Vale).
- Enable the git hooks once per clone: `git config core.hooksPath .githooks` (`pre-commit` runs the format lint, the catalog check and an offline `zizmor` audit when `.github/` changes; `commit-msg` lints the message).
- Generate the Xcode project: `xcodegen generate` (rerun after editing `project.yml` or adding/removing files in `Meercast/`).
- Build: `xcodebuild build -project Meercast.xcodeproj -scheme Meercast -destination 'generic/platform=iOS Simulator'` (or `tvOS Simulator`)
- Run: agents follow the `run-app` skill (`.claude/skills/run-app/SKILL.md`) to build, launch and screenshot on the simulators; humans run the `Meercast` scheme from Xcode.

## Editing Guidance

- Keep changes scoped. This repo is intentionally compact.
- Put logic in `MeercastKit` and keep the app target to views and AVFoundation glue.
- Use platform conditionals (`#if os(tvOS)` / `#if os(iOS)`) only where the platforms genuinely differ (input, player chrome, keyboard), not for layout tweaks the system already adapts.
- If you add a source file to `MeercastKit`, add its tests in `MeercastKitTests`.
- Commit messages are `type: description` (Conventional Commits, never a scope), with body lines of at most 100 characters.
