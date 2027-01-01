# Testing

Tests live in `MeercastKit/Tests/MeercastKitTests` and use Swift Testing (`@Suite`, `@Test`, `#expect`).

- Assert observable behavior (model state, `@Observable` invalidations, decoded persisted documents, HTTP requests from `mock.requests(...)`), not private helpers or exact JSON/query strings.
- Never hit a real Jellyfin server or the real Keychain:
  - `MockJellyfin` fakes HTTP via `MockURLProtocol` (unique host per instance so suites run in parallel; unrouted requests return 599; handlers run off the loader thread so blocking handlers do not stall other suites). Write fixtures as raw Jellyfin-shaped JSON (`item(...)`, `items(...)`) so wire decoding is exercised.
  - Inject `MemorySecureStorage` and isolated `UserDefaults` suites via `SessionFixture`.
  - Drive `PlaybackModel` through `SpyPlayerEngine` (`PlayerEngineEvent`) and test `PlaystateReporter` against `PlaystateReporting`.
- Mark `@MainActor` model suites `@MainActor` and use `eventually { … }` for async background state — never fixed `Task.sleep` or `Thread.sleep` waits.
- Keep timing deterministic via injected clocks and sleep/discovery closures (`monotonicNow`, `now`, `sleep`, `discover`). `ServerDiscoveryTests` exercise the real UDP socket path against a loopback responder.
- The app target has no unit tests; keep it thin and verify UI changes on an Apple TV simulator (`.claude/skills/run-app/SKILL.md`), stating in PRs/summaries whether views were run on a simulator.
