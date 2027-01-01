<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/logo-wide-dark.png">
    <img alt="Meercast" width="460" src="docs/images/logo-wide-light.png">
  </picture>

  <h1>Meercast</h1>
</div>

Meercast turns your [Jellyfin](https://jellyfin.org) library into a personal TV channel for Apple TV. Instead of browsing menus and scrolling through rows, you tag movies and shows with `meercast` in Jellyfin, open the app, and press Play.

- **One thing on at a time.** Resumes whatever you left halfway through, follows series in episode order, and rotates the rest of your line-up toward shows you haven't watched recently.
- **Keeps playing.** Autoplays the next programme when one ends, with an Up Next countdown during credits (or Watch Credits to stay) and Shuffle when you want something else.
- **Waits for you.** Unlike broadcast TV, nothing airs while you're away—your channel picks up where you stopped.
- **Franchise runs.** Series that share an extra tag air as a single run before the channel moves on.
- **Native Apple TV playback.** Built in Swift 6 (SwiftUI, AVKit/AVFoundation) for tvOS 18+ with zero third-party dependencies: direct play first with HLS fallback, in-place audio and subtitle switching, Skip Intro/Recap/Credits (Jellyfin 10.10+), and trickplay scrub previews (Jellyfin 10.9+).
- **Built for the Siri Remote.** Multi-user Quick Connect sign-in, local network server discovery, and full Reduce Motion support.
- **Private by design.** No tracking or telemetry; the app talks only to your Jellyfin server.

---

## Using Meercast

Requires a Jellyfin server with **Quick Connect enabled** and a user visible on the login screen.

1. In Jellyfin, add the tag `meercast` to the movies, series, episodes, or videos you want on your channel (tagging a series includes all its episodes).
2. Open Meercast on Apple TV and enter your server URL or pick a server found on your local network.
3. Choose your profile and approve the Quick Connect code from another signed-in Jellyfin client.

Everyone on the server shares the tagged pool, while each profile's channel tracks its own watch progress.

---

## Building from source

Requires macOS with Xcode (Swift 6, tvOS 18 SDK) and [mise](https://mise.jdx.dev) for the pinned tools (XcodeGen, actionlint, zizmor, Vale).

```bash
git clone https://github.com/robinvdvleuten/meercast.git
cd meercast
mise install
git config core.hooksPath .githooks
xcodegen generate
```

Open `Meercast.xcodeproj` and run the `Meercast` scheme on an Apple TV simulator. Re-run `xcodegen generate` after editing `project.yml` or adding/removing files in `Meercast/`. To run on a physical Apple TV, set your own `DEVELOPMENT_TEAM` and a unique `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml`.

### Commands

| Command | Purpose |
| --- | --- |
| `swift test --package-path MeercastKit` | Run unit tests (on macOS, no simulator required) |
| `swift format lint --strict --recursive Meercast MeercastKit` | Check formatting |
| `swift format -i -r Meercast MeercastKit` | Fix formatting |
| `python3 scripts/check-localization-keys.py` | Verify string catalogs |
| `xcodebuild build -project Meercast.xcodeproj -scheme Meercast -destination 'generic/platform=tvOS Simulator'` | Build for the Apple TV simulator |

---

## Architecture and documentation

- `MeercastKit/` — Swift package containing all domain logic, Jellyfin networking, ranking, persistence, observable screen models, and unit tests.
- `Meercast/` — thin tvOS app target containing SwiftUI views and AVFoundation/UIKit glue.

Detailed contracts live in [`docs/`](docs):

| Doc | Covers |
| --- | --- |
| [architecture.md](docs/architecture.md) | File ownership, module layers, assets, privacy manifest |
| [sessions.md](docs/sessions.md) | Server setup, Quick Connect, local discovery, persistence |
| [jellyfin-client.md](docs/jellyfin-client.md) | HTTP transport, device identity, endpoints, field requests |
| [playback-and-queue.md](docs/playback-and-queue.md) | Playback, device profile, tracks, Up Next, ranking policy |
| [tvos-interaction.md](docs/tvos-interaction.md) | Siri Remote input, focus rules, Reduce Motion |
| [localization.md](docs/localization.md) | String catalogs and user-facing copy |
| [logging.md](docs/logging.md) | Structured log events and redaction |
| [testing.md](docs/testing.md) | `MockJellyfin`, fixtures, deterministic timing |
| [release.md](docs/release.md) | TestFlight workflow and signing |

---

## Contributing

Issues and pull requests are welcome. Before opening a PR:

- Read the doc in `docs/` for the area you're changing, and update it in the same change if its contract changes.
- Verify Jellyfin requests and response fields against the [Jellyfin OpenAPI schema](https://api.jellyfin.org).
- Keep logic in `MeercastKit` with tests, and avoid adding third-party dependencies.
- Use `type: description` commit messages ([Conventional Commits](https://www.conventionalcommits.org), no scope); the `commit-msg` hook validates them with Vale.

See [CODING_STANDARDS.md](CODING_STANDARDS.md) for review rules and [AGENTS.md](AGENTS.md) for coding-agent instructions.

## Acknowledgements

Meercast is an independent project and is not affiliated with [Jellyfin](https://jellyfin.org).

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
