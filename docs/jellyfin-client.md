# Jellyfin client

## Transport and identity

- All Jellyfin API HTTP goes through `JellyfinAPI` using `URLSession`; only `MeercastKit` talks to Jellyfin APIs (remote artwork decoding in `Meercast/` uses `ImageLoader`'s dedicated artwork `URLSession`).
- Arrays are sent as repeated query parameters; request bodies declare explicit PascalCase `CodingKeys` in `Models.swift`; non-2xx responses throw `JellyfinHTTPError`.
- API requests time out after 15 idle seconds (`JellyfinAPI.requestTimeout`) so unreachable servers fail quickly; media streams go through `AVPlayer` and do not use this timeout.
- Plain-HTTP servers rely on `NSAllowsLocalNetworking` (IP addresses, `.local`, and single-label hostnames only). Multi-label plain-HTTP hosts fail with `URLError.appTransportSecurityRequiresSecureConnection` (-1022), which `errorMessage` explains. Do not loosen ATS settings.
- `DeviceId` is a stable app-install UUID in Keychain (`meercast.jellyfin.deviceId`, `loadOrCreateDeviceId`) with no per-launch fallback; clearing sessions never deletes it.
- The `MediaBrowser` header sends `Client="Meercast"` and `Device="Meercast on Apple TV"` (`UIDevice.current.model`, resolved on `@MainActor`; plain `Meercast` on macOS tests). Never read the user-assigned device name (requires an entitlement).
- `SessionModel.makeAPI(serverUrl:accessToken:)` is the single factory for constructing `JellyfinAPI` instances with device identity and `URLSession`.

## Authenticated surface (`JellyfinClient`)

Created per `ActiveSession` and bound to its `JellyfinAPI` and `userId`:

- `startupMedia(lastActiveItemId:recentItemIds:recentSeriesIds:)`
- `rankedNextMedia(after:context:)`
- `playbackSource(for:options:)`, `prepareForPlayback()`
- `discardCachedSeriesEpisodes()`
- `mediaSegments(itemId:)`
- `trickplayManifest(itemId:mediaSourceId:preferredWidth:)`, `trickplaySheet(_:)`
- `reportPlaybackStarted`, `reportPlaybackProgress`, `reportPlaybackStopped`

Requests whose items can become `CurrentMedia` (queue page, item lookup, Continue Watching, series episodes) share `itemDetailQuery`, and playable video lists add filters through `meercastItemQuery` rather than duplicating `fields`/`enable*`/`includeItemTypes` per call.

## Field requests

Whenever app code reads optional Jellyfin metadata, request it explicitly on the existing endpoint rather than via a follow-up call:

- `Tags` requires `fields=Tags` (a server-side `tags` filter selects items without returning `Tags`).
- `UserData` requires `enableUserData=true`.
- `Overview` requires `fields=Overview` (`ProductionYear`, `OfficialRating`, and `CommunityRating` return without a field flag).
- Preview images require `enableImages=true`, `enableImageTypes=Primary,Backdrop,Logo`, and `imageTypeLimit=1` (an episode's inherited `ParentLogo*` and `ParentBackdrop*` only return for listed types). Only build URLs when a tag is present.
- `Trickplay` requires `fields=Trickplay` (Jellyfin 10.9+), fetched on its own `GET /Items?ids=` call (`enableImages=false`) once the playing `mediaSourceId` is known so queue/episode pages stay small. Match `mediaSourceId` by normalized GUID (Jellyfin omits dashes), pick the width closest to `TrickplayManifest.preferredWidth` (320; wider on a tie), and fetch sheets from `GET /Videos/{itemId}/Trickplay/{width}/{index}.jpg?mediaSourceId=…` via `JellyfinAPI.imageData` (`Accept: image/*`, header auth only).

Add request-shape membership tests (`values("fields").contains("Tags")`) in `JellyfinClientTests` whenever a helper depends on optional fields or flags.

## Startup resume eligibility

- Continue Watching (`/UserItems/Resume`) is the first startup source for partially watched (`PlaybackPositionTicks > 0` and `Played != true`) `meercast` items.
- Startup resume and `lastActive` validation may qualify an untagged episode through its series: batch-fetch those series ids with `includeItemTypes=Series`, `tags=meercast`, and `fields=Tags`. This is a narrow startup rule, not general inherited tag behavior for ranking or browsing.
- Investigate live selection mismatches against the item id, endpoint, requested fields, and returned metadata before changing ranking logic.
