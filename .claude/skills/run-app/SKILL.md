---
name: run-app
description: Build, install, launch and screenshot Meercast on an iPhone or Apple TV simulator from the command line. Load it to verify a UI change, run the app, or take a screenshot.
---

# Run Meercast on the simulators

Run these from the repository root (the worktree root when in a worktree). Keep screenshots outside the repository (for example the session scratchpad); `$OUT` below is that directory.

## 1. Pick simulators

```bash
xcodegen generate   # once per worktree; Meercast.xcodeproj is gitignored
IPHONE=$(xcrun simctl list devices available -j | jq -r '[.devices[][]|select(.name|test("^iPhone .*Pro$"))][0].udid')
TV=$(xcrun simctl list devices available -j | jq -r '[.devices[][]|select(.name|startswith("Apple TV"))][0].udid')
echo "$IPHONE $TV"
```

Done when both variables hold a UUID. An empty `$TV` means no tvOS runtime is installed (`xcrun simctl list runtimes` has no tvOS line): say so in the report; do not install runtimes.

## 2. Build

```bash
xcodebuild build -project Meercast.xcodeproj -scheme Meercast -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData -quiet
xcodebuild build -project Meercast.xcodeproj -scheme Meercast -destination 'generic/platform=tvOS Simulator' -derivedDataPath DerivedData -quiet
```

Done when no `error:` is printed and these exist (`DerivedData/` is gitignored; a cold build takes about a minute per platform):

- `DerivedData/Build/Products/Debug-iphonesimulator/Meercast.app`
- `DerivedData/Build/Products/Debug-appletvsimulator/Meercast.app`

## 3. Boot, install, launch, screenshot

```bash
xcrun simctl bootstatus $IPHONE -b >/dev/null   # boots if needed, waits until ready
xcrun simctl install $IPHONE DerivedData/Build/Products/Debug-iphonesimulator/Meercast.app
xcrun simctl launch $IPHONE com.wbstrnts.meercast
sleep 4; xcrun simctl io $IPHONE screenshot $OUT/iphone.png
```

For Apple TV use `$TV` and `Debug-appletvsimulator`. Open the PNG with the Read tool. Done when the screenshot shows Meercast: the setup screen (logo, "Jellyfin server" field, Connect button, focused on Apple TV) on a simulator with no saved user, or preview when one is saved.

## 4. Read the app's logs

Start the stream before launching, with `--level debug`; without it the `info` events are missing.

```bash
xcrun simctl spawn $IPHONE log stream --level debug --predicate 'subsystem == "com.meercast"' > $OUT/log.txt 2>&1 &
LOG=$!; sleep 2; xcrun simctl launch $IPHONE com.wbstrnts.meercast; sleep 8; kill $LOG
sed 's/.*\[com.meercast:app\]//' $OUT/log.txt
```

Done when you see events such as `session.restore_empty` or `session.restore_active_user`.

## 5. Reset to a clean first launch (only with the user's go-ahead)

A saved user on a simulator is the user's own sign-in, and it is the only way to reach preview and playback, because signing in again needs their Quick Connect approval. Keep it. Reset only when the task needs the setup screen on a simulator that holds a session and the user agreed to lose it; then say in the report that you did.

`uninstall` plus `install` keeps the Keychain session, so the reset clears the simulator's whole keychain:

```bash
xcrun simctl terminate $IPHONE com.wbstrnts.meercast
xcrun simctl uninstall $IPHONE com.wbstrnts.meercast
xcrun simctl keychain $IPHONE reset
```

Then install and launch again. Done when the log shows `session.restore_empty` and the screenshot shows setup.

## 6. Drive the UI

Use the `mcp__Claude_Code_iOS_Simulator__control` tool with `device` set to the UDID.

- iPhone: `tap` (x, y in points; a 1206-px-wide iPhone 17 Pro screenshot is 402 points wide, so divide pixels by 3), `text`, `press_key` (`select_all`, `delete`, `return`), `screenshot`. Tap the address field, `text` an address, `press_key return` to submit.
- Apple TV: `screenshot`, `press_key` (`up`/`down`/`left`/`right` move focus, `return` selects) and `text` work. `tap` fails with `touchUnsupportedOnAppleTV`. `return` on the address field opens the tvOS keyboard, `text` types into it, a second `return` submits.
- The `simctl` command line has no remote-control input for Apple TV (`simctl ui` only sets appearance and content size); use the tool above.

## Which screens an agent can reach

Sign-in is Quick Connect only: a human must approve a code from a signed-in Jellyfin session. Do not sign in, enter credentials, or connect to a server that is not the user's.

| Screen | Unattended |
| --- | --- |
| Setup: server field, live hint, validation message (`ftp://x` shows "must start with http:// or https://") | yes |
| Setup: "On your network" section and Search Again (lists servers on the host's LAN; do not tap one) | yes |
| Setup error for an unreachable address (`127.0.0.1:1` shows "Could not connect to the server.") | yes |
| Preview and playback | only when the simulator already holds a saved user and its server is reachable |
| Profile grid, Quick Connect panel | no: needs a connected server and a human approval |

For a screen you could not reach, say in the final report that it was not checked.

## Traps

- Preview opens with an old session after reinstall: the Keychain survives uninstall. That session is worth keeping (step 5).
- The log stream is empty: it needs `--level debug` and must be running before the launch.
- A screenshot taken right after `text` shows a half-typed value, and the tvOS keyboard draws late: `sleep 2` first.
- `simctl io screenshot` prints "No display specified. Defaulting to display" on Apple TV: harmless.
- Several Apple TV simulators exist (4K, 4K at 1080p, plain "Apple TV"): the first one is fine.
- The setup screen can list a real Jellyfin server found by UDP broadcast: look, do not tap.

## Cleanup

Shut down the simulators you booted (`xcrun simctl list devices booted` shows what is running); leave the app and its saved session installed.

```bash
xcrun simctl shutdown $IPHONE; xcrun simctl shutdown $TV
```

See [docs/testing.md](../../../docs/testing.md) and [docs/tvos-interaction.md](../../../docs/tvos-interaction.md).
