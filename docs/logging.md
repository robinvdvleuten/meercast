# Logging

Logging is console-only through `Log` (`os.Logger`, subsystem `com.meercast`).

- Log structured flow events from models, async handlers, and Jellyfin/session boundaries. Never log inside SwiftUI `body`.
- Use stable event names (e.g. `quick_connect.started`, `play.next_media_ready`) with key-value details.
- Pass errors as `Error` values so `Log.describe` renders them in English (types conforming to `LogDescribableError`, `DecodingError` coding paths, `CancellationError`, or `NSError` domain + code). Never log localized user-facing messages (`errorMessage`, `model.message`) or payloads.
- `Log.format` redacts keys containing `token`, `secret`, `payload`, `uri`, or `url`, and shortens id-like keys (`…Id`, `…Ids`). Never log access tokens, Quick Connect secrets, stored payloads, playback URLs, full server URLs, or full Jellyfin ids.
- Logs are diagnostic only and must not affect behavior.
- `Log.info` compiles out of Release builds (fires on per-tick paths); `Log.warn` and `Log.error` always emit.
