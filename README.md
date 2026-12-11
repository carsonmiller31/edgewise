<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Edgewise icon">
</p>

<h1 align="center">Edgewise</h1>

<p align="center">
  Slide a finger along your trackpad's edge to change volume and brightness.<br>
  A tiny, free, open-source menu bar app for macOS. No network, no tracking.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-black" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Swift-6.2-orange" alt="Swift 6.2">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

---

Slide one finger up or down the **right edge** of the trackpad to change the volume, and the **left edge** to change screen brightness. The trackpad buzzes under your finger as the level moves, and a small glass level pill shows on that side of the screen. Normal pointing, scrolling and gestures are left alone.

## Features

- **Volume on the right edge, brightness on the left** (or swapped).
- **Haptics:** a click when the swipe starts, a steady buzz that grows stronger as the level rises, a double knock at either end and a light click when you let go. Uses the Force Touch trackpad's own waveforms.
- **Precise and fast:** slow fingers make fine changes, quick flicks cover the whole range.
- **Hard to trigger by accident.** A swipe only counts when:
  - one finger lands alone on an empty trackpad, inside the edge strip;
  - you aren't typing and no button is held;
  - it moves mostly up or down, at least 4.5 mm within a third of a second, before a second finger lands.
  
  Resting palms are ignored, and the pointer stays still while a swipe is going.
- **Open at login.**

## Install

Edgewise is distributed as source. You build it yourself, which takes about a minute.

**Requirements:** macOS 26 or later, a Force Touch trackpad (built-in or Magic Trackpad), and Xcode 26+ or the Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/carsonmiller31/edgewise.git
cd edgewise
zsh scripts/build.sh --install
```

This builds `Edgewise.app`, copies it to `/Applications` and opens it. A dial icon appears in the menu bar.

### Grant Input Monitoring access

Edgewise reads finger positions from the trackpad's gesture events, which macOS only allows with Input Monitoring permission. On first launch macOS asks for it, and until it's granted the menu bar icon shows a warning and the menu links to the setting. You can also open **System Settings → Privacy & Security → Input Monitoring** and switch **Edgewise** on.

### About signing

`scripts/build.sh` signs with your **Apple Development** certificate when you have one, and falls back to ad-hoc signing when you don't. Either works. With an ad-hoc build, macOS treats every rebuild as a new app. If Edgewise stops working after a rebuild, remove it from the Input Monitoring list with **−** and add it again.

To pick a specific identity:

```sh
EDGEWISE_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" zsh scripts/build.sh --install
```

## Settings

| Setting | Default | What it does |
|---|---|---|
| Edge Swipes | On | Turns the gesture on or off. |
| Edge Width | Normal | How wide the edge strip is: Narrow 5.5 mm, Normal 8 mm, Wide 12 mm. |
| Haptics | Strong | Off, Soft, Medium or Strong. |
| Pulse Gap | Medium | Spacing of the buzz pulses: Tight, Medium or Wide. |
| Swap Sides | Off | Volume on the left edge, brightness on the right. |
| Open at Login | Off | Registers Edgewise as a login item. |

## How it works

```
trackpad ──▶ gesture events (listen-only CGEventTap) ──▶ EdgeRecognizer ──▶ LevelGlide ──▶ CoreAudio volume / DisplayServices brightness
                                                              │                  │
                                                              └──── Haptics ◀────┴──▶ HUD
```

1. **Read touches.** `TouchSource` listens (never blocks) for the system's gesture events, about 105 a second, and reads every finger's normalised position and phase from them.
2. **Decide.** `EdgeRecognizer` (in `EdgewiseCore`, pure and unit-tested) applies the accidental-touch rules above. It also stitches together a finger that flickers off and back on at the very edge of the pad, where it is half off the glass, so swipes don't cut out.
3. **Glide.** `LevelGlide` turns millimetres into a 0–1 level, with less gain for slow fingers and more for quick ones.
4. **Act.** `Engine` holds the pointer still, sets the volume (CoreAudio) or brightness (the private DisplayServices framework, the same call the brightness keys make), fires haptics through the trackpad's actuator and drives the HUD.

## Development

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test   # recognizer tests
zsh scripts/build.sh                    # build/Edgewise.app
zsh scripts/build.sh --install          # replace /Applications/Edgewise.app and relaunch
EDGEWISE_SELFTEST=1 build/Edgewise.app/Contents/MacOS/Edgewise        # play a made-up finger through the real engine
swift scripts/make-icon.swift Resources/AppIcon.icns                  # regenerate the icon
```

Quit the installed app before running the self-test. It moves volume and brightness briefly and puts them back.

Each edge touch, and why it was or wasn't taken, is logged to `~/Library/Logs/Edgewise/edgewise.log`.

## Known limitations

- Brightness works on the built-in display and Apple displays only.
- Edgewise uses private macOS frameworks (MultitouchSupport for the haptic actuator, DisplayServices for brightness), so a macOS update could break it.
- Early software: the recognizer is unit-tested, but real-world testing across trackpads is limited. Bug reports are very welcome.

## Uninstall

1. Click the menu bar icon and choose **Quit Edgewise**.
2. Delete `/Applications/Edgewise.app`.
3. Remove Edgewise from System Settings → Privacy & Security → Input Monitoring.
4. Optionally clear its settings with `defaults delete dev.waveflow.Edgewise` and delete `~/Library/Logs/Edgewise`.

## Privacy

Edgewise makes no network connections and collects nothing. It listens to trackpad gesture events and asks macOS only how long ago a key was pressed, never which key. Its log stays on your Mac.

## Contributing

Issues and pull requests are welcome. Please:

- keep Edgewise small and dependency-free;
- put swipe rules in `EdgewiseCore` with a test, so they stay testable without a trackpad;
- run `swift test` before opening a PR.

## License

[MIT](LICENSE) © 2026 Waveflow
