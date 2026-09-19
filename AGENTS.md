# Agent Notes

## Non-negotiables

Expo has changed. Before writing Expo or React Native code in this repository, read the exact versioned docs for SDK 56:

https://docs.expo.dev/versions/v56.0.0/

Do not rely on older Expo Router, config, testing, or React Native assumptions.

Before changing Jellyfin integration behavior, verify the installed generated SDK contract instead of relying on memory, endpoint comments, or observed UI behavior:

1. Inspect the generated request type for the endpoint being called.
2. Inspect the generated model type for every response field being read.
3. Inspect generated enums such as `ItemFields` instead of trusting endpoint comment option lists.
4. Check generated request serialization when field/query behavior is unclear.
5. Treat generated endpoint comments as incomplete unless confirmed by the types, enums, or serialized request shape.

## Enforced by tooling

These rules are enforced mechanically; do not restate them as prose elsewhere. CI runs them (`.github/workflows/lint.yml`, `.github/workflows/test.yml`).

- Lint (`npm run lint`):
  - Jellyfin SDK imports are confined to `src/jellyfin/**` (`no-restricted-imports`). App code consumes the client via the factory/hook described under Domain contracts.
  - No direct `console` use outside `src/logger.ts` (`no-console`). Log through `src/logger.ts`.
  - React hook rules (`react-hooks`, including `exhaustive-deps`).
  - Type-aware rules run through the `@typescript-eslint` project service (`projectService: true`, bound to `tsconfig.json`). No unnecessary type assertions (`@typescript-eslint/no-unnecessary-type-assertion`), which covers redundant `as` / `as Href` casts. Any new `.ts`/`.tsx` file must be reachable from `tsconfig.json` includes or lint fails with a project-service parse error.
  - Testing Library hygiene in `**/__tests__/**` (`eslint-plugin-testing-library`): `screen` queries, awaited async queries/utils, `findBy` over `waitFor`+`getBy`, no debugging utilities, and single-assertion `waitFor`.
  - Prettier formatting and import wrapping.
- Type check (`npx tsc --noEmit`): types and Expo typed routes. Regenerate `.expo/types` first (see Commands).
- Tests (`npm test -- --runInBand`): behavior via Jest and React Native Testing Library.

Update this file in the same change whenever a session, queue, playback, routing, persistence, or other architectural/behavioral contract changes.

## Repository Shape

This is a small Expo Router React Native app using Expo SDK 56, React 19.2, and the React Native TVOS package.

- `src/index.ts` is the app entrypoint from `package.json`. It sets up the React Native URL polyfill, then imports `expo-router/entry`.
- `src/app/` contains Expo Router route files only. Do not put shared components, context, styles, helpers, or other non-route modules under `src/app`; Expo Router will treat them as routes and warn if they lack a default screen export.
- `src/app/__tests__/` contains tests for app route components. Keep tests in a sibling `__tests__` directory next to the code they exercise.
- `src/components/` contains shared React components. `FocusableButton` is the standard TV-focusable action button (`variant: "primary" | "secondary"`); focus/press styling comes from the react-native-tvos `Pressable` state callback (`{ focused, pressed }`). Do not track focus in screen-level state (`focusedControl` string keys, `onFocus`/`onBlur` handlers) — use the state callback, inline for non-button pressables (user rows, up-next tile).
- `src/context/` contains shared React context providers and hooks. `src/context/sessionStore.ts` is the React-free session persistence module: it owns the persisted-store types, `valibot` schemas, versioned migrations, and all storage IO behind a `createSessionStorage()` instance (availability probing caches only positive results). Auth lives in SecureStore (`meercast.jellyfin.session`); per-user queue context lives in AsyncStorage (`meercast.jellyfin.queues`) as a single server-scoped document that is ignored when its `serverUrl` does not match the restored session's. `src/context/session.tsx` consumes it and keeps only React state and orchestration; it re-exports the persisted types for consumers.
- `src/theme.ts` owns the responsive design system. `useTheme()` classifies the device as `phone`/`tablet`/`tv` from `useWindowDimensions()` (by the smaller edge so the class is stable across rotation) plus `Platform.isTV`, then returns scaled `colors`/`space`/`radius`/`font` tokens and layout metrics. It also exports `avatarColor`/`avatarInitials` helpers. Device-dependent layout (font sizes, spacing, max widths, `previewCard` direction) is derived from these tokens; do not hard-code raw pixel sizes in screens.
- `src/styles.ts` exposes shared route styles through the `useStyles()` hook (memoised per device class), not a static export. It builds the `StyleSheet` from the current `useTheme()` tokens, so components must call `const styles = useStyles()` during render rather than importing a module-level `styles` object.
- `src/hooks/` contains shared React hooks. `src/hooks/useServerSetup.ts` owns the server setup state machine and Quick Connect polling. Polling is one cancellable async loop driven by an `AbortController` (abortable `sleep`, `signal.aborted` checked after every await); cancellation, unmount, and failure all go through `stopPolling()`/abort. Do not reintroduce timer refs, run-id counters, or self-referencing callback refs to manage the poll lifecycle.
- `src/jellyfin/` contains Jellyfin integration code. `src/jellyfin/client.ts` owns SDK setup and public server info fetching.
- `src/jellyfin/__tests__/` contains Jellyfin helper tests.
- `assets/` contains Expo icons and splash assets.
- `app.json` contains Expo config, including Expo Router and TV config plugins.
- `src/app/_layout.tsx` is the root route layout (`SafeAreaProvider > SessionProvider > MediaProvider > Slot`) and also exports a route `ErrorBoundary` that renders a minimal fallback and logs `app.error_boundary` via `src/logger.ts` (console-only, redacted). It must not change routing/persistence behavior.

## Domain contracts

These contracts encode domain and architectural intent that tooling cannot enforce. Keep them in sync with the code.

### Jellyfin scope and sessions

The current app supports Jellyfin setup, persisted multi-user sessions, preview, and local playback:

- Enter a Jellyfin server URL. The default value is blank, but example servers such as `https://demo.jellyfin.org/stable` or `http://192.0.2.10:8096` are supported. `normalizeServerUrl` defaults a scheme-less host to `https://`, and rejects non-http(s) schemes and unparseable URLs with a human-readable message before any network call.
- Fetch public system info and public users from the entered server.
- Select a public user and start Quick Connect.
- Poll Quick Connect every 2 seconds for up to 5 minutes.
- Authenticate with the Quick Connect secret once the server reports the request as authorized.
- Treat the selected public user as the intended account; reject Quick Connect if the authorized user id does not match the selected user id.

Authentication is persisted with Expo SecureStore as a server-scoped multi-user session store:

1. Store one Jellyfin server URL at a time.
2. Store multiple saved users for that server, keyed by user id.
3. Store the active user id separately from the saved user records.
4. Keep runtime `session` auth-only for the active user: `{ api, user }`.
5. Store lightweight queue context per saved user in AsyncStorage (not in the secure payload): queue data is not secret, changes far more often than tokens, and keeping it out of SecureStore avoids Android size limits and keychain churn. Queue writes are best-effort: failures are logged, never thrown.
6. All mutating storage operations are serialized through a write queue inside `createSessionStorage()`; two read-modify-write cycles can never interleave. `updateQueue` takes a functional updater (`updateQueue(prev => next)`) that runs against the persisted queue, not a render-time snapshot, so concurrent writers cannot clobber each other.
7. Do not persist current media, full queues, playback URLs, or playback state.
8. Do not add backwards compatibility or migrations for old persisted session shapes unless explicitly requested. Versioned migrations in `src/context/sessionStore.ts` are the explicit exception for invalidating stale lightweight queue context while preserving auth.

The restored payload is validated with a `valibot` schema (`PersistedJellyfinSessionStorePayloadSchema`) rather than hand-rolled type guards. The schema enforces a non-empty `serverUrl` and `accessToken`, nullable `activeUserId`, and the cross-field invariant that each `users` map key equals its `userSession.user.Id`. On corrupt JSON, invalid shape, impossible user-map invariants, or unsupported future `schemaVersion`, the stored key is deleted and the app lands on "No session". Valid legacy unversioned stores are treated as schema version 0 and migrated stepwise to `PERSISTED_SESSION_SCHEMA_VERSION` 2. The 0 -> 1 migration preserves auth but resets every saved user's lightweight queue context so stale suggestions are recomputed after the queue-ranking fix. The 1 -> 2 migration moves queue context out of the secure payload: version 1 queues are seeded into the AsyncStorage queue store, then stripped from the secure payload (version 0 payloads seed nothing, since 0 -> 1 already reset them). Successful migrations are written back to SecureStore immediately before hydration and log `session.store_migrated`. The AsyncStorage queue document is validated with its own schema and deleted when invalid.

`Switch user` clears active runtime session/media and returns to auth while preserving saved users. Selecting a saved user activates immediately without Quick Connect. Selecting an unsaved public user still requires Quick Connect once. `Change server` is destructive for the device: it clears all saved users, active session, queue context, media, and setup state.

The session-clear helpers (`clearActiveSession`, `clearAllSessions`) swallow-and-log SecureStore unavailability rather than throwing, so callers can fire them without a floating rejection. They always perform the in-memory clear unconditionally.

Route auth/media guards are declarative: screens return `<Redirect href="…">` during render (after all hooks) when there is no session/media, instead of calling `router.replace` from a `useEffect`. Data-loading effects must not navigate. Tests provide a `Redirect` mock in `src/app/__tests__/utils.tsx` that records `mockRouter.replace(href)`.

Do not add media browsing, library fetching, native prebuild changes, or new persistence surfaces unless explicitly requested.

### tvOS interaction

All user interactions must work with a tvOS remote. Interactive controls need explicit focusability where React Native TV does not infer it reliably, visible focus styling, and sensible preferred focus for the next logical action.

Native text entry on tvOS is sensitive to React rerenders. When using a controlled `TextInput`, keep `onChangeText` and `value` together, but avoid routing every keystroke through broad screen or flow state that rerenders unrelated UI while the native tvOS keyboard is active. Prefer isolating the editable draft in a small component, committing it to shared flow state on submit/end editing or on the action that consumes it. Do not replace native tvOS text entry with a custom keyboard unless explicitly requested. (See Code-pointer notes for the `ServerUrlInput` implementation.)

### Jellyfin client architecture

- Use `@jellyfin/sdk`.
- `axios` is required by the SDK.
- React Native needs URL/URLSearchParams polyfills; this is centralized in `src/index.ts`.
- Jellyfin SDK details stay behind `src/jellyfin/client.ts` (import boundary is lint-enforced; see Enforced by tooling).
- Jellyfin `DeviceId` is a stable app-install ID generated by `expo-crypto` and persisted in SecureStore under the dedicated `meercast.jellyfin.deviceId` key. `createJellyfinApi` stays synchronous and takes `deviceId` explicitly; storage reads happen at async setup/session boundaries. Do not use `expo-application` platform IDs unless explicitly requested, and do not use per-launch/random fallback IDs. If SecureStore is unavailable, fail setup/restore through the existing SecureStore error path rather than creating unstable Jellyfin device identities. Clearing server sessions must not delete this device ID. The device name sent to Jellyfin is `Meercast`.
- Quick Connect is a device-login flow, not a public-user API parameter; selected-user matching is app-level validation.
- Keep server setup UI state and polling orchestration in `src/hooks/useServerSetup.ts`; route components should primarily render state and dispatch actions.
- The authenticated media/playback surface is exposed only through the `createClient(api, userId)` factory in `src/jellyfin/client.ts`. It binds `api`/`userId` and returns the bound methods (`getStartupMedia`, `getRankedQueue`, `getRanked*Media`, `getRanked*PlaybackSource`, `getPlaybackSource`, `reportPlayback*`). The underlying media/playback functions are module-internal; do not re-export them or thread `api`/`userId` through call sites.
- React components consume the client via `useJellyfinClient()` (`src/hooks/useJellyfinClient.ts`), which memoizes `createClient` from the active session and returns `null` when there is no session.
- Auth/setup helpers stay standalone exports (no `userId`): `normalizeServerUrl`, `createJellyfinApi`, `getServerInfo`, `getPublicUsers`, `startQuickConnect`, `pollQuickConnect`, `authenticateQuickConnect`, `clearAccessToken`, `revokeAccessToken`.
- Whenever a Quick Connect token is intentionally discarded (user mismatch, cancelled mid-auth, session-save failure), revoke it server-side via `revokeAccessToken` (`reportSessionEnded`, i.e. `/Sessions/Logout`) instead of only clearing it locally. Quick Connect auth never sets `api.accessToken`, so the token is passed explicitly and applied just for the revocation call. Revocation is best-effort (logged, never thrown) and always clears the local token.
- Share the meercast item-list request shape via the `MEERCAST_ITEM_REQUEST` base constant rather than duplicating `fields`/`enable*`/`includeItemTypes` per helper.

### Jellyfin field requests

If app code reads optional Jellyfin metadata, the request must explicitly ask for it:

- Reading `Tags` requires `fields: [ItemFields.Tags]`.
- A server-side `tags` filter selects matching items but does not return `Tags`; request `ItemFields.Tags` on the item-list request that produces the items being inspected when that endpoint supports it.
- Reading `UserData` requires `enableUserData: true`.
- Reading preview image metadata requires the relevant image options.

When the same endpoint can return optional metadata via `fields` or `enable*` flags, request it there instead of adding a follow-up call just to hydrate that metadata. Follow-up calls remain appropriate for different resources or fields unavailable on the originating endpoint.

Add focused request-shape tests whenever a Jellyfin helper depends on optional fields or flags, and assert the relevant `fields` array when optional fields are required. Ranking tests must not be changed to compensate for missing API metadata.

Startup resume selection has an extra contract:

- Jellyfin Continue Watching is the first startup source for partially watched `meercast` items.
- Resume item tag validation must explicitly request `ItemFields.Tags`.
- Startup resume and `lastActive` validation may qualify an episode through its tagged series: if a partially watched item lacks the `meercast` tag but has `SeriesId`, batch-fetch those series ids with `includeItemTypes: ["Series"]`, `tags: ["meercast"]`, and `fields: [ItemFields.Tags]`; the episode is eligible only when its `SeriesId` is in that tagged series result. This is a narrow startup eligibility rule, not general inherited tag behavior for ranking or browsing.
- If a live mismatch happens, first compare the selected item id, source endpoint, requested fields, and returned metadata before changing ranking logic.

### Playback and queue

Playback is local video playback through `expo-video`. Keep preview screens lightweight: preview metadata should not create a player, preflight HLS, or report Jellyfin playstate.

Play owns one persistent native `expo-video` player and swaps item sources with awaited `replaceAsync`; do not key-remount the player per item. Expo's `useVideoPlayer(source)` recreates its native object when the source argument changes (`useReleasingSharedObject` depends on the parsed source), and key-remounting also tears down the native view. Either pattern can overlap Jellyfin HLS transcodes during autoplay. Create the player with a stable `null` source, call `replaceAsync` for each resolved `PlaybackSource`, set `player.currentTime` from `resumePositionSeconds`, then `play()` only after the replacement and seek target are ready.

AirPlay is allowed on iOS, and active AirPlay playback may continue while the app is backgrounded or the device is locked. Keep `expo-video` background playback enabled in app config, but set `player.staysActiveInBackground` only while `player.isExternalPlaybackActive` is true. Synchronize it through `isExternalPlaybackActiveChange` and reset it during player cleanup so local device playback retains the default pause-on-background behavior. Do not enable general background playback, Picture-in-Picture, or Now Playing notifications unless explicitly requested.

Playable source selection prefers Jellyfin direct play, then direct stream, then HLS transcode fallback in `src/jellyfin/client.ts`. Direct/direct-stream sources use Expo Video request headers for Jellyfin authorization and never put access tokens in playback URLs. `PlaybackSource.contentType` is the Expo Video source hint, while `PlaybackSource.playMethod` is the Jellyfin playstate method; do not infer one from the other.

`PlaybackSource.audioTracks` and `PlaybackSource.subtitleTracks` are descriptive metadata from Jellyfin `MediaStreams` only. The app does not yet expose a track picker, persist track preferences, pass `audioStreamIndex`/`subtitleStreamIndex`, or assign `player.audioTrack`/`player.subtitleTrack`; Expo Video and Jellyfin defaults choose tracks for now. Subtitle support is advertised conservatively through the Jellyfin AVPlayer device profile so native playback can surface compatible tracks when available.

Once `isNearEnd` is true and the ranked next media is known, play prefetches that item's `PlaybackSource` (one `getPlaybackSource` call, best-effort) and consumes it when the item starts instead of a second lookup, so the natural-end and Up Next swaps do not wait on a PlaybackInfo round trip. Prefetching resolves metadata only; the player still receives exactly one `replaceAsync` per item, after the previous session's stop report.

Jellyfin playstate reporting is a separate `playSessionId`-keyed synchronization concern: report start from the session effect body using the source `resumePositionSeconds` and selected `playMethod`, and report stop from its cleanup or natural-end handler. Progress/pause reporting listens to player events and keeps the 10s `timeUpdate` cadence. Keep reporting and native-player source swapping as explicit hook composition in `src/app/play.tsx`; do not hide cross-concern state behind shared boolean refs.

Queue behavior is intentionally split:

- Keep Jellyfin SDK calls and playable-source resolution in `src/jellyfin/client.ts`.
- Keep candidate ordering in the pure `src/playback/PlaybackCandidateRanker.ts` module. Every queue signal flows through its single `PlaybackQueueContext`: hard exclusions (`excludeItemIds`/`excludeSeriesIds`, dropped before any rank key is computed; an empty result signals an exhausted pool, which is what shuffle's wrap-around keys off) and soft recency demotions (`recentItemIds`/`recentSeriesIds`). Do not filter candidates in `src/jellyfin/client.ts`; `explainPlaybackRanking` reports ranked tuples and excluded candidates in one dump.
- Preview and play must use the same shared queue helper. Preview ranks the current item once and stores it in `MediaContext.current`; play consumes that current media and must not rerank it.
- Play may rank the next item using the active current item as context.
- Persist only lightweight user-session queue context, such as the last completed item and series, the recent completed series window (`recentCompletedSeriesIds`, 5 deep), and the recent completed item window (`recentCompletedItemIds`, 25 deep, written on natural end only). Do not persist current media or a full queue.
- Update the ranker tests when changing queue policy; do not bury queue ordering in route components.
- If queue architecture or `PlaybackCandidateRanker.ts` changes, keep this section in sync.

Expected queue behavior:

- On fresh startup, a tagged Jellyfin Continue Watching item wins first when it is partially watched. Partially watched means Jellyfin `UserData.PlaybackPositionTicks > 0`.
- Preview carries Jellyfin `PlaybackPositionTicks` as `resumePositionSeconds`; resumable items show `Resume` and `/play` starts them from that position.
- If Jellyfin Continue Watching has no partially watched `meercast` item, a per-user persisted `lastActive` item id may be used only as a hint. Resolve it fresh through Jellyfin and accept it only if it is still tagged `meercast` and partially watched.
- If neither Continue Watching nor `lastActive` yields a valid item, use the ranked startup policy.
- After the resume miss, the `lastActive` item lookup and the ranked queue page are fetched in parallel (item lookup fired first) and the prefetched queue page feeds the ranked fallback directly; a stale hint must not add a sequential round trip before ranking. The queue page is awaited only on the fallback path: an accepted hint neither waits for the prefetched sample nor fails when that prefetch fails. The resume-hit path stays minimal and does not prefetch the queue page.
- After naturally finishing an episode, startup preview should prefer a different series unless the next candidate is in the same shared-sequence tag as the recent series; shared-sequence runs continue the recent series before starting another series in that tag group.
- The same series remains a fallback when no better candidate exists, and a preferred continuation when it is part of the active shared-sequence run.
- Up Next and natural-end autoplay use the same ranked next candidate. If natural end fires before the next lookup resolves, play records the pending ended item and advances once the next candidate arrives. (See Code-pointer notes for how natural-end and source swapping are composed.)
- Preview `Shuffle` is an explicit user override for a bad initial suggestion. It replaces the in-memory preview media with ranked next media, may skip a partially watched suggestion, and must not persist queue context or navigate to playback. During a preview session, each Shuffle excludes previously skipped item ids and series ids from later Shuffle lookups so repeated presses do not bounce back to earlier suggestions. When the exclusion history exhausts the library (empty ranked result), Shuffle wraps: it resets the exclusions to just the current item/series and retries once, so it cycles instead of dead-ending; only a second empty result surfaces "No other meercast video found." Ranked current and ranked next media resolve the selected series before producing preview/play media: after the broad queue chooses a series candidate, fetch that series' episodes with user data via the TV Shows episodes endpoint (`getTvShowsApi(api).getEpisodes({ seriesId, ... })`, not a recursive `parentId` items query); partially watched episodes win first, otherwise the first unplayed episode after the furthest progressed episode wins (the first episode when nothing is progressed), and only a fully watched series falls back to the ranker. Series progress means `UserData.Played` or a resume position only: Jellyfin bumps `PlayCount`/`LastPlayedDate` on playback *start*, so an episode abandoned early (position reset to 0, never played) must not count as watched. Ranked next media applies its excluded item ids (always including the current item) inside the series page too, so Up Next can never resolve to the currently playing episode; a series left with no eligible episode is skipped for the next ranked candidate. This prevents restarting an in-progress series at episode 1 and does not persist queue context. Series episode pages are cached per client instance (promise-cached, so concurrent callers share one request; failures evict); the cache dies with the client on session change and is invalidated per series when playback starts or stops, since playback changes watch state.
- The tagged queue page is a random server-side sample: `getTaggedVideoQueuePage` requests `sortBy=Random` with a 100-item limit so successive fetches cover the whole tagged library instead of always returning the same first page. This randomized sample is explicitly requested and intentional; it applies only to the tagged queue page. Continue Watching (`/UserItems/Resume`), the `lastActive` item lookup, tagged-series eligibility checks, and series episode pages stay unrandomized.
- Do not add Jellyfin Next Up endpoints, additional random/shuffle paths beyond the randomized tagged-queue sample, remote-control playback, or full queue persistence unless explicitly requested.

Persisted `lastActive` is not current media. It stores only lightweight per-user ids and timestamps, never playback URLs, full media metadata, positions, or artwork. Only partially watched playback may set `lastActive`; natural end clears it for that item. (See Code-pointer notes for the persistence cadence.)

When startup falls back to ranking, the queue policy is deterministic given the fetched sample: the ranker computes a fixed key tuple per candidate, and the original-fetch-order final tiebreaker is what carries the server's randomized sample order through otherwise tied candidates. Rank candidates in this order:

1. Prefer unfinished/resumable items first. A candidate is unfinished when `PlaybackPositionTicks > 0`.
2. The queue filter tag itself (normally `meercast`) is not a sequence tag. Remove it from candidate `sequenceTags` before ranking so it does not make the entire queue one sequence group.
3. Within the same shared-sequence group, apply play-history ordering first so watched episodes do not replay before unwatched ones, then prefer continuing the most recent series before starting another series in that same tag group.
4. When choosing the next same-tag series, prefer the series whose remaining candidates have the earliest `PremiereDate`.
5. Within the chosen same-tag series, prefer lower `ParentIndexNumber`, then lower `IndexNumber`, then earlier `PremiereDate`, preserving Jellyfin/tag order for remaining ties.
6. Prefer items not recently completed when `recentItemIds` is available. This is the strongest variety signal after resume: recently completed items are soft-demoted most-recent-last by exact item id, applied at the unit-head level only (it demotes just-played movies/standalones and whole units whose head just played), never inside a series' episode order. Soft demotion never excludes; `resolveSeriesPlayableItem` and series-internal resolution take no recency context.
7. Prefer items outside recently played shows when `recentSeriesIds` is available. Recently played series are demoted most-recent-last, except for the shared-sequence continuation rule above. Only candidates with the same non-null `SeriesId` are penalized.
8. Prefer never-played items. For parity with native, never-played means `LastPlayedDate` is missing or cannot be parsed.
9. Prefer least-recently-played items. Among played items, the oldest valid `LastPlayedDate` wins.
10. Apply shared-sequence ordering as a late tie-breaker among otherwise equivalent candidates. Tags that appear on more than one candidate form a sequence group; group order is the first Jellyfin/tag index where that shared tag appears.
11. Preserve Jellyfin/tag order (the randomized sample order) for all remaining ties.

Items from the same show remain valid fallbacks when no better candidate exists. Do not add further random/shuffle or remote-control playback paths beyond the randomized tagged-queue sample unless explicitly requested.

### Logging

Logging is console-only and flows through `src/logger.ts` (the `no-console` lint rule keeps app code off `console` directly).

- Log structured flow events from effects, callbacks, async handlers, hooks, and Jellyfin/session helper boundaries. Do not log during render.
- Use stable event names such as `quick_connect.started` or `play.next_media_ready`.
- Log useful metadata such as counts, statuses, booleans, route decisions, and redacted ids.
- Never log access tokens, Quick Connect secrets, SecureStore payloads, playback URLs, full server URLs, or full Jellyfin ids.
- Keep logs diagnostic only; logging must not affect UI behavior, playback, routing, persistence, or queue ranking.
- `log.info` is `__DEV__`-only (it fires on per-tick playback paths); `log.warn`/`log.error` always emit.

## Testing

Use Jest with `jest-expo` and React Native Testing Library.

Write tests in colocated `__tests__` directories:

- `src/app/__tests__/index.test.tsx`
- `src/jellyfin/__tests__/client.test.ts`

Follow Testing Library/Kent C. Dodds style:

- Test observable behavior, not implementation details.
- Prefer `screen.getByText`, `screen.findByText`, and role/name queries where available.
- Use `userEvent` for user interactions.
- Never hit the real Jellyfin demo server from unit tests.
- Mock at the right altitude per layer:
  - `src/jellyfin/__tests__/client.test.ts` mocks the HTTP boundary with `axios-mock-adapter` bound to the real SDK `Api` (`api.axiosInstance`, built via `createJellyfinApi`). Exercise the real `@jellyfin/sdk` and `createClient`; do not stub `@jellyfin/sdk` helper functions (`getItemsApi`, `getMediaInfoApi`, etc.). Assert the wire contract from `mock.history` (e.g. request query params such as `fields=Tags` and `enableUserData=true`, and posted playstate/PlaybackInfo bodies). Type response fixtures against the generated SDK models (`Partial<BaseItemDto>[]`, `PlaybackInfoResponse`) so response-shape regressions fail at compile time. Use `onNoMatch: "throwException"` so unhandled requests fail loudly.
  - App/route tests (`src/app/__tests__/*`) mock the `createClient` module seam via `src/app/__tests__/utils.tsx`, not the HTTP layer. That is the correct altitude for UI behavior.
- Loading the real SDK in `client.test.ts` requires `@jellyfin/sdk` (ESM) to be transformed; it is whitelisted in the `transformIgnorePatterns` override in `package.json`. Keep that override in sync with the `jest-expo` preset defaults.
- Keep component tests focused on visible states: server editing, loading, user list, Quick Connect code/polling, success, failure, retry/change server, cancel, timeout, and mismatch.
- For tvOS interactions, assert remote-focus props on controls where behavior depends on focusability, and cover controlled native `TextInput` draft behavior when editing state is intentionally isolated to prevent rerender glitches.
- For persisted SecureStore payloads, grab the `setItemAsync` call args, `JSON.parse` the stored string, and assert with `toEqual`/`expect.objectContaining`. Do not assert against an exact `JSON.stringify(...)` string (brittle to key ordering and additive fields).
- When a request must include a required field (e.g. `fields=Tags`), assert membership (`params.get("fields")?.split(",")).toContain("Tags")`), not exact-string equality, so adding other requested fields later does not break the contract test. Assert visible outcomes over call counts; avoid implementation-detail assertions like `mock.calls.length >= n` when a rendered state already proves the behavior.

## Code-pointer notes

Behavioral details live in code and tests; these pointers exist so they are not reinvented.

- Controlled tvOS draft isolation lives in `src/components/ServerUrlInput.tsx` (and its `__tests__`). It resyncs to the `serverUrl` prop via a during-render reset against a stored committed value (no commit-on-sync `useEffect`) and does not echo the prop back through `onDraftChange`. The parent (`src/app/index.tsx`) owns `state.serverUrl` and keeps its `serverUrlDraftRef` in sync inside its own state-changing handlers (e.g. seeding it on saved-server reconnect), not via a render-time side effect.
- Natural-end autoplay and the single-player source swap are composed in `src/app/play.tsx`: `usePersistentVideoPlayer(source)` owns the stable native player and awaited `replaceAsync`, while `usePlaystateReporting(player, source)` reports Jellyfin playstate. Natural-end uses the latest `nextMedia` from expo's `useEventListener`; if `nextMedia` is still loading, `pendingNaturalEndItemId` advances once the lookup resolves. Do not reintroduce a manual `nextMediaRef` sync or `key={current.itemId}` remount.
- `lastActive` is persisted on pause and on cleanup (when playback started and did not end naturally), not on every progress tick, in `src/hooks/useVideoPlayer.ts` (covered by `play.test.tsx`). `PlayScreen` additionally dedupes the write per item: the persisted payload only changes when the item changes, so repeat pauses of the same item skip storage entirely; a natural end resets the dedupe so a rewatch persists again. Jellyfin playstate reporting keeps its own 10s `timeUpdate` cadence and must not change; `usePlaystateReporting` reads the latest persist callback through a ref so the pause/cleanup write captures the current position without re-subscribing each tick.

## Commands

- Generate typed routes: `npx expo customize tsconfig.json` (produces `.expo/types/router.d.ts`, which `tsconfig.json` includes). `.expo/` is gitignored, so contributors and CI must run this before type checking.
- Type check: `npx tsc --noEmit` (run the typed-routes generation step first)
- Run tests: `npm test -- --runInBand`
- Lint: `npm run lint`
- Start Expo: `npm start`
- Prebuild native projects: `npm run prebuild`
- Prebuild for TV: `npm run prebuild:tv`

## Dependency Notes

For Jest on Expo SDK 56, keep versions aligned with the current setup:

- `jest@29`
- `jest-expo@56`
- `@react-native/jest-preset@0.85`

Do not upgrade Jest to 30 without checking `jest-expo` and React Native preset compatibility first.

`valibot` validates the persisted session store on restore (`src/context/sessionStore.ts`). It is small and tree-shakeable; keep persisted-data validation behind its schema rather than reintroducing hand-rolled type guards. `@react-native-async-storage/async-storage` holds the non-secret per-user queue context; do not put tokens or other secrets in it.

## Editing Guidance

- Keep changes scoped. This repo is intentionally compact.
- Preserve Expo Router file conventions under `src/app`.
- Route constants use bare typed string literals (e.g. `const PREVIEW_ROUTE = "/preview";`), not `as Href` casts (unnecessary casts are lint-enforced; see Enforced by tooling). Their literal type satisfies the generated `Href` union; regenerate `.expo/types` (see Commands) if `tsc` cannot resolve a route literal.
- Do not move the URL polyfill out of `src/index.ts` unless there is a clear app-wide reason.
- If you add a new source file, add its tests in a neighboring `__tests__` directory.
- Commit messages follow Conventional Commits (e.g. `feat:`, `fix:`, `chore:`, `test:`, `docs:`, `refactor:`), but must not include a scope: use `type: description`, never `type(scope): description`.
