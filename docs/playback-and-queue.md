# Playback and queue

## Player architecture and audio session

- Playback runs in `TVPlayerViewController` (`AVPlayerLayer` + SwiftUI controls; see [architecture.md](architecture.md)). Preview stays lightweight: it never creates a player, preflights a stream, or reports playstate. Once preview loads or refreshes a suggestion, it starts `JellyfinClient.prepareForPlayback()` (fire and forget) so Play reuses the bitrate measurement.
- `PlaybackModel` (in `MeercastKit`) orchestrates source resolution, ranked next lookup, segments, trickplay, playstate serialization (`PlaystateReporter`), timeline evaluation (`PlaybackTimeline`), queue context persistence, and drives a non-optional `PlayerEngine`.
- `PlayerDriver` (app target) conforms to `PlayerEngine` using one persistent `AVPlayer` per playback screen: swaps items via `replaceCurrentItem` (never recreating the player, avoiding overlapping Jellyfin HLS transcodes), seeks to `resumePositionSeconds` once ready, applies manifest subtitle selection (`PlaybackSource.requiresManifestSubtitleSelection` + `mediaOptionIndex`), attempts in-place native audio/subtitle selection on direct-play containers, watches item failures for the item's entire lifetime (`status` and `failedToPlayToEndTime`, reported once), and emits `PlayerEngineEvent` back to `PlaybackModel`. Items carry no `externalMetadata`.
- **Audio session**: configured for `.playback` / `.moviePlayback` with no background mode. Only the launch ident's `AVAudioPlayer` sting borrows the session as active `.ambient` (mixing with other apps' audio) and hands it back deactivated and restored to `.playback` / `.moviePlayback` on every end (ramping down with `setVolume(0, fadeDuration:)` when cut short). Input stays disabled until that hand-back finishes.
- **Background & disabled platform features**: `TVPlayerViewController` pauses `driver` on `didEnterBackgroundNotification` (a bare `AVPlayerLayer` does not auto-pause) and does not resume on return. Now Playing, Control Center/Remote app controls, Siri voice commands, swipe-down info panel, Picture in Picture, AirPlay external playback (`allowsExternalPlayback = false`), and background playback stay disabled unless explicitly requested. `AVPlayer` keeps the display awake while playing.
- **Display mode matching**: `TVPlayerViewController` watches `player.currentItem`, loads `asset.load(.preferredDisplayCriteria)`, and assigns it to `window.avDisplayManager.preferredDisplayCriteria` while that item remains current. Previous criteria stay until the new item's load completes so consecutive same-format items do not switch modes twice; nil item, load failure (`video.display_criteria_unavailable`), and dismissal reset it to `nil`. **Unverified on hardware**: the simulator does not switch display modes, so verify on a real Apple TV with Match Content enabled.

## Source selection, device profile, and bitrate

- Source preference: Jellyfin direct play (progressive `mp4`/`m4v`/`mov`), then direct stream, then HLS transcode. Direct sources authenticate via `AVURLAssetHTTPHeaderFieldsKey` headers (never tokens in URLs); Jellyfin's transcoding URL carries its own api key and resolves against the server base URL including base path.
- **Device profile (`DeviceProfile.swift`)**:
  - Offers HLS in fMP4 (`h264,hevc`) first because Apple HLS only carries HEVC in fMP4; H.264 stays first because Jellyfin encodes to H.264 when it cannot remux. HLS in TS (`h264`) stays second for media Jellyfin flags as needing maximum compatibility.
  - Text subtitles request TS only: Jellyfin 12.4 offsets them by 10 s for TS segments, making them 10 s late in fMP4 (costs a re-encode for HEVC; drop once supported servers emit `VttTimestampMapMpegts`).
  - Codec conditions exclude formats `AVPlayer` plays silently without reporting failure (the clock runs over a black screen or audio only): 10-bit H.264 and `hev1`-tagged HEVC. Always visually verify video output when changing the profile or recovery.
  - HEVC is advertised only when `VTIsHardwareDecodeSupported` reports support (simulator always counts as capable because it decodes HEVC through the host).
- **Bitrate measurement (`BitrateMeasurement.swift`)**: local-network hosts (`isLocalNetworkHost`: RFC 1918 IPv4, loopback, link-local, IPv6 ULA, `.local`, single-label hostnames) skip probing and use 120 Mbps immediately. Remote servers probe `GET /Playback/BitrateTest` with growing sizes until below threshold, apply 0.7 headroom, and clamp to 1–120 Mbps. Measurements cache for 10 minutes per client, share concurrent callers, and fall back to 120 Mbps on failure.

## Tracks and failure recovery

- Jellyfin picks default streams from user preferences (`DefaultAudioStreamIndex`, `DefaultSubtitleStreamIndex`; negative subtitle index means off). Because Jellyfin only returns `TranscodingUrl` once direct play is disabled, `playbackSource` performs a second `PlaybackInfo` request when preferred tracks cannot direct-play (keeping the direct source if that fails). `PlaybackOptions.SubtitleSelection` isolates Jellyfin's `-1` wire sentinel inside `JellyfinClient`, and `selectTracks(mediaSourceId:audio:subtitle:)` always pairs `mediaSourceId` with stream indexes.
- During playback, `PlaybackModel.selectAudioTrack` / `selectSubtitleTrack` first try in-place native selection via `PlayerEngine` (`AVMediaSelectionGroup`) for embedded audio and embedded text subtitles (or subtitles off) on direct-play sources, updating the active source and reporting progress with zero reload. External/image subtitles or unmatched tracks fall back to HLS at the current position. In HLS, text subtitles are selected via `mediaOptionIndex` (`DisplayTitle`, falling back to normalized ISO language codes); image subtitles are burned in by the server. Start and progress reports carry the active track indexes so Jellyfin remembers choices; the app persists no track preferences.
- **Failure recovery (`PlaybackModel.playerFailed`)**: retries from the stopped position. If the source played at least `provenPlaybackSeconds` (10 s), retry the same options (likely a dropped connection). Otherwise climb per item while keeping current tracks: direct → HLS → HLS without audio stream copy (fixes `-12971` copied-audio rejections cheaply) → HLS without video stream copy → show error with Try Again (`retry()`). Each failed source reports stop with `Failed=true`. `PlaybackOptions` resets per item.
- **Prefetch**: once within the Up Next window and `nextMedia` is known, `PlaybackModel` prefetches its `PlaybackSource` once (best-effort) and consumes it on advance, without creating a second player.

## Playstate, trickplay, segments, and Up Next

- **Playstate (`PlaystateReporter`)**: keyed by current source — start when ready (with `resumePositionSeconds`, `PlayMethod`, and tracks), progress on reporting ticks and play/pause changes, and stop at most once on leaving the source. Serialized through one async chain so stop never overtakes start; failures are logged and never affect playback.
- **Trickplay**: loaded once per `mediaSourceId` (best-effort) via `JellyfinClient.trickplayManifest`; track switches keep the manifest, item changes clear it and cancel in-flight lookups. `TrickplayManifest.tile(at:)` maps position to clamped thumbnail index, sheet, and crop rect; sheets load on demand via `TrickplaySheetCache` while scrubbing.
- **Media segments**: `GET /MediaSegments/{itemId}` (Jellyfin 10.10+, `Intro`/`Recap`/`Outro`), loaded best-effort per item. Inside an `Intro` or `Recap`, `skipPrompt` offers "Skip Intro" / "Skip Recap" to `endSeconds`.
- **Credits & Up Next (`PlaybackTimeline`)**:
  - Credits are an `Outro` ending within `creditsEndToleranceSeconds` (10 s) of known duration (detected outros end within 5 s of the end or ≥ 15 s before it). An `Outro` with more item after it offers "Skip Credits" and never auto-advances. Unknown duration means no outro counts as credits.
  - Up Next opens during credits (10 s countdown `creditsCountdownSeconds` → finish item and advance, shown as `UpNextTile` with Play Now and Watch Credits), or otherwise during the final 30 s (`UpNextCompactCard`, countdown = time remaining, advances at natural end), only when `nextMedia` exists.
  - Watch Credits hides Up Next and stops the countdown for that item; natural end still autoplays.
  - While scrubbing (`PlaybackModel.scrubbingChanged(true)`), the countdown is hidden and credits do not auto-advance; ending the scrub resumes counting from the real position. Natural end still advances during a scrub.
  - Pressing Up Next during credits finishes the item (updates completed history, clears `lastActive`); pressing it earlier interrupts and keeps `lastActive`.

## Queue selection and ranking

- Keep Jellyfin calls and source resolution in `JellyfinClient`; keep all candidate ordering in pure `PlaybackCandidateRanker.swift` (`PlaybackQueueContext` carries hard exclusions `excludeItemIds`/`excludeSeriesIds` and soft recency demotions `recentItemIds`/`recentSeriesIds`; `explainPlaybackRanking` dumps ranked keys and excluded items). Never filter or reorder candidates in views or models.
- Preview ranks once into `ActiveSession.currentMedia`; play consumes it without reranking. Play ranks the next item using the active item as context.
- Persist only lightweight per-user `QueueContext`: `lastActiveItemId`, `recentCompletedSeriesIds` (5 deep), and `recentCompletedItemIds` (25 deep, natural end / credits finish only). `lastActiveItemId` is set only when partially watched (on pause or non-natural leave, deduplicated per item until natural end resets it); leaving playback mid-item writes the position back to in-memory `currentMedia`.
- **Startup order**:
  1. First tagged Continue Watching item that is partially watched (`PlaybackPositionTicks > 0` and `Played != true`), including untagged episodes of a tagged series. Does not prefetch the queue page.
  2. Persisted `lastActiveItemId` hint (fetched in parallel with the queue page; queue page is awaited only on fallback and cancelled on hit), accepted only if still tagged (directly or via its series) and partially watched (`Played != true`).
  3. Ranked tagged queue page (`includeItemTypes=Series,Movie,Video,MusicVideo,Trailer`, `sortBy=Random`, `limit=100`, no `mediaTypes=Video` so `Series` units get equal weight to movies; falls back to directly tagged `Episode`s if no top-level unit is tagged).
- **Series resolution**: fetches `/Shows/{seriesId}/Episodes` (task-cached per client, failures evicted, invalidated per series on playback start/stop, cleared on foreground refresh). Picks a partially watched episode (`Played != true`) first; else computes furthest progress (`Played == true` or `PlaybackPositionTicks > 0` — never `PlayCount`/`LastPlayedDate`, which Jellyfin bumps on start) on the full episode list before dropping `excludeItemIds` (so Up Next advances forward from the current episode instead of jumping back to earlier unwatched episodes), and picks the first eligible unplayed episode after it; fully watched series fall back to the ranker. Series with no eligible episodes are skipped.
- **Preview refresh, retries, and Shuffle (`PreviewModel`)**:
  - Foreground return refreshes suggestions ≥ 15 min old (`refreshIfStale`), clearing the series cache first (keeps current suggestion on failure except 401; retries failed lookups; never runs while player is up).
  - Fast connection failures (`cannotConnectToHost`, `cannotFindHost`, `dnsLookupFailed`, `networkConnectionLost`, `notConnectedToInternet`) retry after 2 s and 4 s behind the skeleton; timeouts and HTTP errors show immediately.
  - `Shuffle` replaces in-memory `currentMedia` with `rankedNextMedia` (never persists queue context or starts playback), excluding skipped item/series ids for the rest of the preview. On pool exhaustion it wraps once (resetting exclusions to just current item/series); a second empty result shows "No other meercast video found."
- **Deterministic ranking order (`CandidateRankKey`)**:
  1. Unfinished/resumable items (`PlaybackPositionTicks > 0` and `Played != true`).
  2. Strip queue filter tag `meercast` from `sequenceTags` before grouping.
  3. Within a shared-sequence unit: play history first (unwatched before watched), then continue the most recently watched series before starting another in that tag group.
  4. Next series in a sequence group: earliest remaining `PremiereDate`.
  5. Within a series: `ParentIndexNumber`, then `IndexNumber`, then `PremiereDate`, then sample order.
  6. Unit-head item recency (`recentItemIds`, most-recent-last, never applied inside a series' episode order).
  7. Unit-head series recency (`recentSeriesIds`, most-recent-last, non-nil `SeriesId` only, except shared-sequence continuation).
  8. Never-played items (`LastPlayedDate` missing or unparseable; `JellyfinDate` parses 7-digit fractional seconds).
  9. Least-recently-played items.
  10. Shared-sequence ordering tiebreaker (tags on >1 candidate form a group ordered by first sample index).
  11. Original sample order for all remaining ties.

Do not add Jellyfin Next Up endpoints, other random/shuffle paths, remote-control playback, or full queue persistence unless explicitly requested.
