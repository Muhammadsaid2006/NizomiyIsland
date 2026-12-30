# NizomiyIsland

A native Swift 6 **Dynamic Island** for macOS (Apple Silicon, macOS 14–27+, notched & non-notched Macs) — pure matte OLED black, iOS liquid water-wave physics, multi-app music switching, 4-source synced lyrics, native Volume/Brightness HUD replacement, and instant system alerts in **O'zbek, Русский, and English**.

## Download (Free Beta)

👉 **[Download `NizomiyIsland_Beta.dmg`](https://github.com/Muhammadsaid2006/NizomiyIsland/releases/latest)** *(Apple Silicon — M1 / M2 / M3 / M4 / M5, macOS 14+)*

### Quick Install
1. Open `NizomiyIsland_Beta.dmg` and drag **NizomiyIsland.app** into **Applications**.
2. Since this Beta build is not notarized with a paid Apple Developer ID yet, on first launch either:
   - Run once in Terminal:
     ```bash
     xattr -cr /Applications/NizomiyIsland.app
     ```
   - Or open **System Settings → Privacy & Security → Open Anyway**.
3. *(Optional)* Grant **Accessibility / System & App Protection Override** (`System Settings → Privacy & Security`) to replace macOS's native Volume & Brightness HUD and enable full notification message previews.

---

## Features (Beta v4.2.5)

- **Seamless Bezel-Connected OLED Design:** Adapts automatically to every MacBook notch width/height (`safeAreaInsets`) as well as non-notched Macs and external displays, keeping compact left/right wings clear of the camera and menu bar chevrons.
- **3 Languages Built-In (`O'zbek` / `Русский` / `English`):** Instant live switching in Settings or the Menu Bar with zero restart.
- **iOS Liquid Physics:** Weighted elastic water-wave bloom on expand (`mass: 1.45, stiffness: 155, damping: 16.5`) paired with critically-damped collapse (`0%` undershoot into the notch).
- **Multi-App Now Playing Switcher:** Detects all active players simultaneously (**Yandex Music, Chrome / YouTube, Spotify, Apple Music, Safari, VLC**) via a custom multi-client `MediaRemote` Objective-C bridge, with Smart Auto priority, manual player lock, **Auto**, and **Solo** (pause other players).
- **Automatic Song-Change Pop-Up:** Smooth animated card whenever a track finishes and advances to the next song.
- **4-Source Synced Lyrics Engine:** Searches **LRCLIB**, **NetEase Cloud Music**, **Kugou Music**, and **Musixmatch** with Apple Music–style smooth spring focus, under-notch live lyrics glide, dual-language YouTube title cleaner, disk cache, and `-1s / 0s / +1s` offset control.
- **Native macOS Volume & Brightness HUD Replacement:** Intercepts hardware media keys (`CGEventTap` + `CoreAudio` + `DisplayServices`, including `Option + Shift` 1/64 micro-steps) so only NizomiyIsland's HUD appears.
- **Universal Notifications (`Full Text` / `All` / `Off`):** Dual-engine notification monitor (`usernoted` stream + `AXObserver` live banner enricher) with optional native banner auto-dismiss.
- **AirPods & Hardware Action HUDs (~0% Idle CPU):** Instant AirPods/Bluetooth connect alerts with **Left / Right / Case** battery pills, Audio Output switching, 0ms IOKit Charging flash (protected from automatic AC brightness shifts), External Drive mount/eject, `~/Downloads` completion alerts, Caps Lock indicator, Timer (`1m / 5m / 15m / 25m`), and on-demand CPU/Memory/Disk monitor.

---

## Build from Source (No Xcode Required)

Requires macOS Command Line Tools (`xcode-select --install`) on Apple Silicon:

```bash
git clone https://github.com/Muhammadsaid2006/NizomiyIsland.git
cd NizomiyIsland
chmod +x build.sh
./build.sh
```

## License

MIT
