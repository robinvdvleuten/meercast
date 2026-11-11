# Jellyfin scope and sessions

The app supports Jellyfin setup, persisted multi-user sessions, preview, and local playback:

- Enter a Jellyfin server URL. The field starts blank. `normalizeServerUrl` trims whitespace and trailing slashes, defaults a scheme-less host to `https://`, and rejects non-http(s) schemes and unparseable URLs with a human-readable message before any network call. Base paths (`https://demo.jellyfin.org/stable`) are preserved.
- Or pick a recent server, or one found on the local network (below).
- Fetch public system info and public users from the entered server.
- Select a public user and start Quick Connect.
- Poll Quick Connect every 2 seconds for up to 5 minutes.
- Authenticate with the Quick Connect secret once the server reports the request as authorized.
- Treat the selected public user as the intended account; reject Quick Connect if the authorized user id does not match the selected user id.
- `ServerSetupModel.quickConnectExpiresAt` is when polling gives up (start plus the poll timeout), for the setup countdown. The code's lifetime on the server is not reported by Jellyfin.

Local discovery (`ServerDiscovery`) follows the Jellyfin protocol: one UDP datagram `who is JellyfinServer?` to port 7359, sent to the limited broadcast address and to every up, broadcast-capable IPv4 interface's subnet broadcast address (the limited broadcast leaves through a single interface, which may be a VPN). Answers are JSON `ServerDiscoveryInfo` (`Address`, `Id`, `Name`), collected for 2 seconds and de-duplicated by `Id`; answers without an id or address are ignored. Setup searches whenever the server step shows and on Search Again, and hides network servers that are already in the recent list. On iOS and tvOS devices sending broadcasts requires the `com.apple.developer.networking.multicast` entitlement, which Apple grants on request; it is not in the project yet. Without it every send fails, and discovery reports itself unavailable (`DiscoveryResult.isAvailable == false`, surfaced as `ServerSetupModel.isDiscoveryAvailable`), which is different from finding nothing (available, no servers): setup then leaves the whole "On your network" section out, Search Again included, while "found nothing" keeps its empty message and Search Again. Manual entry and recent servers still work. The simulator needs no entitlement.

Recent servers (`SessionModel.recentServers`, `UserDefaults` key `meercast.jellyfin.recentServers`) are the last 5 servers this device connected to, most recent first: the normalized URL and the server name, remembered on every successful connect. They are not secret and survive `Change server`, which is when they are useful.

Persistence lives in `SessionStorage` and is driven only from the main actor, so read-modify-write cycles never interleave:

1. Auth is one JSON document in the Keychain (`KeychainStorage`, service `com.meercast`, account `meercast.jellyfin.session`, `kSecAttrAccessibleAfterFirstUnlock`): one server URL, saved users keyed by user id (with name and profile photo tag), and the active user id stored separately from the user records.
2. Per-user queue context is one server-scoped JSON document in `UserDefaults` (`meercast.jellyfin.queues`). It is not secret, changes far more often than tokens, and is ignored when its `serverUrl` does not match the restored session's. Queue writes are best-effort: failures are logged, never thrown.
3. The runtime `ActiveSession` holds the user, their `JellyfinClient`, their `QueueContext`, and the in-memory `currentMedia`. Clearing or switching the session discards all of it together.
4. Do not persist current media, full queues, playback URLs, positions, artwork, or playback state.
5. On corrupt JSON, invalid shape, an empty server URL/token, a user-map key that does not match its user id, or a `schemaVersion` other than `PersistedSessionStore.currentSchemaVersion` (1), the stored session is deleted and the app lands on setup. An invalid queue document is deleted. Data written by the former Expo app is not read; do not add migrations unless explicitly requested.

`Switch user` clears the active session (and its media) and returns to setup while preserving saved users; setup reconnects to the saved server once. Selecting a saved user activates immediately without Quick Connect and refreshes their saved name and photo tag from the public user list; an unsaved public user still needs Quick Connect once. Profile photos come from `GET /UserImage?userId=&tag=` (`JellyfinAPI.userImageURL`), only when the user has a `PrimaryImageTag`; `ActiveSession.userImageURL` feeds the preview's account avatar. Connecting to a different server than the saved one, and `Change server`, are destructive for the device: they clear every saved user, the active session, queue context, and media. Connecting to the saved server again (compared after normalization, say after it was unreachable at launch) keeps its saved users.

`SessionModel.forgetActiveUser` (preview's Sign In Again, for a token the server rejects, whether preview's own lookup or the playback source lookup found out: `PlaybackModel.requiresSignIn` is read when the player is dismissed and routed to `PreviewModel.playbackRequiresSignIn()`, which clears the suggestion and shows the same sign-in state) removes only the active user's saved session and queue context and returns to setup, where that user needs Quick Connect again; the server and other saved users stay.

`SessionModel.clearActiveSession`, `forgetActiveUser`, and `clearAllSessions` never throw: they always clear in memory and surface storage failures through `restoreError`.

Do not add media browsing, library fetching, or new persistence surfaces unless explicitly requested.
