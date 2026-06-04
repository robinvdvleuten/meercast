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
- `src/jellyfin/` contains Jellyfin integration code. `src/jellyfin/client.ts` owns SDK setup and public server info fetching.
- `src/jellyfin/__tests__/` contains Jellyfin helper tests.
- `assets/` contains Expo icons and splash assets.
- `app.json` contains Expo config, including Expo Router and TV config plugins.

## Current Jellyfin Scope

The current app only proves unauthenticated connectivity to the Jellyfin public demo server:

https://demo.jellyfin.org/stable

The connection is considered successful when public system info is fetched and the UI renders the server name/version. Do not add authentication, Quick Connect, token storage, media browsing, or custom server URL input unless explicitly requested.

Jellyfin SDK notes:

- Use `@jellyfin/sdk`.
- `axios` is required by the SDK.
- React Native needs URL/URLSearchParams polyfills; this is centralized in `src/index.ts`.
- Prefer keeping Jellyfin SDK details behind `src/jellyfin/client.ts` so later Quick Connect work can reuse the same boundary.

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
- Keep component tests focused on visible states: loading, success, failure, retry.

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
- `react-test-renderer@19.2.3`

Do not upgrade Jest to 30 without checking `jest-expo` and React Native preset compatibility first.

## Editing Guidance

- Keep changes scoped. This repo is intentionally compact.
- Preserve Expo Router file conventions under `src/app`.
- Do not move the URL polyfill out of `src/index.ts` unless there is a clear app-wide reason.
- If you add a new source file, add its tests in a neighboring `__tests__` directory.
- Run both TypeScript and Jest before handing off changes.
