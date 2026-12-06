# Edgewise

macOS 26+ menu bar app: slide one finger along the trackpad's right edge for volume, the left edge for brightness. Bundle `dev.waveflow.Edgewise`. Needs the Input Monitoring permission (asked for on first launch; the menu links to the setting until it is granted).

## How it works

- `TouchSource` reads finger positions from the system's gesture events (type 29): a listen-only `CGEventTap`, each event turned into an `NSEvent` whose `allTouches()` gives every finger's normalized position, phase and pad size, about 105 times a second. Trackpads are told apart by size. **Don't go back to MultitouchSupport's contact callbacks:** they register and start without error but deliver nothing on macOS 27 (checked 2026-12-05 with a finger on the pad). MultitouchSupport is still used to find each trackpad's haptic actuator.
- Gesture events carry no contact size, so a palm is whatever the system flags as a resting touch (`isResting`), and lift-off wobble is handled by the dead band plus the slow-lift rollback.
- `EdgewiseCore.EdgeRecognizer` (pure, unit-tested) decides what is an edge swipe. A touch must land alone, on an empty pad, inside the edge strip, with the keyboard quiet and no button down; then travel 4.5 mm mostly vertically within 0.35 s, without leaving the strip and before a second finger lands. Once claimed the swipe is ours until the finger lifts, wherever it wanders. Jitter is absorbed by a dead band; a slow lift's wobble is undone (`ended(slow:)`).
- **Contact flicker.** People swipe at the very edge (x reads 0.0 or 156.0), where the finger is half off the pad: the contact drops for a frame and returns as a new touch, and a landing finger's centre can jump 5 mm. So a touch that reappears within 70 ms and 10 mm is the same finger (`stitch`, `stitchRadius`), drift is measured only after the landing settles, and a lift is confirmed 70 ms late (`pendingDeadline`; `Engine` feeds an empty frame if none arrives). Without this, swipes cut out and re-armed constantly (the owner's first real swipes, 2026-12-05).
- `EdgewiseCore.LevelGlide` turns millimetres into a 0...1 level: slow fingers get 0.4x gain, quick ones 1.6x; 64 fine detents with a firmer one every eighth, one bump at each end.
- `Engine` joins them: holds the cursor still while a swipe is live (`CGAssociateMouseAndMouseCursorPosition` plus a warp backstop and a watchdog), sets volume (CoreAudio) or brightness (private DisplayServices, built-in or Apple displays only), fires haptics and drives the HUD. It keeps its own float level during a swipe; reading the system value back each frame would stall on the device's volume steps.
- `Haptics` fires the Force Touch actuator directly (`MTActuatorActuate`) with the trackpad's built-in waveforms: 15 a soft tap with no click in it, 1 and 3 a light thud, 2 and 4 a full click, 6 a deep one (the table is the `__tpad_act_plist` section of MultitouchSupport; this Mac is actuator revision 11). A swipe is a click on engage, then `Buzz`: waveforms fired in a steady run for as long as the level is changing, a little faster with the finger (the Pulse Gap setting spaces them: Tight 10-14 ms, Medium 20-28 ms, Wide 32-46 ms; the owner found Tight too dense and asked for more gap, 2026-12-06), a double knock at either end and a light click on release. The buzz gets harder as the level rises (owner's request): `Haptics.buzzRange` gives each of Soft, Medium and Strong a strength at 0% and at 100%, and `Buzz.pulse` mixes the two nearest waveforms to land in between, since there are only four real strengths. Strong tops out below waveform 6 because all-6 was a little too strong. **No detent ticks:** the owner tried 16 and then 64 detents on 2026-12-05 and found both "steppy"; they asked for a strong, fast burst of vibration. `LevelGlide` still reports detents but the engine ignores them.
- `Hud`: a glass pill on the same side of the screen as the finger.

## Build and test

- Tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` (finger paths at 100 Hz against the recognizer). Add a test for every accidental-touch rule.
- App: `zsh scripts/build.sh` → `build/Edgewise.app`; `--install` replaces `/Applications/Edgewise.app` and relaunches.
- `EDGEWISE_SELFTEST=1 build/Edgewise.app/Contents/MacOS/Edgewise`: plays a made-up finger through the real engine (volume and brightness move briefly and are put back). Quit the installed app first.
- `EDGEWISE_SNAPSHOT=out.png …/Edgewise` draws the HUD at several levels (layout only, no glass); `EDGEWISE_DEMO=4` shows both HUDs on screen for 4 s.
- Log: `~/Library/Logs/Edgewise/edgewise.log` records each edge touch and why it was or wasn't taken (with contact size and major axis), plus the first raw frames of each launch. Tune `RecognizerConfig` from it.
- Icon: `swift scripts/make-icon.swift Resources/AppIcon.icns`.

## Verified so far

2026-12-05: the recognizer (tests), the system calls and haptic actuator (self-test), and that gesture events deliver real touches on the owner's MacBook. A real swipe through the installed app, the haptic strengths and the on-screen glass are still to be confirmed by the owner. Keep the same signing identity (the build script does): Input Monitoring is tied to the signature.
