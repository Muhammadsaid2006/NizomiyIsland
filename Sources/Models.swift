import AppKit
import SwiftUI

enum IslandTab: String, CaseIterable {
    case music = "Music"
    case shelf = "Shelf"
    case timer = "Timer"
    case system = "System"
    case settings = "Settings"

    var icon: String {
        switch self {
        case .music: return "music.note"
        case .shelf: return "tray.and.arrow.down.fill"
        case .timer: return "timer"
        case .system: return "cpu.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

enum ShelfSubTab: String, CaseIterable, Equatable {
    case files = "files"
    case clipboard = "clipboard"
}

struct ShelfFileItem: Identifiable, Equatable {
    let id: UUID
    let path: String
    let addedAt: Date

    init(id: UUID = UUID(), path: String, addedAt: Date = Date()) {
        self.id = id
        self.path = path
        self.addedAt = addedAt
    }

    var url: URL { URL(fileURLWithPath: path) }
    var fileName: String { url.lastPathComponent }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

struct ClipboardHistoryItem: Identifiable, Equatable {
    let id: UUID
    let text: String
    let copiedAt: Date
    var isPinned: Bool = false

    init(id: UUID = UUID(), text: String, copiedAt: Date = Date(), isPinned: Bool = false) {
        self.id = id
        self.text = text
        self.copiedAt = copiedAt
        self.isPinned = isPinned
    }

    var previewLine: String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct TrackInfo: Equatable {
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var duration: Double = 0
    var elapsedTime: Double = 0
    var playbackRate: Double = 0
    var timestamp: Double = 0
    var isPlaying: Bool = false
    var appName: String = ""
    var bundleId: String = ""
    var artworkHash: String = ""

    var isAvailable: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var trackKey: String {
        "\(title.lowercased())|\(artist.lowercased())|\(Int(duration))"
    }

    func interpolatedElapsed(at nowEpoch: Double = Date().timeIntervalSince1970) -> Double {
        let base = max(0, elapsedTime)
        guard isPlaying, playbackRate > 0.01, timestamp > 0 else {
            return duration > 0 ? min(duration, base) : base
        }
        let delta = max(0, nowEpoch - timestamp)
        let current = base + delta * playbackRate
        return duration > 0 ? min(duration, current) : current
    }
}

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: Double
    let text: String
}

enum LyricsSource: String, Equatable {
    case lrclib = "LRCLIB"
    case musixmatch = "Musixmatch"
    case netease = "NetEase"
    case kugou = "Kugou"
    case none = "—"
}

struct LyricsBundle: Equatable {
    var lines: [LyricLine] = []
    var isSynced: Bool = false
    var source: LyricsSource = .none
    var matchedTitle: String = ""
    var matchedArtist: String = ""

    var isEmpty: Bool { lines.isEmpty }
}

enum LyricsLoadState: Equatable {
    case idle
    case loading
    case loaded(LyricsBundle)
    case notFound
}

enum NotificationPreviewMode: String, CaseIterable, Equatable {
    case fullOnly = "fullOnly"
    case allAlerts = "allAlerts"
    case off = "off"
}

struct NotificationBanner: Identifiable, Equatable {
    let id: UUID = UUID()
    let appName: String
    let bundleId: String
    var title: String
    var subtitle: String
    var body: String
    var isMutedByFocus: Bool = false
    var isGenericFallback: Bool = false
    let receivedAt: Date = Date()

    var dedupKey: String {
        "\(bundleId.isEmpty ? appName : bundleId)|\(title)|\(body)"
    }
}

enum DeviceCategory: String, Equatable {
    case airpodsPro = "AirPods Pro"
    case airpodsMax = "AirPods Max"
    case airpods = "AirPods"
    case headphones = "Headphones"
    case speaker = "Speaker"
    case mouse = "Mouse"
    case keyboard = "Keyboard"
    case gameController = "Controller"
    case bluetooth = "Bluetooth"

    var symbolName: String {
        switch self {
        case .airpodsPro: return "airpodspro"
        case .airpodsMax: return "airpodsmax"
        case .airpods: return "airpods"
        case .headphones: return "headphones"
        case .speaker: return "hifispeaker.fill"
        case .mouse: return "computermouse.fill"
        case .keyboard: return "keyboard.fill"
        case .gameController: return "gamecontroller.fill"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        }
    }
}

struct BluetoothDeviceAlert: Equatable {
    var name: String
    var address: String
    var category: DeviceCategory
    var connected: Bool
    var batteryMain: Int? = nil
    var batteryLeft: Int? = nil
    var batteryRight: Int? = nil
    var batteryCase: Int? = nil
}

struct VolumeHUDInfo: Equatable {
    var level: Double // 0...1
    var isMuted: Bool
    var deviceName: String
}

struct BrightnessHUDInfo: Equatable {
    var level: Double // 0...1
}

struct DriveHUDInfo: Equatable {
    var name: String
    var path: String
    var mounted: Bool
}

struct DownloadHUDInfo: Equatable {
    var fileName: String
    var filePath: String
}

struct TrackSneakPeek: Equatable {
    var title: String
    var artist: String
    var appName: String
    var bundleId: String
}

// Unified transient HUD event rendered smoothly in the notch when an OS/hardware action occurs
enum TransientHUD: Equatable {
    case trackChanged(TrackSneakPeek)
    case power(pluggedIn: Bool, percent: Int)
    case bluetooth(BluetoothDeviceAlert)
    case audioRoute(name: String, category: DeviceCategory)
    case volume(VolumeHUDInfo)
    case brightness(BrightnessHUDInfo)
    case capsLock(enabled: Bool)
    case drive(DriveHUDInfo)
    case download(DownloadHUDInfo)
    case timerDone
}

struct PowerInfo: Equatable {
    var percent: Int = 100
    var isCharging: Bool = false
    var isPluggedIn: Bool = false
    var timeRemainingMinutes: Int? = nil
}

struct SystemStats: Equatable {
    var cpuPercent: Double = 0
    var ramUsedGB: Double = 0
    var ramTotalGB: Double = 16
    var diskFreeGB: Double = 0
    var uptimeText: String = "—"
}

// MARK: - Formatting & Visual Helpers

func formatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
}

func inferDeviceCategory(name: String, minorType: String = "", productID: String = "", cod: UInt32 = 0) -> DeviceCategory {
    let lower = name.lowercased()
    let minor = minorType.lowercased()
    let pid = productID.lowercased()

    if lower.contains("airpods pro") || pid == "0x200e" || pid == "0x2014" || pid == "0x2024" {
        return .airpodsPro
    }
    if lower.contains("airpods max") || pid == "0x200a" || pid == "0x201f" {
        return .airpodsMax
    }
    if lower.contains("airpods") || pid == "0x2002" || pid == "0x200f" || pid == "0x2013" || pid == "0x2019" {
        return .airpods
    }
    if lower.contains("headphone") || lower.contains("buds") || lower.contains("beats") || lower.contains("sony wh") || lower.contains("xm") || minor.contains("headset") || minor.contains("headphone") {
        return .headphones
    }
    if lower.contains("speaker") || lower.contains("homepod") || minor.contains("speaker") {
        return .speaker
    }
    if lower.contains("mouse") || lower.contains("mx master") || minor.contains("mouse") {
        return .mouse
    }
    if lower.contains("keyboard") || minor.contains("keyboard") {
        return .keyboard
    }
    if lower.contains("xbox") || lower.contains("dualsense") || lower.contains("dualshock") || lower.contains("controller") || minor.contains("gamepad") {
        return .gameController
    }
    // Check Bluetooth CoD major class (Audio/Video = 0x0400)
    if ((cod >> 8) & 0x1F) == 0x04 {
        return .headphones
    }
    return .bluetooth
}

func extractAccentColor(from image: NSImage?) -> Color {
    guard let image = image,
          let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else {
        return Color.white
    }

    let w = rep.pixelsWide
    let h = rep.pixelsHigh
    guard w > 0, h > 0 else { return Color.white }

    var rSum: Double = 0, gSum: Double = 0, bSum: Double = 0, count: Double = 0
    let stepX = max(1, w / 14)
    let stepY = max(1, h / 14)

    for y in stride(from: 0, to: h, by: stepY) {
        for x in stride(from: 0, to: w, by: stepX) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let br = Double(c.brightnessComponent)
            let sat = Double(c.saturationComponent)
            if br > 0.22 && br < 0.92 && sat > 0.22 {
                let wt = 0.5 + sat * 1.5
                rSum += Double(c.redComponent) * wt
                gSum += Double(c.greenComponent) * wt
                bSum += Double(c.blueComponent) * wt
                count += wt
            }
        }
    }

    guard count > 0 else { return Color.white }
    var r = rSum / count, g = gSum / count, b = bSum / count
    let maxC = max(r, max(g, b))
    if maxC > 0 && maxC < 0.82 {
        let boost = 0.82 / maxC
        r = min(1.0, r * boost); g = min(1.0, g * boost); b = min(1.0, b * boost)
    }
    return Color(red: r, green: g, blue: b)
}
