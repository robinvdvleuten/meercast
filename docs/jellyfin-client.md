# Jellyfin client

## Architecture

- All Jellyfin API HTTP goes through `JellyfinAPI` with `URLSession`; only `MeercastKit` talks to Jellyfin APIs (remote artwork decoding in the app target uses `ImageLoader`'s dedicated artwork `URLSession`). Arrays are sent as repeated query parameters; request bodies declare explicit PascalCase `CodingKeys` in `Models.swift`; non-2xx responses throw `JellyfinHTTPError`. API requests time out after 15 idle seconds (`JellyfinAPI.requestTimeout`) so an unreachable server is reported quickly; media streams go through `AVPlayer` and do not use it.
- Plain-http servers work through `NSAllowsLocalNetworking`, which only covers IP addresses, `.local` names and single-word hostnames; `http://jellyfin.lan` fails with `URLError.appTransportSecurityRequiresSecureConnection` (-1022), which `errorMessage` maps to a message saying so. Do not loosen the ATS settings.
- Jellyfin `DeviceId` is a stable app-install UUID stored in the Keychain under `meercast.jellyfin.deviceId` (`loadOrCreateDeviceId`). There is no per-launch fallback: if it cannot be stored, setup/restore fails with "Unable to load the Jellyfin device identity." Clearing sessions never deletes it. The `Client` sent to Jellyfin is `Meercast`; the `Device` is `Meercast on Apple TV` (`JellyfinAPI.currentDeviceName()`, from `UIDevice.current.model`, resolved on the main actor when a model builds the api and stored as a plain string; plain `Meercast` on macOS tests), so the server's device list tells installs apart. Never the user-assigned device name, which needs an entitlement.
- Quick Connect is a device login, not a public-user API parameter; selected-user matching is app-level validation in `ServerSetupModel`.
- `ServerSetupModel` owns the setup state machine. Polling is one cancellable `Task`; cancel, failure, and view disappearance all go through `stopPolling()`, and the loop checks cancellation after every await. Do not add timers or run-id counters.
- Whenever a Quick Connect token is intentionally discarded (user mismatch, cancelled mid-auth, session-save failure), revoke it server-side with `JellyfinAPI.revokeAccessToken` (`/Sessions/Logout`). Quick Connect never stores the token on the setup api, so it is applied just for the revocation call. Revocation is best-effort (logged, never thrown).
- The authenticated surface is the `JellyfinClient` actor, created per `ActiveSession` and bound to its api and user id: `startupMedia`, `rankedNextMedia(after:context:)`, `playbackSource(for:options:)`, `mediaSegments(itemId:)`, `trickplayManifest(itemId:mediaSourceId:preferredWidth:)`, `trickplaySheet(_:)`, `reportPlayback{Started,Progress,Stopped}`. Every request whose items can become `CurrentMedia` (queue page, item lookup, Continue Watching, series episodes) shares `itemDetailQuery`, and item lists add their filters through `meercastItemQuery`, rather than duplicating `fields`/`enable*`/`includeItemTypes` per call.

## Field requests

If app code reads optional Jellyfin metadata, the request must explicitly ask for it:

- Reading `Tags` requires `fields=Tags`. A server-side `tags` filter selects items but does not return `Tags`.
- Reading `UserData` requires `enableUserData=true`.
- Reading `Overview` requires `fields=Overview`. `ProductionYear`, `OfficialRating`, and `CommunityRating` are returned without a field flag.
- Reading preview image metadata requires the relevant image options (`enableImages`, `enableImageTypes`, `imageTypeLimit`). Image tags, including an episode's inherited `ParentLogoItemId`/`ParentLogoImageTag` and `ParentBackdrop*`, only come back for the types listed in `enableImageTypes` (`Primary`, `Backdrop`, `Logo`). URLs are only built for images that have a tag.
- Reading `Trickplay` requires `fields=Trickplay` (Jellyfin 10.9+). It is `{ mediaSourceId: { width: TrickplayInfoDto } }`; `trickplayManifest` asks for it on its own `GET /Items?ids=` lookup (with `enableImages=false`) once the playing source is known, because it is keyed by the media source `PlaybackInfo` picks and carrying it on every queue and episode page would cost far more. It matches the source by GUID (Jellyfin writes them without dashes), takes the width closest to `TrickplayManifest.preferredWidth` (320, Jellyfin's default; the wider on a tie), and has no manifest when nothing is usable. Sheets come from `GET /Videos/{itemId}/Trickplay/{width}/{index}.jpg?mediaSourceId=…` through `JellyfinAPI.imageData` (`Accept: image/*`), authenticated by the `Authorization` header like every call, never a token in the URL; servers without them answer 404.

When the same endpoint can return optional metadata via `fields` or `enable*` flags, request it there instead of adding a follow-up call. Add request-shape tests in `JellyfinClientTests` whenever a helper depends on optional fields or flags, asserting membership (`values("fields").contains("Tags")`), not exact query strings. Ranking tests must not be changed to compensate for missing API metadata.

Startup resume selection has an extra contract:

- Jellyfin Continue Watching (`/UserItems/Resume`) is the first startup source for partially watched `meercast` items.
- Startup resume and `lastActive` validation may qualify an episode through its tagged series: if a partially watched item lacks the `meercast` tag but has `SeriesId`, batch-fetch those series ids with `includeItemTypes=Series`, `tags=meercast`, and `fields=Tags`; the episode is eligible only when its `SeriesId` is in that result. This is a narrow startup rule, not general inherited tag behavior for ranking or browsing.
- If a live mismatch happens, first compare the selected item id, source endpoint, requested fields, and returned metadata before changing ranking logic.
