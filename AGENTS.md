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
- Build: XcodeGen project (installed through `jdx/mise-action`, so CI uses the version pinned in `mise.toml`), then `xcodebuild build` for the iOS and tvOS simulators. Swift 6 language mode makes data races compile errors.

TestFlight uploads are a separate, manually triggered workflow (`.github/workflows/testflight.yml`, see Commands).

Update this file in the same change whenever a session, queue, playback, routing, persistence, or other architectural/behavioral contract changes.

## Repository Shape

- `project.yml` is the XcodeGen spec and the source of truth for the Xcode project. `Meercast.xcodeproj` and `Meercast/Info.plist` are generated and gitignored. One multiplatform app target (`supportedDestinations: [iOS, tvOS]`), bundle id `com.wbstrnts.meercast`, team `2QECHVMRS3` (automatic signing), deployment target iOS/tvOS 18. The App Store Connect app is "Meercast for Jellyfin" (the App Store name "Meercast" is taken); the home-screen name stays `Meercast` (`CFBundleDisplayName`). The Keychain service and log subsystem are still named `com.meercast`; they are internal identifiers, not the bundle id.
- `MeercastKit/` is a local Swift package holding all logic and state: Jellyfin client, ranking, persistence, and the `@Observable` models behind every screen. It also builds for macOS only so `swift test` runs without a simulator. Anything testable belongs here.
  - `Log.swift`: structured logging, redaction, `MeercastError`, `JellyfinHTTPError`, `errorMessage`.
  - `Resources/Localizable.xcstrings`: the Kit's string catalog (see Localization).
  - `Jellyfin/JellyfinAPI.swift`: `normalizeServerUrl`, the immutable `JellyfinAPI` transport (base URL, device id, optional token, `MediaBrowser` authorization header), and the `Query` builder.
  - `Jellyfin/Models.swift`: Codable wire models (subset of the Jellyfin schema).
  - `Jellyfin/ServerSetupAPI.swift`: unauthenticated setup calls on `JellyfinAPI`.
  - `Jellyfin/ServerDiscovery.swift`: local server discovery over UDP broadcast.
  - `Jellyfin/JellyfinClient.swift`: the authenticated media/playback actor.
  - `Jellyfin/DeviceProfile.swift`: the `AVPlayer` device profile and HEVC decode check.
  - `Jellyfin/BitrateMeasurement.swift`: the `/Playback/BitrateTest` measurement and its constants.
  - `Playback/PlaybackTypes.swift`: the value types shared by client and models (`CurrentMedia`, `PlayMethod`, `PlaybackTrack`, `PlaybackOptions`, `MediaSegment`, `PlaybackSource`).
  - `Playback/PlaybackCandidateRanker.swift`: the pure queue ranker.
  - `Playback/PlayerDriverLogic.swift`: the driver's pure decisions: which subtitle option is a track (`subtitleOptionIndex`) and which play/pause changes are forwarded (`PlayStateForwarding`).
  - `Playback/PreviewModel.swift`, `Playback/PlaybackModel.swift`: screen logic for preview and playback.
  - `Session/`: `SecureStorage` (Keychain), `SessionStorage` (persistence), `SessionModel`/`ActiveSession`, `ServerSetupModel`.
- `Meercast/` is the thin app target: SwiftUI views, the player presentation, and `PlayerDriver`, the AVFoundation glue. Views render model state and dispatch actions; they hold no domain logic.
  - `MeercastApp.swift`: app entry (installs the enlarged shared `URLCache` before anything creates `URLSession.shared`, and configures the `.playback` audio session) and `RootView`, which derives routing from state: no active session shows `SetupView`, otherwise `PreviewView`, which presents playback with `playerPresentation`. There is no router and no redirect logic.
  - `PlayerView.swift`: `playerPresentation` presents the system `AVPlayerViewController` modally (full screen) so it keeps its native chrome: close button and swipe-down on iPhone/iPad, Menu on tvOS. `PlaybackPresentation` owns one session (model, driver, player controller), detects dismissal through `AVPlayerViewControllerDelegate` (`willEndFullScreenPresentation` on iOS, `didEndDismissalTransition` on tvOS), and re-runs `driver.load` and the tvOS actions through observation tracking. Overlays live inside the player: loading/error status in `contentOverlayView` (no touches or focus); on iOS, Try Again, Skip, the Up Next tile, and the Audio and Subtitles menu in a content-sized hosting view above the scrubber; on tvOS, native `contextualActions` with static titles (they truncate, and rebuilding them every second would move focus), with the display-only Up Next tile above them in the content overlay, and `transportBarCustomMenuItems` for one Audio and Subtitles menu (inline sections render, although the SDK says nested menus are unsupported), and for Try Again after a failure, because AVKit keeps the bar up on a failed item and shows no contextual actions there. `allowedSubtitleOptionLanguages = []` removes AVKit's own subtitle icon, which could not show the driver's selection and read "Off" with subtitles on. AVKit's waveform icon has no public way to hide; it stays for Reduce Loud Sounds, and its Audio Track section only shows the one stream HLS carries. Do not remove it by walking AVKit's private views. iOS has no equivalent of those custom menu items and does not say when its controls are visible, so its track button shows when playback opens and for 5 seconds after any tap, fading out with an opacity change so an open menu survives. `UpNextTile` is shared: `CurrentMedia.landscapeArtworkURL` under a scrim, title art, episode line, `MediaMetadataLine`, resume progress, and a countdown ring (`PlaybackModel.upNextCountdownProgress`); its footer is the buttons on iOS and the overview on tvOS.
  - `PlayerDriver.swift`: the AVFoundation glue described under Playback and queue.
  - `Theme.swift`: colours, fonts and per-platform layout metrics, `BrandMark` (the logo), avatar helpers, `ArtworkImage` (cached remote artwork that fades in; a new URL starts a fresh load), `MediaMetadataLine` and `ResumeProgressRow` (shared by the hero and the Up Next tile), `UserAvatar` (profile photo with coloured initials as fallback), `ActionLabel`, `primaryActionStyle()` (coral fill: `.borderedProminent` on iOS, tinted `.bordered` on tvOS so focus turns it white) / `secondaryActionStyle()`, `profileButtonStyle()`, `StatusRow`. The brand accent is coral `#FF6B4A` (`AccentColor`); use `Color.accentColor` or the default tint rather than literal colours.
  - `SetupView.swift`: onboarding in steps. Step one is the server: the URL field with a live hint (the normalized URL it will connect to, or the validation message), Connect, recent servers, and servers found on the network. Once connected, the server collapses into a summary row with Change Server, followed by a "Who's watching?" grid of profile tiles (photo, name, Saved/Quick Connect). Choosing an unsaved profile replaces the grid with the Quick Connect panel: the profile, a large code, a "Code expires in m:ss" countdown, three numbered steps, and Cancel. After a failed sign-in, Try Again reconnects to the same server. The URL draft is read only inside `ServerAddressField`, so typing redraws the field and hint, not the screen. On tvOS a `ProfileTile` draws its own focus effect (lift, shadow, white ring) because borderless buttons show none for custom content.
  - `PreviewView.swift`: the hero. Full-bleed show backdrop with dark scrims; a leading column on TV, iPad, and phone landscape, artwork-on-top on phone portrait. Both layouts scroll when content is taller than the screen. Title art is the item's logo, else its series logo, else the series/item name; episodes add an "S1 · E2 · Episode" line. Then the metadata line (year, runtime, official rating, community rating), resume progress ("12 min left"), one primary Play/Resume plus Shuffle, and the overview. Account actions (Switch user, Change server) live in the avatar menu, not the action row. On tvOS the header and the details column are full-width focus sections, so "up" from the buttons reaches the avatar and "down" from the avatar comes back, and action labels stay white until focused. While the first suggestion loads, `PreviewSkeleton` shows redacted placeholders in the hero's layout (pulsing unless Reduce Motion is on). If it fails, after the startup retries, the error state explains why and offers Try Again (re-runs `loadIfNeeded`) and Switch User; when the server rejected the token (`PreviewModel.requiresSignIn`, a 401) the primary action is Sign In Again instead. An empty library (`PreviewModel.isLibraryEmpty`, from `NoTaggedMediaError` when nothing is tagged `meercast`) gets its own state in the same layout: "Nothing to watch yet", an explanation that Meercast plays items tagged `meercast` and that the tag is added in Jellyfin under an item's Edit metadata → Tags, with Try Again (default focus on tvOS) and Switch User. Shuffle fades the old title, metadata and overview out before the new ones fade in, and shows a spinner in place of its icon while it works; the action row keeps its identity so tvOS focus stays on Shuffle. Shuffle is never disabled while shuffling, because disabling the focused button throws tvOS focus off it (the model ignores repeat presses). The player is presented with the standard full-screen transition: UIKit's zoom transition (`preferredTransition = .zoom`) stops `AVPlayerViewController`'s close button from dismissing, so do not use it.
  - `Localizable.xcstrings`: the app's string catalog (see Localization).
  - `Assets.xcassets`: `Logo` (the folded M in amber, orange, and red, a transparent PNG cut from the supplied artwork; the source for the icons), iOS `AppIcon` (the logo on the artwork's navy `#03052E`), tvOS `App Icon & Top Shelf Image` brand assets (navy back layer, logo front layer, and both together for Top Shelf), `AccentColor`, `LaunchBackground`.
  - `PrivacyInfo.xcprivacy`: the app's privacy manifest, required for App Store Connect uploads. No tracking and no collected data (Jellyfin traffic only goes to the user's own server); the only required-reason API is `UserDefaults` (reason `CA92.1`, the app's own data, used by `SessionStorage`). Declare any new required-reason API (file timestamps, system boot time, disk space, active keyboards) here in the same change.

## Domain contracts

### Jellyfin scope and sessions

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

### tvOS interaction

All interactions must work with the Siri Remote. Use system controls and styles (`.borderedProminent`, `.bordered`) so focus effects are native; read `@Environment(\.isFocused)` inside a label only where the system shows no focus effect (profile tiles, label colours over artwork). Do not track focus in model state. Set preferred focus for the next logical action with `@FocusState` + `.defaultFocus`: Connect while editing, the first profile once the server loads, Cancel while Quick Connect waits, Try Again or Sign In Again when the preview fails, Try Again after a failed sign-in, Play on preview (moved there when the first suggestion arrives, because the avatar is the only focusable view while it loads). Setup's `.defaultFocus` follows its status, because it also decides where focus goes when the focused view disappears: without it, focus fell from the replaced profile grid to Change Server. Use native `TextField` entry on tvOS; do not build a custom keyboard. The tvOS Menu button dismisses playback back to preview.

### Jellyfin client architecture

- All HTTP goes through `JellyfinAPI` with `URLSession`; only `MeercastKit` talks to Jellyfin. Arrays are sent as repeated query parameters; request bodies are PascalCased by the API's encoder; non-2xx responses throw `JellyfinHTTPError`. API requests time out after 15 idle seconds (`JellyfinAPI.requestTimeout`) so an unreachable server is reported quickly; media streams go through `AVPlayer` and do not use it.
- Plain-http servers work through `NSAllowsLocalNetworking`, which only covers IP addresses, `.local` names and single-word hostnames; `http://jellyfin.lan` fails with `URLError.appTransportSecurityRequiresSecureConnection` (-1022), which `errorMessage` maps to a message saying so. Do not loosen the ATS settings.
- Jellyfin `DeviceId` is a stable app-install UUID stored in the Keychain under `meercast.jellyfin.deviceId` (`loadOrCreateDeviceId`). There is no per-launch fallback: if it cannot be stored, setup/restore fails with "Unable to load the Jellyfin device identity." Clearing sessions never deletes it. The `Client` sent to Jellyfin is `Meercast`; the `Device` is `Meercast on iPhone`, `Meercast on iPad` or `Meercast on Apple TV` (`JellyfinAPI.currentDeviceName()`, from `UIDevice.current.model`, resolved on the main actor when a model builds the api and stored as a plain string; plain `Meercast` on macOS tests), so the server's device list tells installs apart. Never the user-assigned device name, which needs an entitlement.
- Quick Connect is a device login, not a public-user API parameter; selected-user matching is app-level validation in `ServerSetupModel`.
- `ServerSetupModel` owns the setup state machine. Polling is one cancellable `Task`; cancel, failure, and view disappearance all go through `stopPolling()`, and the loop checks cancellation after every await. Do not add timers or run-id counters.
- Whenever a Quick Connect token is intentionally discarded (user mismatch, cancelled mid-auth, session-save failure), revoke it server-side with `JellyfinAPI.revokeAccessToken` (`/Sessions/Logout`). Quick Connect never stores the token on the setup api, so it is applied just for the revocation call. Revocation is best-effort (logged, never thrown).
- The authenticated surface is the `JellyfinClient` actor, created per `ActiveSession` and bound to its api and user id: `startupMedia`, `rankedNextMedia(after:context:)`, `playbackSource(for:options:)`, `mediaSegments(itemId:)`, `reportPlayback{Started,Progress,Stopped}`. Every request whose items can become `CurrentMedia` (queue page, item lookup, Continue Watching, series episodes) shares `itemDetailQuery`, and item lists add their filters through `meercastItemQuery`, rather than duplicating `fields`/`enable*`/`includeItemTypes` per call.

### Jellyfin field requests

If app code reads optional Jellyfin metadata, the request must explicitly ask for it:

- Reading `Tags` requires `fields=Tags`. A server-side `tags` filter selects items but does not return `Tags`.
- Reading `UserData` requires `enableUserData=true`.
- Reading `Overview` requires `fields=Overview`. `ProductionYear`, `OfficialRating`, and `CommunityRating` are returned without a field flag.
- Reading preview image metadata requires the relevant image options (`enableImages`, `enableImageTypes`, `imageTypeLimit`). Image tags, including an episode's inherited `ParentLogoItemId`/`ParentLogoImageTag` and `ParentBackdrop*`, only come back for the types listed in `enableImageTypes` (`Primary`, `Backdrop`, `Logo`). URLs are only built for images that have a tag.

When the same endpoint can return optional metadata via `fields` or `enable*` flags, request it there instead of adding a follow-up call. Add request-shape tests in `JellyfinClientTests` whenever a helper depends on optional fields or flags, asserting membership (`values("fields").contains("Tags")`), not exact query strings. Ranking tests must not be changed to compensate for missing API metadata.

Startup resume selection has an extra contract:

- Jellyfin Continue Watching (`/UserItems/Resume`) is the first startup source for partially watched `meercast` items.
- Startup resume and `lastActive` validation may qualify an episode through its tagged series: if a partially watched item lacks the `meercast` tag but has `SeriesId`, batch-fetch those series ids with `includeItemTypes=Series`, `tags=meercast`, and `fields=Tags`; the episode is eligible only when its `SeriesId` is in that result. This is a narrow startup rule, not general inherited tag behavior for ranking or browsing.
- If a live mismatch happens, first compare the selected item id, source endpoint, requested fields, and returned metadata before changing ranking logic.

### Playback and queue

Playback is local `AVPlayer` playback in `AVPlayerViewController`. Preview stays lightweight: it never creates a player, preflights a stream, or reports playstate. Once its first suggestion (or a refresh) has loaded it does start the shared bitrate measurement (`JellyfinClient.prepareForPlayback`, fire and forget), so Play does not wait for it; `playbackSource` joins or reuses that measurement.

`PlaybackModel` (in `MeercastKit`) owns playback logic independent of AVFoundation; `PlayerDriver` (app target) owns the one persistent `AVPlayer` per playback screen and connects it to the model. The driver swaps items with `replaceCurrentItem` whenever the model's `source` changes and never recreates the player, so Jellyfin HLS transcodes do not overlap. It seeks to `resumePositionSeconds` once the new item is ready, applies the source's subtitle choice (the driver reads each option's title and language, `subtitleOptionIndex` picks), then plays. It forwards progress (every `PlaybackModel.reportingInterval`, 10 s, to `playerTimeUpdated`), a UI tick (every `PlaybackModel.tickInterval`, 1 s, to `playerTick`), play/pause changes (only after it started the current item, deduplicated by `PlayStateForwarding`), natural end, and failures, always with the player's current position. Failures are watched for the item's whole life (`status` and `failedToPlayToEndTime`), not just until it is ready, and reported once; their error and last error-log event are logged. It performs skip seeks for the model's `skipPrompt`. Each item carries `externalMetadata` (title = series or item name, subtitle = "S1 · E2 · Episode", description, content rating, and artwork re-encoded as JPEG once loaded), which the player UI and the tvOS info panel show.

AirPlay is allowed and may continue while the app is backgrounded or the device is locked: the app sets the `.playback` audio session category and the `audio` background mode. Local video pauses on background because AVKit pauses a player attached to a visible layer. Picture in Picture and Now Playing updates are disabled on iOS (`allowsPictureInPicturePlayback = false`, `updatesNowPlayingInfoCenter = false`); do not enable them, or general background playback, unless explicitly requested. `AVPlayer` keeps the display awake while video plays. AirPlay receivers fetch the stream URL themselves, without the request headers direct sources authenticate with (tokens stay out of URLs), so Jellyfin would answer 401; HLS transcode URLs carry their own api key. The driver therefore forwards `isExternalPlaybackActive` to `PlaybackModel.externalPlaybackChanged(isActive:position:)`: when it turns on, a direct source is replaced by HLS at the current position (the same path as a track switch: stop report, carried position, new start), and every source negotiated while it stays on, including the prefetched next one (a prefetched direct source is dropped), is requested without direct play. When it turns off the current item is left alone and the next one negotiates normally. This is **unverified on hardware**: it was written from how AirPlay is known to fetch URLs, and needs a real AirPlay receiver to confirm.

Playable source selection prefers Jellyfin direct play (progressive `mp4`/`m4v`/`mov`), then direct stream, then HLS. Direct sources authenticate with request headers (`AVURLAssetHTTPHeaderFieldsKey`) and never put access tokens in URLs; Jellyfin's transcoding URL carries its own api key and is resolved against the server base URL including its base path. `PlaybackSource.playMethod` is the Jellyfin playstate method.

The device profile offers HLS in fMP4 first (video `h264,hevc`), because Apple's HLS only carries HEVC in fMP4: Jellyfin remuxes either codec rather than re-encoding, and encodes to H.264 when it has to, so keep H.264 first in that list. HLS in TS (H.264) stays second because Jellyfin filters to `ts` for media it flags as needing the most compatible profile. Text subtitles request TS only: Jellyfin 12.4 times them for TS, whose segments it offsets by 10 seconds, so with fMP4 they show 10 seconds late. That costs a re-encode for HEVC with text subtitles, which TS cannot carry. Jellyfin's master branch sends the right timing for fMP4 (`VttTimestampMapMpegts`), so drop this once the supported servers do. Codec conditions rule out what `AVPlayer` cannot show yet does not report, because the clock keeps running and recovery never sees a failure: 10-bit H.264 (black picture; Jellyfin re-encodes it) and `hev1`-tagged HEVC (audio only; Jellyfin remuxes it as `hvc1`). A moving position does not prove video is playing, so check the screen when testing. HEVC is only advertised when `VTIsHardwareDecodeSupported` says the device decodes it; the simulator always counts as capable, because it reports no decoder yet plays HEVC through its host.

`maxStreamingBitrate` is measured with `GET /Playback/BitrateTest`: downloads of growing size until one comes in below its threshold, times 0.7, between 1 and 120 Mbps. One measurement lasts 10 minutes per client and concurrent callers share it. A failed measurement falls back to 120 Mbps and never fails playback.

Tracks: Jellyfin picks the default streams from the user's language settings and remembered selections (`DefaultAudioStreamIndex`, `DefaultSubtitleStreamIndex`; a negative subtitle index means off). A direct source can only play the file's default audio with no subtitles, and Jellyfin only returns a `TranscodingUrl` once direct play is ruled out, so `playbackSource` makes a second PlaybackInfo request for other tracks (keeping the direct source if that fails). Jellyfin ignores or rejects `audioStreamIndex`/`subtitleStreamIndex` without `mediaSourceId`, so always send it with them. The Audio and Subtitles menu calls `PlaybackModel.selectAudioTrack`/`selectSubtitleTrack`, which always go through HLS at the current position: one path for every container, costing a brief reload. In HLS, text subtitles are listed in the manifest and the driver selects the chosen one by its title metadata, which carries `DisplayTitle` (`displayName` is reduced to the language), falling back to the language; image subtitles are burned in by the server. Start and progress reports include the tracks in use, which is how Jellyfin remembers the choice when the user has `RememberAudioSelections`/`RememberSubtitleSelections` on. The app persists no track preference, and a choice does not carry over to the next item unless Jellyfin's settings select it.

Failure recovery lives in `PlaybackModel.playerFailed(_:position:)` and picks up from where the player stopped. A source that had played for at least `provenPlaybackSeconds` (10 s) is requested again as it was, because the connection is the likely cause. Otherwise it climbs per item, keeping the current tracks: direct to HLS, then HLS without audio stream copy (cheap for the server, and enough for files whose copied audio `AVPlayer` rejects with `-12971`), then without video stream copy too. Only then does the user see the message, with Try Again (`retry()`) from the same position. Each failed source reports stop with `Failed=true` and a fresh start for its replacement; failures with no source are ignored. `PlaybackOptions` holds the fallbacks and track choices and resets for every item.

Once the item is within its last 30 seconds and the ranked next media is known, `PlaybackModel` prefetches that item's `PlaybackSource` once (best-effort) and consumes it when the item starts, so natural-end and Up Next swaps do not wait on a PlaybackInfo round trip. Prefetching resolves metadata only; the player still receives one item per source, after the previous session's stop report was enqueued.

Jellyfin playstate reporting is keyed by the current source: start is reported when the source is ready (with its `resumePositionSeconds`, play method, and tracks), progress on time updates and play/pause changes, and stop exactly once when leaving the source (natural end, Up Next, dismissal, a track switch, or player failure with `Failed=true`). Reports go through one serial chain so a stop never overtakes its start. Reporting failures are logged and never affect playback.

Skippable parts come from Jellyfin media segments (`GET /MediaSegments/{itemId}`, Jellyfin 10.10+, `Intro`/`Recap`/`Outro`), loaded best-effort per item; servers without segments simply get no skip prompts. Inside an intro or recap, `skipPrompt` offers "Skip Intro"/"Skip Recap" to the segment end.

The Up Next window is the credits (the `Outro` segment) when the item has one, otherwise its final 30 seconds, and only while a ranked next item exists. In the credits, Up Next counts down `creditsCountdownSeconds` (10 s) and then finishes the item and advances; without credits the countdown is the time left and the natural end advances. "Watch Credits" hides Up Next for that item and stops the countdown; the natural end still autoplays. Pressing Up Next during the credits counts as finishing the item (queue history updated, `lastActive` cleared); pressing it earlier is an interruption that keeps `lastActive`.

Queue behavior is intentionally split:

- Keep Jellyfin calls and playable-source resolution in `JellyfinClient`.
- Keep candidate ordering in the pure `PlaybackCandidateRanker.swift`. Every queue signal flows through one `PlaybackQueueContext`: hard exclusions (`excludeItemIds`/`excludeSeriesIds`, dropped before any rank key is computed; an empty result signals an exhausted pool, which Shuffle's wrap-around keys off) and soft recency demotions (`recentItemIds`/`recentSeriesIds`). Do not filter candidates in the client; `explainPlaybackRanking` reports ranked tuples and excluded candidates in one dump.
- Preview and play use the same client queue helpers. Preview ranks the current item once into `ActiveSession.currentMedia`; play consumes it and must not rerank it.
- Play ranks the next item using the active current item as context.
- Persist only lightweight per-user queue context in `QueueContext`: `lastActiveItemId`, the recent completed series window (`recentCompletedSeriesIds`, 5 deep), and the recent completed item window (`recentCompletedItemIds`, 25 deep, written on natural end only). Do not persist current media or a full queue.
- Update the ranker tests when changing queue policy; do not bury queue ordering in views or models.

Expected queue behavior:

- On fresh startup, a tagged Continue Watching item wins first when it is partially watched (`UserData.PlaybackPositionTicks > 0`).
- Preview carries `PlaybackPositionTicks` as `resumePositionSeconds`; resumable items show `Resume` and playback starts from that position. With a known runtime, `CurrentMedia.progress` and `remainingLabel` drive the progress bar and "N min left".
- If Continue Watching has no partially watched `meercast` item, the persisted `lastActiveItemId` is only a hint: resolve it fresh and accept it only if it is still tagged `meercast` (directly or through its series) and partially watched.
- If neither yields an item, use the ranked startup policy.
- After the resume miss, the `lastActive` lookup and the ranked queue page start together (lookup first); the queue page is awaited only on the fallback path, so an accepted hint neither waits for nor fails on the prefetch (which is cancelled). The resume-hit path does not prefetch the queue page.
- After naturally finishing an episode, startup prefers a different series unless the next candidate shares a sequence tag with the recent series; shared-sequence runs continue the recent series before starting another series in that tag group.
- The same series remains a fallback when no better candidate exists, and a preferred continuation when part of the active shared-sequence run.
- Up Next, credits auto-advance, and natural-end autoplay use the same ranked next candidate. If natural end fires before the next lookup resolves, the model records the pending ended item and advances once the lookup resolves.
- Preview re-runs the startup policy when the app returns to the foreground and the suggestion is at least 15 minutes old (`PreviewModel.refreshIfStale`), first discarding the client's series episode cache because watch state may have changed elsewhere. A failure keeps the suggestion on screen, unless the server rejected the token, which shows the sign-in error. It never runs during playback: the view skips it while the player is up and cancels one in flight when Play is pressed. Returning to the foreground also retries a failed lookup.
- Connection failures that come back fast (cannot connect, DNS, network lost, offline) are retried by preview's startup lookup after 2 and 4 seconds, behind the skeleton, because they are common while the network or server wakes up. Timeouts and HTTP errors are shown straight away.
- Preview `Shuffle` is an explicit override for a bad suggestion. It replaces the in-memory preview media with ranked next media, may skip a partially watched suggestion, and never persists queue context or starts playback. Each Shuffle excludes previously skipped item and series ids for the rest of the preview. When exclusions exhaust the library (empty result), Shuffle wraps once: exclusions reset to just the current item/series and it retries; only a second empty result shows "No other meercast video found."
- Ranked current and next media resolve a series candidate before preview/play: fetch that series' episodes with user data via `/Shows/{seriesId}/Episodes` (not a recursive `parentId` query). A partially watched episode wins first; otherwise the first unplayed episode after the furthest progressed one (the first episode when nothing progressed); only a fully watched series falls back to the ranker. Series progress means `UserData.Played` or a resume position only: Jellyfin bumps `PlayCount`/`LastPlayedDate` on playback start, so an abandoned episode must not count as watched. Ranked next media drops its excluded item ids (always including the current item) from the series page too, so Up Next can never be the current episode; a series left with no eligible episode is skipped. Series episode pages are cached per client (task-cached so concurrent callers share one request; failures evict); the cache dies with the client and is invalidated per series when playback starts or stops.
- The tagged queue page is a random server-side sample (`sortBy=Random`, `limit=100`), intentionally, so successive fetches cover the whole tagged library. Continue Watching, the `lastActive` lookup, tagged-series checks, and series episode pages stay unrandomized.
- Do not add Jellyfin Next Up endpoints, other random/shuffle paths, remote-control playback, or full queue persistence unless explicitly requested.

`lastActiveItemId` is not current media. Only partially watched playback sets it: on pause and when leaving an item that did not end naturally, deduplicated per item (repeat pauses of one item skip storage). Natural end (or finishing in the credits) clears it and resets the dedupe so a rewatch persists again. Leaving playback mid-item also writes the position back to the in-memory `currentMedia`, so preview offers Resume from there.

When startup falls back to ranking, the policy is deterministic given the fetched sample: the ranker computes a fixed key tuple per candidate, and the original-order final tiebreaker carries the server's randomized sample order through otherwise tied candidates. Rank candidates in this order:

1. Prefer unfinished/resumable items first: `PlaybackPositionTicks > 0` and not marked played.
2. The queue filter tag itself (`meercast`) is not a sequence tag; it is removed from candidate `sequenceTags` before ranking.
3. Within a shared-sequence group, apply play history first so watched episodes do not replay before unwatched ones, then prefer continuing the most recent series before starting another in that group.
4. When choosing the next same-tag series, prefer the series whose remaining candidates have the earliest `PremiereDate`.
5. Within the chosen series, prefer lower `ParentIndexNumber`, then lower `IndexNumber`, then earlier `PremiereDate`, preserving sample order for remaining ties.
6. Prefer items not recently completed (`recentItemIds`): the strongest variety signal after resume, demoted most-recent-last by exact item id, applied at the unit-head level only, never inside a series' episode order. Soft demotion never excludes; series resolution takes no recency context.
7. Prefer items outside recently played shows (`recentSeriesIds`), demoted most-recent-last, except for the shared-sequence continuation rule. Only candidates with the same non-nil `SeriesId` are penalized.
8. Prefer never-played items: `LastPlayedDate` missing or unparseable (`JellyfinDate` accepts Jellyfin's 7-digit fractional seconds).
9. Prefer least-recently-played items.
10. Apply shared-sequence ordering as a late tie-breaker. Tags on more than one candidate form a sequence group; group order is the first sample index where the tag appears.
11. Preserve the sample order for all remaining ties.

Items from the same show remain valid fallbacks when no better candidate exists.

### Localization

English is the only language shipped; the catalogs are groundwork, with no translations yet.

- User-facing text produced in `MeercastKit` (error and status messages, `SkipPrompt` titles, `CurrentMedia` labels, the `errorMessage` texts) goes through `String(localized: "…", bundle: .module)` and is listed in `MeercastKit/Sources/MeercastKit/Resources/Localizable.xcstrings` (a SwiftPM resource, `defaultLocalization: "en"`). Interpolations become `%lld` / `%@` keys. A default argument cannot reference `.module`, so resolve such fallbacks in the body.
- App target text lives in `Meercast/Localizable.xcstrings`. SwiftUI literals (`Text`, `Button`, `Label`) are `LocalizedStringKey` already; any fixed text passed as a plain `String` must be `String(localized:)` or a `LocalizedStringKey` parameter (`ActionLabel.title`, `StatusRow.text`), and UIKit titles (`UIAction`, `UIMenu`) use `String(localized:)`. Text that is data (item titles, track names, server names) or a redacted placeholder stays verbatim.
- `project.yml` sets `SWIFT_EMIT_LOC_STRINGS` so Xcode can extract new keys into the app catalog; hand-add keys to both catalogs in the same change otherwise.
- Logs are never localized: event names and details stay English whatever the device's language. Do not pass a user-facing message (`errorMessage`, a model's `message`) as a log detail; pass the error, which `Log.describe` renders in English. Throw catalog messages as `MeercastError(localized: "…")`, which shows the translation and logs the English key.
- Tests assert English messages and run on an English host.

### Logging

Logging is console-only through `Log` (`os.Logger`, subsystem `com.meercast`).

- Log structured flow events from models, async handlers, and Jellyfin/session boundaries. Do not log from SwiftUI `body`.
- Use stable event names such as `quick_connect.started` or `play.next_media_ready`, with details as key-value pairs.
- Errors in details are described by `Log.describe`, in English: the failure's kind and code (`HTTP 401`, `KeychainError` status with Security's message, a `DecodingError` coding path, the `NSError` domain and code, which covers `URLError`), a `MeercastError`'s English text, never a payload or the localized message shown to the user.
- `Log.format` redacts values whose keys contain token/secret/payload/uri/url and shortens id-like keys (`…Id`, `…Ids`). Never log access tokens, Quick Connect secrets, stored payloads, playback URLs, full server URLs, or full Jellyfin ids.
- Logs are diagnostic only and must not affect behavior.
- `Log.info` is compiled out of release builds (it fires on per-tick playback paths); `warn`/`error` always emit.

## Testing

Tests live in `MeercastKit/Tests/MeercastKitTests` and use Swift Testing (`@Suite`, `@Test`, `#expect`).

- Test observable behavior: model state, persisted documents, and the wire contract, not private helpers.
- Never hit a real Jellyfin server from tests. `MockJellyfin` fakes the HTTP boundary through a `URLProtocol`: each instance owns a unique host, so suites run in parallel through one `URLSession`; unrouted requests fail with status 599. Handlers run off the shared custom-protocol loader thread, so a handler that blocks to order events in one test does not stall the others. Assert requests from `mock.requests(...)` (query values, headers, JSON bodies). Write response fixtures as raw Jellyfin-shaped JSON (`item(...)`, `items(...)`) so decoding is exercised against the wire format.
- Inject `MemorySecureStorage` and a per-test `UserDefaults` suite (`SessionFixture`); never touch the real Keychain. Assert persisted documents by decoding them and checking fields, not exact JSON strings.
- Models are `@MainActor`; mark their suites `@MainActor` and use `eventually { … }` for state driven by background work (polling, network).
- Keep timing deterministic with injected durations (`ServerSetupModel(pollInterval:pollTimeout:)`), and inject discovery (`ServerSetupModel(discover:)`). `ServerDiscoveryTests` exercise the real socket path against a loopback responder.
- The app target has no unit tests; keep it thin so it does not need them. Verify UI changes by running the app on an iPhone and an Apple TV simulator.

## Commands

- Install tools: `mise install` (XcodeGen).
- Generate the Xcode project: `xcodegen generate` (rerun after editing `project.yml` or adding/removing files in `Meercast/`).
- Test: `swift test --package-path MeercastKit`
- Lint: `swift format lint --strict --recursive Meercast MeercastKit`
- Format: `swift format -i -r Meercast MeercastKit`
- Build: `xcodebuild build -project Meercast.xcodeproj -scheme Meercast -destination 'generic/platform=iOS Simulator'` (or `tvOS Simulator`)
- Run: open `Meercast.xcodeproj` in Xcode and run the `Meercast` scheme on an iPhone, iPad, or Apple TV destination.
- TestFlight: run the `TestFlight` workflow (`.github/workflows/testflight.yml`) from the Actions tab; it is manual only and uploads the iOS and tvOS builds. The build number is the workflow's run number plus 3 (App Store Connect rejects a number it has seen, and 3 was the last build uploaded by hand), so `CURRENT_PROJECT_VERSION` in `project.yml` is only the local default; `MARKETING_VERSION` matches the App Store Connect version and is raised by hand. The archive is built with `CODE_SIGNING_ALLOWED=NO`, because signing it needs a development profile, which fails for tvOS while the team has no registered Apple TV ("Your team has no devices"); `xcodebuild -exportArchive -allowProvisioningUpdates` then signs it for distribution with a cloud-managed certificate and uploads it (`.github/ExportOptions.plist`). It authenticates with an App Store Connect team API key (Admin role) from the repository secrets `APP_STORE_CONNECT_KEY` (the `.p8` contents), `APP_STORE_CONNECT_KEY_ID` and `APP_STORE_CONNECT_ISSUER_ID`. The same two commands work from a Mac signed in to team `2QECHVMRS3` in Xcode › Settings › Accounts, without the key flags.

## Editing Guidance

- Keep changes scoped. This repo is intentionally compact.
- Put logic in `MeercastKit` and keep the app target to views and AVFoundation glue.
- Use platform conditionals (`#if os(tvOS)` / `#if os(iOS)`) only where the platforms genuinely differ (input, player chrome, keyboard), not for layout tweaks the system already adapts.
- If you add a source file to `MeercastKit`, add its tests in `MeercastKitTests`.
- Commit messages follow Conventional Commits (e.g. `feat:`, `fix:`, `chore:`, `test:`, `docs:`, `refactor:`), but must not include a scope: use `type: description`, never `type(scope): description`.
