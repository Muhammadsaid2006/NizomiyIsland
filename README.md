# NizomiyIsland

A native Swift 6 **Dynamic Island** for notched MacBooks (macOS 14–27+ / Apple Silicon) built for zero bloat, buttery Apple spring physics, and instant reaction to every system action.

## Features (v3.0)

- **Dual-Engine Universal Notifications:**
  - **Engine A (Zero-Permission Unified Stream):** Captures incoming notifications from **Telegram, AyuGram, WhatsApp, Chrome, Mail, Messages, Slack, and any macOS app** within ~50ms via `usernoted` — works out of the box **even with Focus / Do Not Disturb enabled** and **without Accessibility permissions**.
  - **Engine B (Live Banner Enricher):** When Accessibility is enabled and Focus is off, enriches live banners with full sender name and message body, with click-to-open app action and alert history.
- **AirPods & Bluetooth Device HUD:** Instant connect/disconnect animations for **AirPods Pro, AirPods Max, AirPods, headphones, mice, keyboards, and game controllers** via `IOBluetooth`, with live **Left / Right / Case** battery pills.
- **Instant Hardware & OS Action HUDs (Event-Driven, ~0% Idle CPU):**
  - **Volume & Mute** (`CoreAudio` property listeners)
  - **Display Brightness** (`DisplayServices` native change notifications)
  - **Audio Output Switching** (Speakers ↔ AirPods ↔ Headphones)
  - **0ms Hardware Charging Flash** (`IOKit` power interrupt)
  - **External Drive / USB Mount & Eject** (click to open in Finder)
  - **Download Complete Alerts** (`~/Downloads` `DispatchSource` watcher — click to reveal in Finder)
  - **Caps Lock ON/OFF** indicator
- **Universal Now Playing (Any App):** Captures live track metadata, album artwork, scrubbable timeline, and transport controls from **Yandex Music, Google Chrome / YouTube, Spotify, Apple Music, Safari, VLC**, and any macOS player via a custom `MediaRemote` Objective-C bridge.
- **4-Source Synced Lyrics Engine:** Automatic YouTube/browser title cleaner + Deezer normalizer searching **LRCLIB**, **Musixmatch**, **NetEase Cloud Music**, and **Kugou Music**, with Apple Music-style vertical fade mask, local disk cache, optional compact notch lyrics ticker, and **`-1s / 0s / +1s` sync offset** for music video intros.
- **Pure Apple Matte OLED Design:** Seamless cubic-Bezier concave top ears, zero neon glow or outline artifacts, native **SF Pro** typography with tabular digits, single unified spring physics, Timer (`1m / 5m / 15m / 25m`), and on-demand CPU/Memory/Disk monitor.

## Build & Install (No Xcode Required)

Requires macOS Command Line Tools (`xcode-select --install`) on Apple Silicon:

```bash
chmod +x build.sh
./build.sh
```

## License

MIT
