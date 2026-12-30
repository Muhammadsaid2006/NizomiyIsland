import AppKit
import SwiftUI

enum IslandTab: String, CaseIterable {
    case music = "Music"
    case timer = "Timer"
    case system = "System"
    case settings = "Settings"

    var icon: String {
        switch self {
        case .music: return "music.note"
        case .timer: return "timer"
        case .system: return "cpu.fill"
        case .settings: return "gearshape.fill"
        }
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
    let time: Double // seconds (-1 for unsynced plain lines)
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

struct NotificationBanner: Identifiable, Equatable {
    let id: UUID = UUID()
    let appName: String
    let bundleId: String
    let title: String
    let subtitle: String
    let body: String
    let receivedAt: Date = Date()

    var dedupKey: String {
        "\(appName)|\(title)|\(subtitle)|\(body)"
    }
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

// MARK: - Helpers

func formatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    let m = total / 60
    let s = total % 60
    return String(format: "%d:%02d", m, s)
}

func extractAccentColor(from image: NSImage?) -> Color {
    guard let image = image,
          let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else {
        return Color(red: 0.25, green: 0.85, blue: 0.55)
    }

    let w = rep.pixelsWide
    let h = rep.pixelsHigh
    guard w > 0, h > 0 else { return Color.green }

    var rSum: Double = 0
    var gSum: Double = 0
    var bSum: Double = 0
    var count: Double = 0

    let stepX = max(1, w / 16)
    let stepY = max(1, h / 16)

    for y in stride(from: 0, to: h, by: stepY) {
        for x in stride(from: 0, to: w, by: stepX) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let brightness = Double(c.brightnessComponent)
            let saturation = Double(c.saturationComponent)
            if brightness > 0.2 && brightness < 0.92 && saturation > 0.22 {
                let weight = 0.5 + saturation * 1.5
                rSum += Double(c.redComponent) * weight
                gSum += Double(c.greenComponent) * weight
                bSum += Double(c.blueComponent) * weight
                count += weight
            }
        }
    }

    guard count > 0 else { return Color(red: 0.35, green: 0.82, blue: 1.0) }
    var r = rSum / count
    var g = gSum / count
    var b = bSum / count

    // Boost vibrancy slightly so it glows nicely on pure black
    let maxC = max(r, max(g, b))
    if maxC > 0 && maxC < 0.78 {
        let boost = 0.78 / maxC
        r = min(1.0, r * boost)
        g = min(1.0, g * boost)
        b = min(1.0, b * boost)
    }
    return Color(red: r, green: g, blue: b)
}
