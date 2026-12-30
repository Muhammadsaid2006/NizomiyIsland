import AppKit
import Combine
import SwiftUI

@MainActor
final class IslandState: ObservableObject {
    // Unified Spring Physics (single source of truth — smooth, critically damped, zero jitter)
    static let morphSpring = Animation.spring(response: 0.34, dampingFraction: 0.84, blendDuration: 0.08)

    // UI State
    @Published var isExpanded: Bool = false
    @Published var isPinnedOpen: Bool = false
    @Published var selectedTab: IslandTab = .music
    @Published var showLyricsDrawer: Bool = false
    @Published var compactLyricsTicker: Bool = UserDefaults.standard.bool(forKey: "compactLyricsTicker") {
        didSet { UserDefaults.standard.set(compactLyricsTicker, forKey: "compactLyricsTicker") }
    }

    // Geometry (exact MacBook Air / Pro notch dimensions)
    @Published var notchWidth: CGFloat = 156
    @Published var notchHeight: CGFloat = 28

    // Universal Now Playing
    @Published var track: TrackInfo = TrackInfo()
    @Published var artwork: NSImage? = nil
    @Published var accentColor: Color = Color.white
    @Published var liveElapsed: Double = 0

    // 4-Source Lyrics
    @Published var lyricsState: LyricsLoadState = .idle
    @Published var activeLyricIndex: Int = -1
    @Published var lyricsOffsetSeconds: Double = 0
    private var trackOffsets: [String: Double] = [:]
    private var lyricsTask: Task<Void, Never>?

    // Universal Notifications
    @Published var activeNotification: NotificationBanner? = nil
    @Published var activeNotificationIcon: NSImage? = nil
    @Published var notificationHistory: [NotificationBanner] = []
    @Published var notificationsTrusted: Bool = AXIsProcessTrusted()
    @Published var notificationCenterPid: pid_t = 0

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
        let f = DateFormatter(); f.dateFormat = "EEE, MMM d"; return f
    }()

    // MARK: - Dynamic Island Sizing

    static let expandedWidth: CGFloat = 432

    var currentSize: CGSize {
        if isExpanded {
            let h: CGFloat = (selectedTab == .music && showLyricsDrawer) ? 344 : 186
            return CGSize(width: Self.expandedWidth, height: h)
        }
        if activeNotification != nil {
            return CGSize(width: 356, height: 66)
        }
        if showingPowerBanner || showingTimerDone {
            return CGSize(width: notchWidth + 134, height: notchHeight)
        }
        if timerRunning {
            return CGSize(width: notchWidth + 116, height: notchHeight)
        }
        if track.isPlaying {
            if compactLyricsTicker, let line = currentLyricText, !line.isEmpty {
                let targetW = min(432, max(notchWidth + 180, CGFloat(line.count) * 6.5 + notchWidth + 76))
                return CGSize(width: targetW, height: notchHeight)
            }
            return CGSize(width: notchWidth + 88, height: notchHeight)
        }
        if power.percent <= 20 && !power.isPluggedIn {
            return CGSize(width: notchWidth + 88, height: notchHeight)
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

        powerMonitor = PowerMonitor { [weak self] info, pluggedChanged in
            guard let self = self else { return }
            self.power = info
            if pluggedChanged {
                self.triggerPowerFlash()
            }
        }

        mediaClient = MediaRemoteClient { [weak self] info, newArt, cleared in
            Task { @MainActor in
                self?.handleMediaUpdate(info, newArtwork: newArt, artworkCleared: cleared)
            }
        }
        mediaClient?.start()

        notificationMonitor = NotificationMonitor(
            onBanner: { [weak self] banner in
                self?.presentNotification(banner)
            },
            onStatusChanged: { [weak self] trusted, pid in
                self?.notificationsTrusted = trusted
                self?.notificationCenterPid = pid
            }
        )
        notificationMonitor?.start()

        slowTickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleSlowTick()
            }
        }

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

    // MARK: - Media & 4-Source Lyrics

    private func handleMediaUpdate(_ info: TrackInfo, newArtwork: NSImage?, artworkCleared: Bool) {
        let prevKey = track.trackKey
        let prevPlaying = track.isPlaying

        if prevPlaying != info.isPlaying && !isExpanded {
            withAnimation(Self.morphSpring) {
                track = info
            }
        } else {
            track = info
        }
        liveElapsed = info.interpolatedElapsed()

        if let art = newArtwork {
            artwork = art
            accentColor = extractAccentColor(from: art)
        } else if artworkCleared || !info.isAvailable {
            artwork = nil
            accentColor = Color.white
        }

        if info.isAvailable && info.trackKey != prevKey {
            lyricsOffsetSeconds = trackOffsets[info.trackKey] ?? 0
            activeLyricIndex = -1
            fetchLyricsForCurrentTrack()
        } else if !info.isAvailable {
            lyricsState = .idle
            activeLyricIndex = -1
        } else {
            updateActiveLyricIndex()
        }
    }

    func fetchLyricsForCurrentTrack() {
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
            activeLyricIndex = idx
        }
    }

    func playPause() { mediaClient?.sendCommand("playpause") }
    func nextTrack() { mediaClient?.sendCommand("next") }
    func prevTrack() { mediaClient?.sendCommand("prev") }
    func seek(to seconds: Double) {
        liveElapsed = seconds
        mediaClient?.sendCommand(String(format: "seek:%.2f", seconds))
        updateActiveLyricIndex()
    }

    func selectTab(_ tab: IslandTab) {
        withAnimation(Self.morphSpring) {
            selectedTab = tab
        }
    }

    func toggleLyricsDrawer() {
        withAnimation(Self.morphSpring) {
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
        withAnimation(Self.morphSpring) {
            activeNotification = banner
        }

        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(Self.morphSpring) {
                    self?.activeNotification = nil
                }
            }
        }
        bannerDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.8, execute: item)
    }

    func dismissNotification() {
        bannerDismissItem?.cancel()
        withAnimation(Self.morphSpring) {
            activeNotification = nil
        }
    }

    func openActiveNotification() {
        guard let banner = activeNotification else { return }
        notificationMonitor?.activateApp(for: banner)
        dismissNotification()
    }

    func openNotification(_ banner: NotificationBanner) {
        notificationMonitor?.activateApp(for: banner)
    }

    func requestNotificationPermission() {
        notificationMonitor?.requestAccessibilityPrompt()
    }

    func triggerSimulatedNotification() {
        let sample = NotificationBanner(
            appName: "Telegram",
            bundleId: "ru.keepcoder.Telegram",
            title: "Telegram",
            subtitle: "",
            body: "Incoming app alerts appear seamlessly in your Dynamic Island."
        )
        presentNotification(sample)
    }

    func triggerRealSystemNotification() {
        notificationMonitor?.sendRealSystemTestNotification()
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
        withAnimation(Self.morphSpring) {
            isExpanded = value
        }
    }

    func triggerPowerFlash() {
        powerDismissItem?.cancel()
        withAnimation(Self.morphSpring) {
            showingPowerBanner = true
        }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(Self.morphSpring) {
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
        withAnimation(Self.morphSpring) {
            timerRunning = true
        }
    }

    func toggleTimer() {
        guard timerTotal > 0 else { return }
        withAnimation(Self.morphSpring) {
            timerRunning.toggle()
        }
    }

    func resetTimer() {
        withAnimation(Self.morphSpring) {
            timerRunning = false
            timerTotal = 0
            timerRemaining = 0
            showingTimerDone = false
        }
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
                withAnimation(Self.morphSpring) {
                    timerRunning = false
                    timerTotal = 0
                    showingTimerDone = true
                }
                NSSound(named: "Glass")?.play()
                timerDoneDismissItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        withAnimation(Self.morphSpring) {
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
