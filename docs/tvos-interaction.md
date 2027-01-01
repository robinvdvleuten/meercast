# tvOS interaction

## General rules

- All interactions must work with the Siri Remote. Use system controls and styles (`.bordered`, tinted `.bordered`) for native focus effects; read `@Environment(\.isFocused)` only where the system draws none (profile tiles, transport bar, compact Up Next card, label contrast over artwork). Never track focus in `MeercastKit` model state.
- Set preferred focus for the next logical action via `@FocusState` + `.defaultFocus`: Connect while editing server, first profile once connected, Cancel during Quick Connect, Try Again / Sign In Again on error, Play on preview (moved there when loading finishes, since the avatar is the only focusable view while loading).
- Never disable a focused button while it works (disabling throws tvOS focus off it); models ignore repeat presses instead.
- Use native `TextField` for text entry — never a custom keyboard.
- Motion never delays focus or input: entrances animate only opacity (starting at `Motion.entranceStartOpacity` = 0.05, never 0 so tvOS treats entering buttons as focusable on frame 1) and offset. Switching between setup and preview cuts without cross-fade so the outgoing screen never holds focus.
- Respect Reduce Motion through `EnvironmentValues.motion` (`MotionPolicy`): drop movement, shimmer, stagger, focus lift, geometry matching, and symbol effects; keep fades.

## Launch ident

- On cold or warm launch, `LaunchIdentOverlay` holds focus while screens underneath are disabled and hidden from accessibility. Select, Play/Pause, and Menu (`onExitCommand`, never leaving the app) skip it.
- While fading out after ending, it keeps focus (presses do nothing, Menu still cannot leave the app) until the audio session is handed back (`ident.allowsInput`), then releases focus to the screen's `.defaultFocus`.

## Player

`TVPlayerControls` (`PlayerView.swift`) and overlays (`PlayerOverlays.swift`), backed by `PlayerControlsModel`, mirror Apple's remote conventions (Play/Pause toggles playback, Menu backs out, left/right skip 10 s, press before swiping to scrub):

- **Focus targets**: transport bar, Meercast action buttons above it (Try Again, Skip Intro/Recap/Credits, Up Next card/tile), and the Audio and Subtitles menu below it. Up/down move between them.
- **Hidden bar**: hides by fading its label, never the `Button` itself, because tvOS will not move focus to a view at opacity 0. The bar and scrim only show once an item is ready; before that, skips, holds, and swipes do nothing.
- **Controls**:
  - **Play/Pause**: plays/pauses regardless of focus; commits a pending scrub.
  - **Select**: presses focused button; on the bar plays/pauses or commits a scrub (`driver.seek(to:)`).
  - **Left/right click**: with bar focused or controls hidden and no scrub, skips 10 s; during a scrub steps pending position.
  - **Hold left/right** (bar focused, ready item): scrubs every `PlayerControlsModel.holdStepInterval` (0.2 s). Steps in the same direction within 0.5 s double every 4 steps (10 → 20 → 40 → 80 s); reversing or pausing resets. Clicks are not delayed.
  - **Swipe left/right** (bar focused, controls visible, mostly horizontal): scrubs proportionally across the item duration.
  - **Menu** (taken by `UITapGestureRecognizer` in `TVPlayerViewController` so it never exits the app): if the Audio and Subtitles menu is open, consumes one press to let the menu close and clears `isTrackMenuOpen`; else cancels a scrub; else hides controls if they can hide (playing, not failed); else dismisses back to preview.
  - Any press or direction reveals controls.
- **Scrubbing & auto-hide**: scrubbing does not pause playback; item changes or reloads cancel a pending scrub. Controls auto-hide 5 s after the last press while playing, ready, not scrubbing, and not held (paused, loading, failed, scrubbing, or track control/menu active cancels the countdown; resuming/releasing starts a full 5 s).
- **Audio and Subtitles menu**: bordered `Menu` under the bar while visible and `source.offersTrackChoice`. View-layer `PlayerInteractionState` tracks when focus leaves `.tracks` for the external menu while the row stays mounted; when `showsTrackMenu` turns false (controls hidden or reload), focus moves to `.transport` before clearing `isTrackMenuOpen`. Whether the system consumes Menu for the open menu itself is **unverified on a device**. When a track switch reloads the source (HLS or external/image/unmatched tracks), the bar hides briefly and focus moves to `.transport`; embedded audio and text subtitle switches on direct play happen in place without reloading.
- **Preferred focus**: Try Again (takes focus whenever playback fails), else Skip, else Up Next (Play Now during credits, compact card before them), else `.transport`. Skip and Up Next take focus when appearing while controls are hidden; while controls are visible they do not steal focus. When a focused button disappears and focus becomes `nil`, focus returns to `preferredFocus`.
- **Self-focused buttons**: `TransportBar` and `UpNextCompactCard` use `SelfFocusedButtonStyle` (no system platter and none of `.borderless`'s Liquid Glass glazing on the first image) and draw their own focus state via `\.isFocused`.
- **Accessibility**: the bar is one adjustable element ("Playback position", elapsed of total, increment/decrement skips 10 s); its glyph shows what Select does (pause, play, or two-way arrow while scrubbing).
