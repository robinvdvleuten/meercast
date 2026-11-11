# Coding standards for reviewing changes

For the reviewer of a diff. These are judgement rules that no linter, test or CI job decides. Formatting, passing tests, the build, commit message format and string catalog keys are enforced by tooling and are not repeated here.
Each rule names the doc that owns the detail and the reasoning; read it when a rule applies to the diff.
A violated rule is a defect to fix, not an observation: report it as a defect, name the rule, and say what the change must do instead.

## Architecture

- Domain decisions live in `MeercastKit`. A view or `PlayerDriver` that decides what to play, rank, persist or retry is a defect; they render model state and dispatch actions. [docs/architecture.md](docs/architecture.md)
- Only `MeercastKit` talks to Jellyfin, and all HTTP goes through `JellyfinAPI`. A `URLSession` call elsewhere is a defect. [docs/jellyfin-client.md](docs/jellyfin-client.md)
- Routing is derived from state in `RootView`. A router, redirect logic or navigation flag is a defect. [docs/architecture.md](docs/architecture.md)
- Platform conditionals (`#if os(tvOS)`/`#if os(iOS)`) appear only where input, player chrome or keyboard genuinely differ, not for layout the system adapts. [AGENTS.md](AGENTS.md)
- Colours come from `Color.accentColor` or the default tint, not literal values. [docs/architecture.md](docs/architecture.md)
- A new required-reason API is declared in `PrivacyInfo.xcprivacy` in the same diff. [docs/architecture.md](docs/architecture.md)
- AVKit private views are never walked to hide or restyle system chrome, and `preferredTransition = .zoom` is not used for the player. [docs/architecture.md](docs/architecture.md)

## Jellyfin integration

- Jellyfin behaviour is checked against the OpenAPI schema for the request and every response field read, not memory or observed UI. A new field is added to `Models.swift` with its exact PascalCase key. [AGENTS.md](AGENTS.md)
- Optional metadata that code reads is requested explicitly (`fields=Tags`, `enableUserData`, `fields=Overview`, image options). A read without the matching request is a defect. [docs/jellyfin-client.md](docs/jellyfin-client.md)
- Optional metadata is requested on the existing endpoint, not through a follow-up call. [docs/jellyfin-client.md](docs/jellyfin-client.md)
- Requests whose items can become `CurrentMedia` use the shared `itemDetailQuery` and `meercastItemQuery`, not per-call copies of `fields`/`enable*`/`includeItemTypes`. [docs/jellyfin-client.md](docs/jellyfin-client.md)
- Jellyfin enum values the app compares are typed in `Models.swift`; wire fields stay `String?` compared through `rawValue`, so a new server value never fails decoding. [AGENTS.md](AGENTS.md)
- App Transport Security settings are not loosened. [docs/jellyfin-client.md](docs/jellyfin-client.md)
- A mismatch between the selected item and what the server returned is investigated (item id, endpoint, fields, metadata) before ranking logic is changed. [docs/jellyfin-client.md](docs/jellyfin-client.md)

## Playback and queue

- Candidate ordering lives only in `PlaybackCandidateRanker`. Filtering or reordering candidates in the client, a model or a view is a defect; exclusions go through `PlaybackQueueContext`. [docs/playback-and-queue.md](docs/playback-and-queue.md)
- A change to queue policy changes the ranker tests in the same diff. A ranking test changed to compensate for missing API metadata is a defect. [docs/playback-and-queue.md](docs/playback-and-queue.md), [docs/jellyfin-client.md](docs/jellyfin-client.md)
- Preview never creates a player, preflights a stream or reports playstate, and play consumes the previewed media instead of reranking it. [docs/playback-and-queue.md](docs/playback-and-queue.md)
- The app never builds a URL that contains an access token; direct sources authenticate with request headers. Jellyfin's own transcoding URL carries its api key and is used as returned. [docs/playback-and-queue.md](docs/playback-and-queue.md)
- One persistent `AVPlayer` per playback screen, items swapped with `replaceCurrentItem`, never a second player or overlapping transcodes. [docs/playback-and-queue.md](docs/playback-and-queue.md)
- Playstate reports are keyed by the current source: one stop per source, through the serial chain, and reporting failures never affect playback. [docs/playback-and-queue.md](docs/playback-and-queue.md)
- A change to the device profile or failure recovery keeps the documented ordering and says how it was checked on screen, because a moving position does not prove video is playing. [docs/playback-and-queue.md](docs/playback-and-queue.md)
- Picture in Picture, Now Playing updates and general background playback stay disabled. [docs/playback-and-queue.md](docs/playback-and-queue.md)
- Behaviour that is unverified on hardware (AirPlay) is described as unverified, not as working. [docs/playback-and-queue.md](docs/playback-and-queue.md)

## Sessions and persistence

- Persistence is driven only from the main actor through `SessionStorage`; tokens go in the Keychain, queue context in `UserDefaults`. [docs/sessions.md](docs/sessions.md)
- Current media, full queues, playback URLs, positions, artwork and playback state are not persisted. A new persistence surface needs an explicit request. [docs/sessions.md](docs/sessions.md)
- Corrupt or mismatched stored data is deleted and the app lands on setup; no migrations are added unless requested. [docs/sessions.md](docs/sessions.md)
- Session clearing never throws; storage failures go to `restoreError`, and a queue write failure is logged, never thrown. [docs/sessions.md](docs/sessions.md)
- A discarded Quick Connect token is revoked server-side, and setup polling stays one cancellable `Task` with no timers or run-id counters. [docs/jellyfin-client.md](docs/jellyfin-client.md)

## UI and tvOS

- tvOS uses system controls and styles for focus. Custom focus drawing is only where the system shows none, and focus is never tracked in model state. [docs/tvos-interaction.md](docs/tvos-interaction.md)
- A button the user has focused is never disabled while it works, because tvOS focus is thrown off it; the model ignores repeat presses instead. [docs/architecture.md](docs/architecture.md)
- A view that adds or removes focusable content sets its preferred focus (`@FocusState` with `.defaultFocus`) for the next logical action. [docs/tvos-interaction.md](docs/tvos-interaction.md)
- tvOS text entry uses the native `TextField`, never a custom keyboard. [docs/tvos-interaction.md](docs/tvos-interaction.md)

## Logging and localization

- Logs are English and never carry a user-facing message. Errors are passed as errors for `Log.describe`; `errorMessage` or a model's `message` as a log detail is a defect. [docs/logging.md](docs/logging.md)
- Access tokens, secrets, payloads, playback URLs, full server URLs and full Jellyfin ids are never logged. [docs/logging.md](docs/logging.md)
- Logging does not happen inside SwiftUI `body`, and logs never affect behaviour. [docs/logging.md](docs/logging.md)
- User-facing text is localized (`String(localized:)`, a `LocalizedStringKey`, or `MeercastError(localized:)`); item titles, track names and server names stay verbatim. [docs/localization.md](docs/localization.md)

## Tests

- Tests assert observable behaviour (model state, decoded persisted documents, requests from `mock.requests(...)`), not private helpers or exact JSON and query strings. [docs/testing.md](docs/testing.md)
- Request-shape tests assert membership (`values("fields").contains("Tags")`) and exist wherever a helper depends on optional fields or flags. [docs/jellyfin-client.md](docs/jellyfin-client.md)
- No test reaches a real Jellyfin server or the real Keychain. [docs/testing.md](docs/testing.md)
- Timing is made deterministic with injected durations and discovery. [docs/testing.md](docs/testing.md)
- A new `MeercastKit` source file comes with tests in `MeercastKitTests`. [AGENTS.md](AGENTS.md)

## Scope and claims

- A changed contract updates its owning doc in the same diff; a doc left stale is a defect. [AGENTS.md](AGENTS.md)
- No third-party dependency (including a Jellyfin SDK) unless the request asked for it. [AGENTS.md](AGENTS.md)
- No media browsing, library fetching, Jellyfin Next Up endpoints, other random or shuffle paths, remote-control playback or full queue persistence unless the request asked for it. [docs/sessions.md](docs/sessions.md), [docs/playback-and-queue.md](docs/playback-and-queue.md)
- The diff stays scoped to the request. [AGENTS.md](AGENTS.md)
- A diff that changes views says whether it was run on an iPhone and an Apple TV simulator; the app target has no unit tests. An unstated check is an unverified claim. [docs/testing.md](docs/testing.md)
