# Testing

Tests live in `MeercastKit/Tests/MeercastKitTests` and use Swift Testing (`@Suite`, `@Test`, `#expect`).

- Test observable behavior: model state, persisted documents, and the wire contract, not private helpers.
- Never hit a real Jellyfin server from tests. `MockJellyfin` fakes the HTTP boundary through a `URLProtocol`: each instance owns a unique host, so suites run in parallel through one `URLSession`; unrouted requests fail with status 599. Handlers run off the shared custom-protocol loader thread, so a handler that blocks to order events in one test does not stall the others. Assert requests from `mock.requests(...)` (query values, headers, JSON bodies). Write response fixtures as raw Jellyfin-shaped JSON (`item(...)`, `items(...)`) so decoding is exercised against the wire format.
- Inject `MemorySecureStorage` and a per-test `UserDefaults` suite (`SessionFixture`); never touch the real Keychain. Assert persisted documents by decoding them and checking fields, not exact JSON strings.
- Models are `@MainActor`; mark their suites `@MainActor` and use `eventually { … }` for state driven by background work (polling, network).
- Keep timing deterministic with injected durations (`ServerSetupModel(pollInterval:pollTimeout:)`), and inject discovery (`ServerSetupModel(discover:)`). `ServerDiscoveryTests` exercise the real socket path against a loopback responder.
- The app target has no unit tests; keep it thin so it does not need them. Verify UI changes by running the app on an iPhone and an Apple TV simulator, following the `run-app` skill (`.claude/skills/run-app/SKILL.md`).
