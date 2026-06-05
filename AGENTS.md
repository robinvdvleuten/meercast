# Agent Notes

## Expo SDK 56 Requirement

Expo has changed. Before writing Expo or React Native code in this repository, read the exact versioned docs for SDK 56:

https://docs.expo.dev/versions/v56.0.0/

Do not rely on older Expo Router, config, testing, or React Native assumptions.

## Repository Shape

This is a small Expo Router React Native app using Expo SDK 56, React 19.2, and the React Native TVOS package.

- `src/index.ts` is the app entrypoint from `package.json`. It sets up the React Native URL polyfill, then imports `expo-router/entry`.
- `src/app/` contains Expo Router screens. `src/app/index.tsx` is the initial route.
- `src/app/__tests__/` contains tests for app route components. Keep tests in a sibling `__tests__` directory next to the code they exercise.
- `src/hooks/` contains shared React hooks. `src/hooks/useServerSetupFlow.ts` owns the server setup state machine and Quick Connect polling.
- `src/jellyfin/` contains Jellyfin integration code. `src/jellyfin/client.ts` owns SDK setup and public server info fetching.
- `src/jellyfin/__tests__/` contains Jellyfin helper tests.
- `assets/` contains Expo icons and splash assets.
- `app.json` contains Expo config, including Expo Router and TV config plugins.

## Current Jellyfin Scope

The current app supports an initial Jellyfin setup flow:

- Enter a Jellyfin server URL. The default value is blank, but example servers such as `https://demo.jellyfin.org/stable` or `http://192.0.2.10:8096` are supported.
- Fetch public system info and public users from the entered server.
- Select a public user and start Quick Connect.
- Poll Quick Connect every 2 seconds for up to 5 minutes.
- Authenticate with the Quick Connect secret once the server reports the request as authorized.
- Treat the selected public user as the intended account; reject Quick Connect if the authorized user id does not match the selected user id.

Authentication is memory-only for now. Do not add token persistence, media browsing, library fetching, playback, or native prebuild changes unless explicitly requested.

## tvOS Interaction Requirements

All user interactions must work with a tvOS remote. Interactive controls need explicit focusability where React Native TV does not infer it reliably, visible focus styling, and sensible preferred focus for the next logical action.

Native text entry on tvOS is sensitive to React rerenders. When using a controlled `TextInput`, keep `onChangeText` and `value` together, but avoid routing every keystroke through broad screen or flow state that rerenders unrelated UI while the native tvOS keyboard is active. Prefer isolating the editable draft in a small component, committing it to shared flow state on submit/end editing or on the action that consumes it. Do not replace native tvOS text entry with a custom keyboard unless explicitly requested.

Jellyfin SDK notes:

- Use `@jellyfin/sdk`.
- `axios` is required by the SDK.
- React Native needs URL/URLSearchParams polyfills; this is centralized in `src/index.ts`.
- Keep Jellyfin SDK details behind `src/jellyfin/client.ts`.
- Quick Connect is a device-login flow, not a public-user API parameter; selected-user matching is app-level validation.
- Keep server setup UI state and polling orchestration in `src/hooks/useServerSetupFlow.ts`; route components should primarily render state and dispatch actions.

## Playback Architecture And Queue

Playback is local video playback through `expo-video`. Keep preview screens lightweight: preview metadata should not create a player, preflight HLS, or report Jellyfin playstate.

Queue behavior is intentionally split:

- Keep Jellyfin SDK calls and playable-source resolution in `src/jellyfin/client.ts`.
- Keep candidate ordering in the pure `src/playback/PlaybackCandidateRanker.ts` module.
- Update the ranker tests when changing queue policy; do not bury queue ordering in route components.
- If `PlaybackCandidateRanker.ts` changes, keep the ranking policy below in sync.

The current queue policy is stable and deterministic. Rank candidates in this order:

1. Prefer unfinished items, where positive `PlaybackPositionTicks` means resumable.
2. Prefer items from a different show than the active episode when both items have a `SeriesId`.
3. Prefer never-played items, where missing or zero `PlayCount` means never played.
4. Prefer the least-recently-played item by oldest `LastPlayedDate`.
5. Preserve Jellyfin/tag order for remaining ties.

Items from the same show remain valid fallbacks when no better candidate exists. Do not add random shuffle or remote-control playback paths unless explicitly requested.

## Testing Conventions

Use Jest with `jest-expo` and React Native Testing Library.

Write tests in colocated `__tests__` directories:

- `src/app/__tests__/index.test.tsx`
- `src/jellyfin/__tests__/client.test.ts`

Follow Testing Library/Kent C. Dodds style:

- Test observable behavior, not implementation details.
- Prefer `screen.getByText`, `screen.findByText`, and role/name queries where available.
- Use `userEvent` for user interactions.
- Mock network/SDK boundaries; do not hit the real Jellyfin demo server from unit tests.
- Keep component tests focused on visible states: server editing, loading, user list, Quick Connect code/polling, success, failure, retry/change server, cancel, timeout, and mismatch.
- For tvOS interactions, assert remote-focus props on controls where behavior depends on focusability, and cover controlled native `TextInput` draft behavior when editing state is intentionally isolated to prevent rerender glitches.

## Commands

- Type check: `npx tsc --noEmit`
- Run tests: `npm test -- --runInBand`
- Start Expo: `npm start`
- Prebuild native projects: `npm run prebuild`
- Prebuild for TV: `npm run prebuild:tv`

## Dependency Notes

For Jest on Expo SDK 56, keep versions aligned with the current setup:

- `jest@29`
- `jest-expo@56`
- `@react-native/jest-preset@0.85`

Do not upgrade Jest to 30 without checking `jest-expo` and React Native preset compatibility first.

## Editing Guidance

- Keep changes scoped. This repo is intentionally compact.
- Preserve Expo Router file conventions under `src/app`.
- Do not move the URL polyfill out of `src/index.ts` unless there is a clear app-wide reason.
- If you add a new source file, add its tests in a neighboring `__tests__` directory.
- Run both TypeScript and Jest before handing off changes.
