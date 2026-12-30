# NizomiyIsland

[![Website](https://img.shields.io/badge/Website-Live%20Demo-000000?style=flat-square&logo=apple)](https://muhammadsaid2006.github.io/NizomiyIsland/)
[![Release](https://img.shields.io/github/v/release/Muhammadsaid2006/NizomiyIsland?style=flat-square&color=30d158)](https://github.com/Muhammadsaid2006/NizomiyIsland/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111111?style=flat-square)](https://github.com/Muhammadsaid2006/NizomiyIsland/releases/latest)
[![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](https://github.com/Muhammadsaid2006/NizomiyIsland)

An ultra-lightweight (**~1 MB DMG**) native Swift 6 **Dynamic Island** for macOS (Apple Silicon, macOS 14–27+, notched & non-notched Macs) — pure matte OLED black, iOS liquid water-wave physics, multi-app music switching, 4-source synced lyrics, **File Shelf + AirDrop**, **Clipboard History**, native Volume/Brightness HUD replacement, and live **O'zbek / Русский / English** UI.

🌐 **Official Website & Interactive Preview:** https://muhammadsaid2006.github.io/NizomiyIsland/

---

## Install

### Option 1 — Homebrew (Recommended, 1 Command)
```bash
brew tap Muhammadsaid2006/tap
brew install --cask nizomiy-island --no-quarantine
```

### Option 2 — Direct Download (Beta `.dmg`)
👉 **[Download `NizomiyIsland_Beta.dmg`](https://github.com/Muhammadsaid2006/NizomiyIsland/releases/latest/download/NizomiyIsland_Beta.dmg)** *(Apple Silicon — M1 / M2 / M3 / M4 / M5)*

1. Open `NizomiyIsland_Beta.dmg` and drag **NizomiyIsland.app** into **Applications**.
2. On first launch (unsigned open-source Beta), run once in Terminal:
   ```bash
   xattr -cr /Applications/NizomiyIsland.app
   ```
   *(or open **System Settings → Privacy & Security → Open Anyway**).*
3. *(Optional)* Grant **Accessibility / System & App Protection Override** in **System Settings → Privacy & Security** to replace macOS's native Volume & Brightness HUD and enable full notification message previews.

---

## Features (v5.0 Beta)

- **File Shelf + 1-Click AirDrop:** Drag any file straight to the notch (auto-expands immediately to Shelf!), drag back out into Telegram, Chrome, Mail, or Finder, or share via native macOS AirDrop.
- **Private Clipboard History (Last 20 Items):** Pin important snippets, click any item to re-copy instantly, and automatically skips password managers (`org.nspasteboard.ConcealedType`).
- **Multi-App Now Playing Switcher + `Solo`:** Simultaneously detects **Yandex Music, Chrome / YouTube, Spotify, Apple Music, Safari, and VLC** via a custom multi-client `MediaRemote` Objective-C bridge — Smart Auto priority, manual player lock, and 1-click **Solo** (pause other players).
- **4-Source Synced Lyrics Engine:** Searches **LRCLIB**, **NetEase Cloud Music**, **Kugou Music**, and **Musixmatch** with crisp Apple Music–style smooth spring transitions, dual-language YouTube title cleaner, under-notch live lyrics glide, and `-1s / 0s / +1s` sync offset.
- **Automatic Song-Change Pop-Up:** Smooth animated card whenever a song advances to the next track.
- **Native Volume & Brightness HUD Replacement:** Intercepts hardware media keys (`CGEventTap` + `CoreAudio` + `DisplayServices`, including `Option + Shift` 1/64 micro-steps) so only NizomiyIsland's HUD appears.
- **Universal Notifications (`Full Text` / `All` / `Off`):** Dual-engine capture (`usernoted` stream + `AXObserver` live banner enricher) with optional native banner auto-dismiss.
- **AirPods & Hardware HUDs (~0% Idle CPU):** Live **Left / Right / Case** AirPods battery pills, Audio Output switching, 0ms IOKit Charging flash, External Drives, `~/Downloads` watcher, Caps Lock, Timer (`1m / 5m / 15m / 25m`), and on-demand CPU/Memory/Disk monitor.
- **3 Languages Built-In (`O'zbek` / `Русский` / `English`):** Instant live switching with zero restart.
- **Zero Bloat Architecture:** ~1 MB DMG, zero Electron, zero external libraries, works on both notched MacBooks and non-notched Macs / external displays.

---

## Build from Source (No Xcode Required)

Requires macOS Command Line Tools (`xcode-select --install`) on Apple Silicon:

```bash
git clone https://github.com/Muhammadsaid2006/NizomiyIsland.git
cd NizomiyIsland
chmod +x build.sh
./build.sh
```

To package a standalone `.dmg`:
```bash
./package_dmg.sh
```

## License

MIT
