# NizomiyIsland

A fast, ultra-lightweight, native Swift **Dynamic Island** for notched MacBooks (macOS 14+ / Apple Silicon).

## Features

- **Universal Now Playing (Any App):** Captures live track metadata, album art, dominant accent color, timeline progress, and playback controls from **Yandex Music, Google Chrome / YouTube, Spotify, Apple Music, Safari, VLC**, and any macOS player via a custom `MediaRemote` Objective-C bridge.
- **4-Source Synced Lyrics Engine:** Automatically cleans YouTube/browser titles (plus Deezer normalization) and searches across 4 major lyrics databases:
  1. **LRCLIB**
  2. **Musixmatch**
  3. **NetEase Cloud Music**
  4. **Kugou Music**
  - Dedicated **Lyrics** toggle right next to the track, auto-scrolling synced lyrics with source badge, local disk cache, optional compact lyrics ticker in the closed notch, and **`-1s / +1s` sync offset** buttons for YouTube music video intros.
- **Universal App Notifications:** Intercepts live macOS notifications from **Telegram, AyuGram, WhatsApp, Messages, Chrome, Mail, Slack**, and any app via macOS `NotificationCenter` Accessibility (`AXObserver`), displaying an animated pill with real app icon and click-to-open action.
- **0ms Hardware Charging Flash:** Uses `IOKit` (`IOPSNotificationCreateRunLoopSource`) to trigger an instant charging indicator the moment MagSafe or USB-C connects.
- **Timer & System Monitor:** Built-in Pomodoro/countdown timer (`1m / 5m / 15m / 25m`) and on-demand CPU, RAM, Disk, and Uptime monitor (zero background polling when collapsed).
- **Smooth iOS Spring Physics:** Custom concave-ear notch geometry with hover dwell & exit hysteresis, Pin-open support, and near-zero idle CPU.

## Build & Install (No Xcode Required)

Requires macOS Command Line Tools (`xcode-select --install`) on Apple Silicon:

```bash
chmod +x build.sh
./build.sh
```

This compiles `Bridge/MediaBridge.m` and all Swift 6 sources under `Sources/`, bundles `/Applications/NizomiyIsland.app`, ad-hoc signs it, and launches it.

## License

MIT
