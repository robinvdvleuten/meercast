<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/logo-wide-dark.png">
    <img alt="Meercast" width="460" src="docs/images/logo-wide-light.png">
  </picture>

  <h1>Meercast</h1>

  <a href="https://github.com/robinvdvleuten/meercast/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/robinvdvleuten/meercast/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="tvOS 18+" src="https://img.shields.io/badge/tvOS-18+-orange">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-orange">
  <a href="LICENSE"><img alt="Apache-2.0" src="https://img.shields.io/badge/License-Apache_2.0-orange"></a>
</div>

<p align="center">
  Your own TV channel, programmed from your <a href="https://jellyfin.org">Jellyfin</a> library. For Apple TV.
</p>

Remember turning on the TV and just watching whatever was on? Meercast brings that back for your own media. There's no library to browse and no endless scrolling for something to watch. You open the app, it tells you what's on, and you press Play.

You decide what airs on your channel by tagging movies and shows with `meercast` in Jellyfin. Meercast does the programming from there. A show you're halfway through picks up where you left off, series air episode after episode in order, and the rest of the line-up rotates so the same show doesn't keep coming back. When something ends, the next programme starts on its own. Not in the mood for what's on? Shuffle to something else.

Unlike broadcast TV, nothing airs while you're away: the channel waits for you and carries on where you stopped.

It is a native Swift app (SwiftUI, AVKit, Swift 6 strict concurrency) with no third-party dependencies.

## Features

- **Always something on.** No library, no menus: one programme at a time. Something you were in the middle of comes first, then the next episode of a show you're following, then a line-up that favours variety: shows that haven't aired recently and things you've never seen.
- **Keeps playing.** When a programme ends, the next one starts. During the credits an Up Next countdown moves you along, or choose Watch Credits to stay.
- **Series air in order.** Episodes play in season and episode order. Series that share an extra tag (for example a franchise) air as one run before the channel moves on.
- **Skip Intro, Recap and Credits** using Jellyfin media segments (Jellyfin 10.10+).
- **Native playback.** `AVPlayer` with its own Siri Remote controls, preferring direct play and falling back to HLS transcoding.
- **Quick Connect sign-in** with multiple saved profiles per device and servers found on the local network.
- **Built for the Siri Remote**, and respects Reduce Motion.
- **No tracking.** The app only talks to your own Jellyfin server.

## Using Meercast

You need a Jellyfin server with **Quick Connect enabled** in its dashboard and a user that is visible on the server's login screen.

1. Program your channel: in Jellyfin, add the tag `meercast` to the movies, series, episodes or other videos you want on it. Tagging a series includes all its episodes.
2. Open Meercast and enter your server URL, or pick a server found on your network.
3. Choose your profile and approve the Quick Connect code from another signed-in Jellyfin client.

Everyone on the server shares the same line-up, but each profile's channel follows what that person has watched. If nothing is tagged, there's nothing on.

## Building from source

Requirements: macOS with Xcode and Swift 6, [mise](https://mise.jdx.dev) for the pinned tools (XcodeGen, actionlint, zizmor, Vale). The app targets tvOS 18.

```bash
git clone https://github.com/robinvdvleuten/meercast.git
```

```bash
cd meercast && mise install
```

```bash
git config core.hooksPath .githooks
```

```bash
xcodegen generate
```

Then open `Meercast.xcodeproj` and run the `Meercast` scheme on an Apple TV simulator. The Xcode project is generated from `project.yml`; rerun `xcodegen generate` after changing it or adding files to `Meercast/`. To run on a device, set your own team in `project.yml` (`DEVELOPMENT_TEAM`, and a unique `PRODUCT_BUNDLE_IDENTIFIER`).

### Commands

| Command | What it does |
| --- | --- |
| `swift test --package-path MeercastKit` | Run the unit tests (on macOS, no simulator needed) |
| `swift format lint --strict --recursive Meercast MeercastKit` | Check formatting |
| `swift format -i -r Meercast MeercastKit` | Fix formatting |
| `python3 scripts/check-localization-keys.py` | Check the string catalogs |
| `xcodebuild build -project Meercast.xcodeproj -scheme Meercast -destination 'generic/platform=tvOS Simulator'` | Build for the Apple TV simulator |

CI runs all of these on every pull request, plus `actionlint`, `zizmor`, `gh actions-lock --verify`, a Vale check of each commit message and an unsigned archive build. Dependabot pull requests are squash-merged once CI passes.

## How it's organised

- `MeercastKit/` is a Swift package with all logic and state: the Jellyfin client, the suggestion ranker, persistence and the observable models behind each screen. It is where tests live.
- `Meercast/` is the app target: SwiftUI views and the AVFoundation glue. Views render model state and hold no domain logic.

The design is documented by area in [`docs/`](docs):

| Doc | Covers |
| --- | --- |
| [architecture.md](docs/architecture.md) | What each file owns, screens, assets, privacy manifest |
| [sessions.md](docs/sessions.md) | Server setup, Quick Connect, discovery, what is stored where |
| [jellyfin-client.md](docs/jellyfin-client.md) | The HTTP transport and the Jellyfin requests |
| [playback-and-queue.md](docs/playback-and-queue.md) | Playback, source selection, Up Next, and how suggestions are ranked |
| [tvos-interaction.md](docs/tvos-interaction.md) | Siri Remote and focus rules |
| [localization.md](docs/localization.md) | String catalogs and writing user-facing text |
| [logging.md](docs/logging.md) | Log events and redaction |
| [testing.md](docs/testing.md) | `MockJellyfin`, fixtures and timing |
| [release.md](docs/release.md) | The TestFlight workflow |

## Contributing

Issues and pull requests are welcome. Before opening a pull request:

- Read the doc in `docs/` for the area you're changing, and update it in the same change if its behaviour changes.
- Check Jellyfin behaviour against the [Jellyfin OpenAPI schema](https://api.jellyfin.org), not against memory or what another client does.
- Keep logic in `MeercastKit` with tests, and don't add third-party dependencies.
- Write commit messages as `type: description` ([Conventional Commits](https://www.conventionalcommits.org), no scope). The `commit-msg` hook checks this with Vale.

[CODING_STANDARDS.md](CODING_STANDARDS.md) lists what reviews look for, and [AGENTS.md](AGENTS.md) holds the same rules for coding agents.

## Acknowledgements

Meercast is an independent project and is not affiliated with [Jellyfin](https://jellyfin.org).

## License

Copyright (C) Robin van der Vleuten

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at [http://www.apache.org/licenses/LICENSE-2.0](http://www.apache.org/licenses/LICENSE-2.0)

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
