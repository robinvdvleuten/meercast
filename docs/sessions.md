# Sessions and setup

## Server onboarding and Quick Connect

- Enter a Jellyfin server URL (starts blank), pick a recent server, or pick one found on the local network.
- `normalizeServerUrl` trims whitespace and trailing slashes, defaults scheme-less hosts to `https://`, lowercases scheme and host, preserves base paths (e.g. `https://demo.jellyfin.org/stable`), and rejects non-http(s) schemes or unparseable URLs before any network call.
- Connecting fetches `/System/Info/Public` and `/Users/Public`. Selecting a saved user activates immediately (refreshing their stored name and `PrimaryImageTag`); selecting an unsaved user starts Quick Connect.
- `ServerSetupModel` owns setup and Quick Connect polling:
  - Polls every 2 seconds for up to 5 minutes using one cancellable `Task` (no timers or run-id counters); cancel, failure, and view disappearance all go through `stopPolling()`, and the loop checks cancellation after every `await`.
  - `quickConnectExpiresAt` is poll start plus timeout (Jellyfin does not report code lifetime).
  - Repeat presses during an in-flight connect or Quick Connect start are ignored.
  - Quick Connect is a device login, not scoped to a public user: `ServerSetupModel` rejects authorization if the authenticated user id does not match the selected user id.
  - Any intentionally discarded Quick Connect token (user mismatch, cancelled mid-auth, session-save failure) is revoked server-side via `JellyfinAPI.revokeAccessToken` (`/Sessions/Logout`, best-effort).
- Profile photos come from `GET /UserImage?userId=&tag=` (`JellyfinAPI.userImageURL`), only when `PrimaryImageTag` is present.

## Local discovery (`ServerDiscovery`)

- Sends one UDP datagram `who is JellyfinServer?` to port 7359 to the limited broadcast address and every up, broadcast-capable IPv4 interface's subnet broadcast address (the limited broadcast leaves through a single interface, which may be a VPN).
- Collects JSON `ServerDiscoveryInfo` (`Address`, `Id`, `Name`) answers for 2 seconds, deduplicated by `Id`, ignoring answers without an id or address.
- `ServerSetupModel.availableDiscoveredServers` hides network servers already in `recentServers` (compared after normalization).
- On Apple TV, sending broadcasts requires the `com.apple.developer.networking.multicast` entitlement (not yet granted). Without it every send fails and `DiscoveryResult.isAvailable` is `false` (`ServerSetupModel.isDiscoveryAvailable`), so setup hides the "On your network" section entirely rather than showing an empty result. Manual entry and recent servers still work. The simulator needs no entitlement.

## Persistence (`SessionStorage` and `SessionModel`)

All persistence is driven from `@MainActor` through `SessionStorage`, so read-modify-write cycles never interleave. Do not add media browsing, library fetching, or new persistence surfaces unless explicitly requested.

1. **Auth** (`KeychainStorage`, service `com.meercast`, account `meercast.jellyfin.session`, `kSecAttrAccessibleAfterFirstUnlock`): one JSON document (`PersistedSessionStore`, `currentSchemaVersion == 1`) with one normalized `serverUrl`, saved users keyed by user id (name and photo tag), and `activeUserId` stored separately.
2. **Queue context** (`UserDefaults`, `meercast.jellyfin.queues`): one server-scoped JSON document mapping user id to `QueueContext`. Ignored when `serverUrl` does not match the restored session. Writes are best-effort (logged, never thrown).
3. **Recent servers** (`UserDefaults`, `meercast.jellyfin.recentServers`): last 5 normalized server URLs + names, most recent first, updated on every successful connect. Survives `Change server`.
4. **Runtime `ActiveSession`**: holds the user, `userImageURL`, `JellyfinClient`, `QueueContext`, and in-memory `currentMedia`. Clearing or switching discards all of it together. Never persist current media, full queues, playback URLs, positions, artwork, or playback state.
5. **Corrupt data**: corrupt JSON, invalid shape, empty server URL/token, mismatched user-map keys, or unsupported `schemaVersion` deletes the stored document and lands on setup. Corrupt queue and recent-servers documents are deleted on read. No migrations unless requested.

## Session transitions

- **Switch user (`clearActiveSession`)**: clears the active runtime session and media while preserving saved users; setup reconnects to the saved server once.
- **Sign In Again (`forgetActiveUser`)**: triggered when the server rejects the active token (401 during preview load, refresh, shuffle, or playback — `PlaybackModel.requiresSignIn` routes to `PreviewModel.playbackRequiresSignIn()` on dismissal). Removes only the active user's saved session and queue context and returns to setup; the server and other saved users stay.
- **Change server (`clearAllSessions`)** or connecting to a different normalized server: destructive for the device — clears every saved user, active session, queue context, and media. Reconnecting to the same saved server keeps its saved users.
- `clearActiveSession`, `forgetActiveUser`, and `clearAllSessions` never throw: they always update in-memory state first and surface storage failures through `restoreError`.
