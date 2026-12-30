# NizomiyIsland

A native Swift 6 **Dynamic Island** for notched MacBooks (macOS 14–27+ / Apple Silicon) built for zero bloat, iOS liquid water-wave physics, native Volume/Brightness OSD replacement, multi-app music switching, and instant reaction to every system action.

## Features (v4.0)

- **True iOS Liquid / Water-Wave Physics:** Custom weighted elastic springs (`mass: 1.45, stiffness: 155, damping: 16.5`) with smooth scale + gaussian blur content transitions so every morph starts gracefully and settles with an authentic iOS Dynamic Island ripple.
- **Native macOS Volume & Brightness OSD Replacement:** Intercepts hardware Volume Up/Down/Mute and Brightness Up/Down keys (`CGEventTap` + `CoreAudio` + `DisplayServices`), including `Option + Shift` 1/64 micro-steps, so **only** NizomiyIsland's HUD appears — backed by a zero-drift brightness watcher for Control Center sliders.
- **Multi-App Now Playing Switcher:** Detects **every** active audio player simultaneously (e.g., **Yandex Music + Google Chrome / YouTube + Spotify + Apple Music**) via a custom multi-client `MediaRemote` Objective-C bridge:
  - Smart Auto-Priority follows the app that most recently started playing.
  - One-click **Source Switcher** pills to lock control & lyrics to any player, plus **Auto** reset and **Solo** (pause other active players).
  - Targeted per-app Play/Pause, Next, Previous, and Seek commands.
- **Automatic Song-Change Pop-Up ("Track Sneak Peek"):** Whenever a track finishes and advances to a new song, an animated OLED card smoothly ripples out with album art, track title, artist, app name, and live equalizer — click to jump directly into Music & Lyrics.
- **4-Source Synced Lyrics Engine:** Searches **LRCLIB**, **NetEase Cloud Music**, **Kugou Music**, and **Musixmatch** (with dual-language YouTube title parser, anti-honeypot validation, disk cache, optional compact notch lyrics ticker, and `-1s / 0s / +1s` sync offset).
- **Dual-Engine Universal Notifications:**
  - **Engine A (Zero-Permission Unified Stream):** Captures incoming notifications from **Telegram, AyuGram, WhatsApp, Chrome, Mail, Messages, Slack, and any macOS app** within ~50ms via `usernoted`, even with Focus / Do Not Disturb active.
  - **Engine B (Live Banner Enricher):** Captures full sender name and message body when Accessibility is enabled and Focus is off.
- **AirPods & Hardware Action HUDs (~0% Idle CPU):** Instant AirPods/Bluetooth alerts with live **Left / Right / Case** battery pills, Audio Output switches, 0ms IOKit Charging flash, External Drive mount/eject (click to open), `~/Downloads` completion alerts (click to reveal), and Caps Lock indicator.
- **Pure Apple Matte OLED Design:** Seamless cubic-Bezier concave top ears, zero neon glow or colored borders, native **SF Pro** typography, Timer (`1m / 5m / 15m / 25m`), and on-demand CPU/Memory/Disk monitor.

## Build & Install (No Xcode Required)

Requires macOS Command Line Tools (`xcode-select --install`) on Apple Silicon:

```bash
chmod +x build.sh
./build.sh
```

## Permissions

- **Accessibility** (`System Settings → Privacy & Security → Accessibility → NizomiyIsland`): enables replacing the native macOS Volume/Brightness HUD and reading full notification sender/message previews.

## License

MIT
