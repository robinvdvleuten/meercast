# Architecture

## Build and target

- `project.yml` is the XcodeGen spec and source of truth (`Meercast.xcodeproj` and `Meercast/Info.plist` are generated and gitignored).
- Single tvOS app target (`platform: tvOS`, deployment target tvOS 18, bundle id `com.wbstrnts.meercast`, team `2QECHVMRS3`, automatic signing).
- The App Store Connect name is "Meercast for Jellyfin"; the home-screen display name (`CFBundleDisplayName`) stays `Meercast`.
- The Keychain service and `os.Logger` subsystem remain `com.meercast` (internal identifiers, not the bundle id).

## `MeercastKit/`

Local Swift package holding all domain logic, persistence, Jellyfin networking, and `@Observable` screen models. Declares `tvOS` and `macOS` (the macOS target exists solely so `swift test` runs without a simulator).

- `Log.swift`: structured console logging (`Log`), redaction, `LogDescribableError`, `MeercastError`, `NoTaggedMediaError`, `JellyfinHTTPError`, and `errorMessage`. See [logging.md](logging.md).
- `Motion.swift`: shared motion constants (`Motion`), Reduce Motion policy (`MotionPolicy`), and `BackdropLayers` (keeps the last settled backdrop underneath until a newer request finishes dissolving in).
- `LaunchIdent.swift`: pure state machine for the cold/warm launch ident (`LaunchIdent`): eligibility (skips for Reduce Motion, devices without hardware HEVC decoding such as Apple TV HD, and VoiceOver/Switch Control), warm-launch replay (`warmLaunchAway` = 1 hour, never while the player is up), audio fade vs. stop (`fadesAudio`), input gating until audio hand-back (`allowsInput`), and stall deadlines (`firstFrame`, `end`).
- `Resources/Localizable.xcstrings`: Kit string catalog. See [localization.md](localization.md).
- `Jellyfin/`:
  - `JellyfinAPI.swift`: `hasServerUrlScheme`, `normalizeServerUrl`, immutable `JellyfinAPI` HTTP transport, and `Query` builder. See [jellyfin-client.md](jellyfin-client.md).
  - `Models.swift`: Codable Jellyfin wire models (PascalCase keys) and `PlaybackInfoDto.queryItems`.
  - `ServerSetupAPI.swift`: unauthenticated setup endpoints (`ServerDetails`, `PublicUser`, Quick Connect, token revocation, user image URL).
  - `ServerDiscovery.swift`: local UDP broadcast discovery (`ServerDiscovery`, `DiscoveredServer`, `DiscoveryResult`). See [sessions.md](sessions.md).
  - `DeviceProfile.swift`: `AVPlayer` `DeviceProfile`, `progressiveDirectPlayContainers`, and `deviceDecodesHEVC()`.
  - `BitrateMeasurement.swift`: local-network host detection (`isLocalNetworkHost`) and `/Playback/BitrateTest` probing.
  - `JellyfinClient.swift`, `JellyfinClient+Playback.swift`, `JellyfinClient+Mapping.swift`: authenticated `JellyfinClient` actor (queue selection, series resolution, playback negotiation, segments, trickplay, playstate reporting, DTO mapping).
- `Playback/`:
  - `PlaybackTypes.swift`: shared value types (`CurrentMedia`, `PlayMethod`, `PlaybackTrack`, `PlaybackOptions`, `MediaSegment`, `TrickplayManifest`, `TrickplaySheet`, `PlaybackSource`).
  - `PlaybackCandidateRanker.swift`: pure queue ranker with strongly-typed `Comparable` rank keys (`CandidateRankKey`) and `explainPlaybackRanking`. See [playback-and-queue.md](playback-and-queue.md).
  - `PlaybackTimeline.swift`: pure evaluator for skippable segments, Up Next windows, countdowns, and credits auto-advance.
  - `PlaystateReporter.swift`: internal `PlaystateReporting` protocol and serialized playstate reporting per source (at-most-once stop).
  - `PlayerEngine.swift`: `@MainActor` `PlayerEngine` protocol and `PlayerEngineEvent` stream driven by `PlaybackModel`.
  - `PlayerDriverLogic.swift`: pure track-option matching (`mediaOptionIndex`) and play/pause forwarding deduplication (`PlayStateForwarding`).
  - `TrickplaySheetCache.swift`: generic in-memory LRU cache (default capacity 3; a 10 × 10 sheet at 320 px decodes to ~23 MB) with on-demand loading and cancellation. No disk cache.
  - `PreviewModel.swift`, `PlaybackModel.swift`: screen orchestration for preview and playback.
  - `PlayerControlsModel.swift`: deterministic player controls visibility, auto-hide deadline, Menu handling, and scrub stepping/acceleration (`skipSeconds`, `holdStepInterval`). See [tvos-interaction.md](tvos-interaction.md).
- `Session/`:
  - `SecureStorage.swift`: `SecureStorage` protocol, `KeychainStorage`, `KeychainError`, and stable `loadOrCreateDeviceId`.
  - `SessionStorage.swift`: `@MainActor` persistence for Keychain sessions and `UserDefaults` queues/recent servers.
  - `SessionModel.swift`: `SessionModel` and runtime `ActiveSession`.
  - `ServerSetupModel.swift`: setup, discovery filtering (`availableDiscoveredServers`), and Quick Connect polling state machine. See [sessions.md](sessions.md).

## `Meercast/`

Thin tvOS app target containing SwiftUI views and AVFoundation/UIKit glue. Views render model state and dispatch actions; domain decisions live in `MeercastKit`. File dependencies form a strict DAG:

- `AVSupport.swift`: shared `AppAudioSession` (switching between `.playback`/`.moviePlayback` and `.ambient` for the ident) and `PlayerLayerView` (`AVPlayerLayer`-backed `UIView`).
- `ImageLoader.swift`: dedicated artwork `URLSession`/`URLCache`, off-main-actor ImageIO decoding (`decodedCGImage`, shared with trickplay), in-flight coalescing, decoded `CGImage` `NSCache`, and prefetching.
- `Motion.swift`: SwiftUI `EnvironmentValues.motion`, shared animations/transitions (`motionFocusSnap`, `motionQuick`, `motionControlFade`, `motionStandard`, `motionFade`, `motionCrossFade`, `motionFill`, `motionSwap`, `motionMove`), and modifiers (`entranceGroup`/`entrance`, `matchedArtwork`, `shimmer`, `numericTextTransition`, `interpolateTextTransition`). Views use these instead of literal durations or inline Reduce Motion checks.
- `PlayerDriver.swift`: `PlayerEngine` conformance wrapping one persistent `AVPlayer`. See [playback-and-queue.md](playback-and-queue.md).
- `Theme.swift`: colours (`Theme.background` backed by `LaunchBackground`), fonts, layout metrics, `ArtworkImage`, `BackdropImage`, `TitleArtwork`, `BrandMark`, `UserAvatar`, `MediaMetadataLine`, `ResumeProgressRow`, `ActionLabel`, button styles (`primaryActionStyle`, `secondaryActionStyle`, `SelfFocusedButtonStyle`), and `StatusRow`. Brand accent is coral `#FF6B4A` (`AccentColor`); use `Color.accentColor` or the default tint rather than literal colours.
- `PlayerOverlays.swift`: player SwiftUI leaf components (`PlayerFocus`, `PlayerStatusView`, `PlayerActionsView`, `UpNextTile`, `UpNextCompactCard`, `CountdownRing`, `TrackMenuSections`, `TransportTitle`, `TransportBar`, `ScrubPreview`, `TimeFormat`).
- `PlayerView.swift`: `playerPresentation` (`.fullScreenCover` + `PlayerIsUpKey`), `PlayerScreen` (owns `PlayerDriver` and `PlaybackModel`, prefetches Up Next artwork, runs `playback.stop()` and `onSignInRequired` once on dismissal), `TVPlayerViewController` (`PlayerLayerView`, background pause, `AVDisplayManager` display mode matching, scrub/Menu gestures, `TrickplaySheetCache<CGImage>`), `TVPlayerControls`, and shared view-layer `PlayerInteractionState`.
- `LaunchIdentView.swift`: `LaunchIdentOverlay`, `IdentPlayer` (muted `AVPlayer` + `AVAudioPlayer` sting), and `LaunchIdent` UIKit helpers (`current(_:)`, `isAssistiveTechnologyRunning`).
- `SetupView.swift`: stepped onboarding (server URL field with live hint, recent/network servers, profile grid, Quick Connect code + countdown).
- `PreviewView.swift`: full-bleed hero with dissolving backdrop, `TitleArtwork`, metadata, resume progress, Play/Resume + Shuffle, avatar account menu, loading skeleton, empty-library guidance, and sign-in/retry error states.
- `MeercastApp.swift`: app entry (holds `LaunchIdent` on `App` so scene recreation never replays a cold ident; configures `.playback` audio session) and `RootView`, which derives routing directly from `sessions.session` (cutting without cross-fade), tracks background duration for warm ident replay, gates input until `ident.allowsInput`, and applies `.symbolEffectsRemoved(motion.reduceMotion)`.
- `Localizable.xcstrings`: app string catalog. See [localization.md](localization.md).

## Assets and privacy manifest

- `Assets.xcassets`: `Logo` (folded M artwork), `App Icon & Top Shelf Image` brand assets (navy `#03052E` back layer + logo front layer), `AccentColor` (`#FF6B4A`), and `LaunchBackground` (`#08080A`, matching `Theme.background` and the launch ident's first and last frames).
- `Ident/`: `ident-landscape.mp4` (3840×2160 HEVC `hvc1`, 2.8 s at 30 fps, SDR Rec.709; must match `Motion.identLength`) and `ident-sting.m4a` (AAC-LC stereo 48 kHz, 2.8 s; Freesound 827121 "Minimalist news transition" by xkeril, CC0). Bundled as resources in `project.yml`.
- `PrivacyInfo.xcprivacy`: declares no tracking and no collected data (traffic goes only to the user's Jellyfin server). Only required-reason API is `UserDefaults` (`CA92.1`, app's own data in `SessionStorage`). Declare any new required-reason API here in the same diff.
