# Localization

English is the only language shipped; the catalogs are groundwork, with no translations yet.

- User-facing text produced in `MeercastKit` (error and status messages, `SkipPrompt` titles, `CurrentMedia` labels, the `errorMessage` texts) goes through `String(localized: "…", bundle: .module)` and is listed in `MeercastKit/Sources/MeercastKit/Resources/Localizable.xcstrings` (a SwiftPM resource, `defaultLocalization: "en"`). Interpolations become `%lld` / `%@` keys. A default argument cannot reference `.module`, so resolve such fallbacks in the body.
- App target text lives in `Meercast/Localizable.xcstrings`. SwiftUI literals (`Text`, `Button`, `Label`) are `LocalizedStringKey` already; any fixed text passed as a plain `String` must be `String(localized:)` or a `LocalizedStringKey` parameter (`ActionLabel.title`, `StatusRow.text`), and UIKit titles (`UIAction`, `UIMenu`) use `String(localized:)`. Text that is data (item titles, track names, server names) or a redacted placeholder stays verbatim.
- `project.yml` sets `SWIFT_EMIT_LOC_STRINGS` so Xcode can extract new keys into the app catalog; hand-add keys to both catalogs in the same change otherwise.
- Logs are never localized: event names and details stay English whatever the device's language. Do not pass a user-facing message (`errorMessage`, a model's `message`) as a log detail; pass the error, which `Log.describe` renders in English. Throw catalog messages as `MeercastError(localized: "…")`, which shows the translation and logs the English key.
- Tests assert English messages and run on an English host.
