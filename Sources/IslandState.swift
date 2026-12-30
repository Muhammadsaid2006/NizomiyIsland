import AppKit
import Combine
import SwiftUI

@MainActor
final class IslandState: ObservableObject {
    // UI State
    @Published var isExpanded: Bool = false
    @Published var isPinnedOpen: Bool = false
    @Published var selectedTab: IslandTab = .music
    @Published var showLyricsDrawer: Bool = false
    @Published var compactLyricsTicker: Bool = UserDefaults.standard.bool(forKey: "compactLyricsTicker") {
        didSet { UserDefaults.standard.set(compactLyricsTicker, forKey: "compactLyricsTicker") }
    }

    // Geometry (exact MacBook Air M4 / multi-display adaptive)
    @Published var notchWidth: CGFloat = 156
    @Published var notchHeight: CGFloat = 28

    // Universal Now Playing
    @Published var track: TrackInfo = TrackInfo()
    @Published var artwork: NSImage? = nil
    @Published var accentColor: Color = Color(red: 0.25, green: 0.85, blue: 0.55)
    @Published var liveElapsed: Double = 0

    // 4-Source Lyrics
    @Published var lyricsState: LyricsLoadState = .idle
    @Published var activeLyricIndex: Int = -1
    @Published var lyricsOffsetSeconds: Double = 0 // manual sync adjustment for YouTube MV intros!
    private var trackOffsets: [String: Double] = [:]
    private var lastFetchedTrackKey: String = ""
    private var lyricsTask: Task<Void, Never>?

    // Universal Notifications
    @Published var activeNotification: NotificationBanner? = nil
    @Published var activeNotificationIcon: NSImage? = nil
    @Published var notificationHistory: [NotificationBanner] = []
    @Published var notificationsTrusted: Bool = AXIsProcessTrusted()

    // Power / Charging
    @Published var power: PowerInfo = PowerInfo()
    @Published var showingPowerBanner: Bool = false

    // Timer
    @Published var timerTotal: Int = 0
    @Published var timerRemaining: Int = 0
    @Published var timerRunning: Bool = false
    @Published var showingTimerDone: Bool = false

    // System + Clock
    @Published var stats: SystemStats = SystemStats()
    @Published var clockText: String = ""
    @Published var dateText: String = ""

    // Subsystems
    private var mediaClient: MediaRemoteClient?
    private var powerMonitor: PowerMonitor?
    private var notificationMonitor: NotificationMonitor?
    private let sampler = SystemSampler()

    // Timers / debounce
    private var fastTickTimer: Timer?
    private var slowTickTimer: Timer?
    private var bannerDismissItem: DispatchWorkItem?
    private var powerDismissItem: DispatchWorkItem?
    private var timerDoneDismissItem: DispatchWorkItem?

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE, d MMM"; return f
    }()

    // MARK: - Dynamic Sizing

    var currentSize: CGSize {
        if isExpanded {
            let h: CGFloat = (selectedTab == .music && showLyricsDrawer) ? 316 : 186
            return CGSize(width: 448, height: h)
        }
        if activeNotification != nil {
            return CGSize(width: 356, height: 64)
        }
        if showingPowerBanner || showingTimerDone {
            return CGSize(width: notchWidth + 138, height: notchHeight)
        }
        if timerRunning {
            return CGSize(width: notchWidth + 120, height: notchHeight)
        }
        if track.isPlaying {
            if compactLyricsTicker, let line = currentLyricText, !line.isEmpty {
                return CGSize(width: min(440, max(notchWidth + 180, CGFloat(line.count) * 6.8 + notchWidth + 80)), height: notchHeight)
            }
            return CGSize(width: notchWidth + 92, height: notchHeight)
        }
        if power.percent <= 20 && !power.isPluggedIn {
            return CGSize(width: notchWidth + 92, height: notchHeight)
        }
        return CGSize(width: notchWidth, height: notchHeight)
    }

    var currentLyricText: String? {
        guard case .loaded(let bundle) = lyricsState, bundle.isSynced,
              activeLyricIndex >= 0, activeLyricIndex < bundle.lines.count else { return nil }
        return bundle.lines[activeLyricIndex].text
    }

    // MARK: - Lifecycle

    func start() {
        updateClock()

        // 1. Hardware 0ms Power Monitor
        powerMonitor = PowerMonitor { [weak self] info, pluggedChanged in
            guard let self = self else { return }
            self.power = info
            if pluggedChanged {
                self.triggerPowerFlash()
            }
        }

        // 2. Universal MediaRemote Bridge (Yandex Music, Chrome/YouTube, Spotify, Apple Music, Safari, etc.)
        mediaClient = MediaRemoteClient { [weak self] info, newArt, cleared in
            Task { @MainActor in
                self?.handleMediaUpdate(info, newArtwork: newArt, artworkCleared: cleared)
            }
        }
        mediaClient?.start()

        // 3. Universal Notification Monitor (Telegram, AyuGram, WhatsApp, Chrome, Mail, etc.)
        notificationMonitor = NotificationMonitor(
            onBanner: { [weak self] banner in
                self?.presentNotification(banner)
            },
            onTrustChanged: { [weak self] trusted in
                self?.notificationsTrusted = trusted
            }
        )
        notificationMonitor?.start()

        // 4. Slow 1Hz loop (clock, timer countdown, on-demand system stats)
        slowTickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleSlowTick()
            }
        }

        // 5. Fast 5Hz playback progress + synced lyrics highlighter (ONLY active when playing & visible!)
        fastTickTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleFastTick()
            }
        }
    }

    func shutdown() {
        fastTickTimer?.invalidate()
        slowTickTimer?.invalidate()
        mediaClient?.stop()
        notificationMonitor?.stop()
        lyricsTask?.cancel()
    }

    // MARK: - Media & 4-Source Lyrics Handling

    private func handleMediaUpdate(_ info: TrackInfo, newArtwork: NSImage?, artworkCleared: Bool) {
        let prevKey = track.trackKey
        track = info
        liveElapsed = info.interpolatedElapsed()

        if let art = newArtwork {
            artwork = art
            accentColor = extractAccentColor(from: art)
        } else if artworkCleared || !info.isAvailable {
            artwork = nil
            accentColor = Color(red: 0.25, green: 0.85, blue: 0.55)
        }

        if info.isAvailable && info.trackKey != prevKey {
            lastFetchedTrackKey = info.trackKey
            lyricsOffsetSeconds = trackOffsets[info.trackKey] ?? 0
            activeLyricIndex = -1
            fetchLyricsForCurrentTrack()
        } else if !info.isAvailable {
            lastFetchedTrackKey = ""
            lyricsState = .idle
            activeLyricIndex = -1
        } else {
            updateActiveLyricIndex()
        }
    }

    func fetchLyricsForCurrentTrack(force: Bool = false) {
        let current = track
        guard current.isAvailable else {
            lyricsState = .idle
            return
        }
        lyricsTask?.cancel()
        lyricsState = .loading
        activeLyricIndex = -1

        let expectedKey = current.trackKey
        lyricsTask = Task { [weak self] in
            let bundle = await LyricsEngine.shared.fetchLyrics(for: current)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self = self, self.track.trackKey == expectedKey else { return }
                if let bundle = bundle, !bundle.isEmpty {
                    self.lyricsState = .loaded(bundle)
                    self.updateActiveLyricIndex()
                } else {
                    self.lyricsState = .notFound
                }
            }
        }
    }

    func adjustLyricsOffset(_ delta: Double) {
        lyricsOffsetSeconds = max(-30, min(30, lyricsOffsetSeconds + delta))
        if track.isAvailable {
            trackOffsets[track.trackKey] = lyricsOffsetSeconds
        }
        updateActiveLyricIndex()
    }

    func resetLyricsOffset() {
        lyricsOffsetSeconds = 0
        if track.isAvailable {
            trackOffsets[track.trackKey] = 0
        }
        updateActiveLyricIndex()
    }

    private func updateActiveLyricIndex() {
        guard case .loaded(let bundle) = lyricsState, bundle.isSynced, !bundle.lines.isEmpty else {
            if activeLyricIndex != -1 { activeLyricIndex = -1 }
            return
        }
        // Positive offset delays lyrics (useful when YouTube music video has an intro!)
        let adjusted = liveElapsed - lyricsOffsetSeconds + 0.25
        var idx = -1
        for i in 0..<bundle.lines.count {
            if bundle.lines[i].time <= adjusted {
                idx = i
            } else {
                break
            }
        }
        if idx != activeLyricIndex {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                activeLyricIndex = idx
            }
        }
    }

    // Transport Controls
    func playPause() { mediaClient?.sendCommand("playpause") }
    func nextTrack() { mediaClient?.sendCommand("next") }
    func prevTrack() { mediaClient?.sendCommand("prev") }
    func seek(to seconds: Double) {
        liveElapsed = seconds
        mediaClient?.sendCommand(String(format: "seek:%.2f", seconds))
        updateActiveLyricIndex()
    }

    func toggleLyricsDrawer() {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.78)) {
            showLyricsDrawer.toggle()
        }
        if showLyricsDrawer && track.isAvailable {
            if case .idle = lyricsState {
                fetchLyricsForCurrentTrack()
            }
        }
    }

    // MARK: - Notifications

    func presentNotification(_ banner: NotificationBanner) {
        bannerDismissItem?.cancel()
        notificationHistory.insert(banner, at: 0)
        if notificationHistory.count > 12 {
            notificationHistory.removeLast()
        }
        activeNotificationIcon = notificationMonitor?.iconForBanner(banner)
        withAnimation(.spring(response: 0.36, dampingFraction: 0.74)) {
            activeNotification = banner
        }

        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    self?.activeNotification = nil
                }
            }
        }
        bannerDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.8, execute: item)
    }

    func dismissNotification() {
        bannerDismissItem?.cancel()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            activeNotification = nil
        }
    }

    func openActiveNotification() {
        guard let banner = activeNotification else { return }
        notificationMonitor?.activateApp(for: banner)
        dismissNotification()
    }

    func requestNotificationPermission() {
        notificationMonitor?.requestAccessibilityPrompt()
    }

    func triggerTestNotification() {
        let sample = NotificationBanner(
            appName: "Telegram",
            bundleId: "ru.keepcoder.Telegram",
            title: "NizomiyIsland",
            subtitle: "",
            body: "Telegram va barcha ilova xabarlari shu yerda silliq chiqadi!"
        )
        presentNotification(sample)
    }

    // MARK: - Expand / Collapse / Power / Timer

    func setExpanded(_ value: Bool) {
        guard isExpanded != value else { return }
        if value {
            updateClock()
            stats = sampler.sample()
            liveElapsed = track.interpolatedElapsed()
            updateActiveLyricIndex()
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
            isExpanded = value
        }
    }

    func triggerPowerFlash() {
        powerDismissItem?.cancel()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) {
            showingPowerBanner = true
        }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    self?.showingPowerBanner = false
                }
            }
        }
        powerDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: item)
    }

    func startTimer(minutes: Int) {
        timerDoneDismissItem?.cancel()
        showingTimerDone = false
        timerTotal = minutes * 60
        timerRemaining = timerTotal
        timerRunning = true
    }

    func toggleTimer() {
        guard timerTotal > 0 else { return }
        timerRunning.toggle()
    }

    func resetTimer() {
        timerRunning = false
        timerTotal = 0
        timerRemaining = 0
        showingTimerDone = false
    }

    func timerFormatted() -> String {
        String(format: "%02d:%02d", timerRemaining / 60, timerRemaining % 60)
    }

    // MARK: - Tick Loops

    private func updateClock() {
        let now = Date()
        clockText = timeFormatter.string(from: now)
        dateText = dateFormatter.string(from: now)
    }

    private func handleFastTick() {
        guard track.isPlaying && (isExpanded || (compactLyricsTicker && currentLyricText != nil)) else { return }
        liveElapsed = track.interpolatedElapsed()
        updateActiveLyricIndex()
    }

    private func handleSlowTick() {
        if isExpanded {
            updateClock()
            stats = sampler.sample()
        }
        if timerRunning {
            if timerRemaining > 0 {
                timerRemaining -= 1
            } else {
                timerRunning = false
                timerTotal = 0
                withAnimation(.spring(response: 0.34, dampingFraction: 0.75)) {
                    showingTimerDone = true
                }
                NSSound(named: "Glass")?.play()
                timerDoneDismissItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                            self?.showingTimerDone = false
                        }
                    }
                }
                timerDoneDismissItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: item)
            }
        }
    }
}
