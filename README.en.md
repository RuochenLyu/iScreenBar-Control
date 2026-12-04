> **Unofficial.** iScreenBar Control is an unofficial open-source utility, not affiliated with or endorsed by BenQ or Apple.

# iScreenBar Control

[简体中文](README.md) · [English](README.en.md)

A lightweight, native macOS menu bar controller for the **BenQ iScreenBar** (`04A5:2501`) — built to behave well on **Apple Studio Display** and any display that keeps USB-C ports powered during sleep.

<p align="center">
  <img src="assets/screenshots/popover.png" width="380" alt="iScreenBar Control menu bar popover: power, four presets, brightness and color temperature sliders, auto dimming, presence sensing, video mode">
</p>

## Why It Exists

On displays whose USB-C ports remain powered when the screen sleeps (such as Apple Studio Display), the iScreenBar's 24 GHz presence radar stays armed and turns the lamp back on whenever someone walks past a dark display. `iScreenBar Control` suppresses both lamp power and presence radar on display sleep and restores your exact state when the display wakes — including across app restarts.

## Highlights

- **Menu bar only (`LSUIElement`):** No Dock icon, no main window — just one small settings window, opened on demand; lazy SwiftUI popover view allocation and zero polling while displays sleep.
- **Display-sleep & radar sync:** Turns off the lamp and disarms the radar on display sleep (`screensDidSleep`), ignoring screen lock and background Power Nap wakes (`didWake`).
- **Camera → Video Mode sync:** Uses `CoreMediaIO` property listeners on physical cameras (`1.5s` start / `4s` stop debounce) to switch Video Mode automatically during calls — **zero camera permission prompt** and no `AVFoundation` capture session.
- **Four curated presets:** `Focus` (`100% · 4000K`), `Daily` (`70% · 2700K`), `Reading` (`85% · 3300K`), and `Night` (`20% · 2700K`).
- **Control Center-style slim sliders:** Click-to-jump, drag, arrow keys, and two-finger trackpad scroll for brightness (`1–100%`) and color temperature (`2700–6500K`).
- **Native, zero-dependency, offline:** Swift 6 (`AppKit` + `SwiftUI` + `IOKit.hid`), macOS 14.0+, English & Simplified Chinese (`en`, `zh-Hans`), zero network access, zero analytics.

## Usage & Shortcuts

| Action | Behavior |
| :--- | :--- |
| **Left-click** status icon | Toggle the control popover |
| **Right-click** or **`⌃`-click** status icon (or click **`⋯`**) | Open the native menu (`Turn Light On/Off`, `Settings…`, `About`, `Quit`) |
| **`Settings…`** in the menu, or **`⌘,`** | Open the settings window: presence sensing (away time `3` / `5` / `10` minutes, detection sensitivity low / medium / high), `Turn Off When Display Sleeps`, `Video Mode When Camera Is On`, `Open at Login` |
| **`⌥`-click** status icon | Toggle lamp power immediately without opening the popover |
| **Two-finger scroll** / **Arrow keys** on sliders | Fine-tune brightness or color temperature |

## Requirements & Installation

- **macOS 14.0 (Sonoma)** or later (`arm64` & `x86_64` Universal)
- BenQ iScreenBar connected via USB-C to your Mac or display (no Input Monitoring or Camera permissions required)

1. Download the latest `iScreenBar-Control-v*-macOS.zip` from [GitHub Releases](https://github.com/RuochenLyu/iScreenBar-Control/releases/latest).
2. Unzip it and move `iScreenBar Control.app` into `/Applications`.
3. Launch the app; the lamp icon appears in the menu bar.

Releases are signed with a Developer ID and notarized by Apple, so the app opens without a manual approval in Privacy & Security. There is no auto-update; download new versions from the Releases page. **Open at Login** is only available while the app lives in `/Applications`.

## Known Limitations

- **Hot-unplugging the display cable:** If you unplug your Mac's Thunderbolt/USB-C cable from a powered display without letting the display sleep first, macOS cannot send a USB command before the bus disappears; the lamp keeps its current state and its radar remains armed.
- **Official BenQ app conflict:** Quit the official `iScreenBar` app while using `iScreenBar Control` so both apps do not overwrite each other's settings. A non-blocking reminder banner appears at the top of the popover if both run simultaneously.
- **Ad-hoc local builds & Open at Login:** Local builds use ad-hoc signing (`-`), whose code identity changes on each rebuild. Reliable **Open at Login** requires a Developer ID-signed and notarized release installed in `/Applications`.

## Building from Source

Requires Xcode 16+ on macOS:

```sh
# Build Universal Release app -> build/iScreenBar Control.app
./scripts/build-app.sh

# Optional: copy into /Applications (required for Open at Login)
cp -R "build/iScreenBar Control.app" /Applications/

# Run unit test suite
./scripts/build-app.sh --test
```

## Disclaimer & License

iScreenBar Control is an unofficial open-source utility, not affiliated with or endorsed by BenQ or Apple. BenQ and iScreenBar are trademarks of BenQ Corporation. Apple and Studio Display are trademarks of Apple Inc.

Released under the [MIT License](LICENSE).
