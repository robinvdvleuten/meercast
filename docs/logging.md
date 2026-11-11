# Logging

Logging is console-only through `Log` (`os.Logger`, subsystem `com.meercast`).

- Log structured flow events from models, async handlers, and Jellyfin/session boundaries. Do not log from SwiftUI `body`.
- Use stable event names such as `quick_connect.started` or `play.next_media_ready`, with details as key-value pairs.
- Errors in details are described by `Log.describe`, in English: the failure's kind and code (`HTTP 401`, `KeychainError` status, a `DecodingError` coding path, the `NSError` domain and code, which covers `URLError`), a `MeercastError`'s English text, never a payload or the localized message shown to the user.
- `Log.format` redacts values whose keys contain token/secret/payload/uri/url and shortens id-like keys (`…Id`, `…Ids`). Never log access tokens, Quick Connect secrets, stored payloads, playback URLs, full server URLs, or full Jellyfin ids.
- Logs are diagnostic only and must not affect behavior.
- `Log.info` is compiled out of release builds (it fires on per-tick playback paths); `warn`/`error` always emit.
