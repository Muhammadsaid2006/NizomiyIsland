import AppKit
import Combine
import SwiftUI

@MainActor
final class IslandState: ObservableObject {
    // Single Apple-calibrated spring curve for smooth, zero-jitter morphing
    static let morphSpring = Animation.spring(response: 0.34, dampingFraction: 0.85, blendDuration: 0.08)
    static let expandedWidth: CGFloat = 436

    // UI State
    @Published var isExpanded: Bool = false
    @Published var isPinnedOpen: Bool = false
    @Published var selectedTab: IslandTab = .music
    @Published var showLyricsDrawer: Bool = false
    @Published var compactLyricsTicker: Bool = UserDefaults.standard.bool(forKey: "compactLyricsTicker") {
        didSet { UserDefaults.standard.set(compactLyricsTicker, forKey: "compactLyricsTicker") }
    }
    @Published var enableSystemHUDs: Bool = UserDefaults.standard.object(forKey: "enableSystemHUDs") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enableSystemHUDs, forKey: "enableSystemHUDs") }
    }

    // Hardware Notch Geometry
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

    // Dual-Engine Universal Notifications
    @Published var activeNotification: NotificationBanner? = nil
    @Published var activeNotificationIcon: NSImage? = nil
    @Published var notificationHistory: [NotificationBanner] = []
    @Published var notifLogStreamActive: Bool = false
    @Published var notifAXTrusted: Bool = AXIsProcessTrusted()

    // Unified Transient Hardware / Action HUD
    @Published var activeHUD: TransientHUD? = nil
    private var hudDismissItem: DispatchWorkItem?
    private var notifDismissItem: DispatchWorkItem?

    // Power / Timer / System
    @Published var power: PowerInfo = PowerInfo()
    @Published var timerTotal: Int = 0
    @Published var timerRemaining: Int = 0
    @Published var timerRunning: Bool = false
    @Published var stats: SystemStats = SystemStats()
    @Published var clockText: String = ""
    @Published var dateText: String = ""

    // Subsystems
    private var mediaClient: MediaRemoteClient?
    private var notifEngine: NotificationEngine?
    private let hardware = HardwareEventsEngine()

    private var fastTickTimer: Timer?
    private var slowTickTimer: Timer?

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE, MMM d"; return f
    }()

    // MARK: - Priority Size Calculation

    var currentSize: CGSize {
        if isExpanded {
            let h: CGFloat = (selectedTab == .music && showLyricsDrawer) ? 360 : 200
            return CGSize(width: Self.expandedWidth, height: h)
        }
        if activeNotification != nil {
            return CGSize(width: 360, height: 76)
        }
        if let hud = activeHUD {
            switch hud {
            case .bluetooth:
                return CGSize(width: 332, height: 74)
            case .drive, .download:
                return CGSize(width: 328, height: 70)
            case .audioRoute:
                return CGSize(width: 300, height: 66)
            case .volume, .brightness:
                return CGSize(width: notchWidth + 168, height: notchHeight)
            case .power, .timerDone:
                return CGSize(width: notchWidth + 136, height: notchHeight)
            case .capsLock:
                return CGSize(width: notchWidth + 114, height: notchHeight)
            }
        }
        if timerRunning {
            return CGSize(width: notchWidth + 116, height: notchHeight)
        }
        if track.isPlaying {
            if compactLyricsTicker, let line = currentLyricText, !line.isEmpty {
                let targetW = min(Self.expandedWidth, max(notchWidth + 180, CGFloat(line.count) * 6.5 + notchWidth + 76))
                return CGSize(width: targetW, height: notchHeight)
            }
            return CGSize(width: notchWidth + 88, height: notchHeight)
        }
        if power.percent <= 20 && !power.isPluggedIn {
            return CGSize(width: notchWidth + 88, height: notchHeight)
        }
        return CGSize(width: notchWidth, height: notchHeight)
    }

    var isShowingTallCard: Bool {
        if isExpanded { return false }
        if activeNotification != nil { return true }
        if let hud = activeHUD {
            switch hud {
            case .bluetooth, .drive, .download, .audioRoute: return true
            default: return false
            }
        }
        return false
    }

    var currentLyricText: String? {
        guard case .loaded(let bundle) = lyricsState, bundle.isSynced,
              activeLyricIndex >= 0, activeLyricIndex < bundle.lines.count else { return nil }
        return bundle.lines[activeLyricIndex].text
    }

    // MARK: - Lifecycle

    func start() {
        updateClock()

        // 1. Hardware & OS Actions Engine
        hardware.onPowerUpdate = { [weak self] info, changed in
            guard let self = self else { return }
            self.power = info
            if changed && self.enableSystemHUDs {
                self.showHUD(.power(pluggedIn: info.isPluggedIn, percent: info.percent), duration: 3.2)
            }
        }
        hardware.onBluetoothEvent = { [weak self] alert in
            guard let self = self, self.enableSystemHUDs else { return }
            self.showHUD(.bluetooth(alert), duration: 4.0)
        }
        hardware.onAudioRouteChanged = { [weak self] name, category in
            guard let self = self, self.enableSystemHUDs else { return }
            // Avoid double-flashing if an AirPods/Bluetooth connect card is already visible
            if case .bluetooth = self.activeHUD { return }
            self.showHUD(.audioRoute(name: name, category: category), duration: 3.0)
        }
        hardware.onVolumeChanged = { [weak self] info in
            guard let self = self, self.enableSystemHUDs else { return }
            self.showHUD(.volume(info), duration: 1.8)
        }
        hardware.onBrightnessChanged = { [weak self] info in
            guard let self = self, self.enableSystemHUDs else { return }
            self.showHUD(.brightness(info), duration: 1.8)
        }
        hardware.onCapsLockChanged = { [weak self] on in
            guard let self = self, self.enableSystemHUDs else { return }
            self.showHUD(.capsLock(enabled: on), duration: 1.6)
        }
        hardware.onDriveEvent = { [weak self] info in
            guard let self = self, self.enableSystemHUDs else { return }
            self.showHUD(.drive(info), duration: 3.8)
        }
        hardware.onDownloadFinished = { [weak self] info in
            guard let self = self, self.enableSystemHUDs else { return }
            self.showHUD(.download(info), duration: 4.5)
        }
        hardware.start()

        // 2. Universal Now Playing Bridge
        mediaClient = MediaRemoteClient { [weak self] info, newArt, cleared in
            Task { @MainActor in
                self?.handleMediaUpdate(info, newArtwork: newArt, artworkCleared: cleared)
            }
        }
        mediaClient?.start()

        // 3. Dual-Engine Universal Notification Engine
        notifEngine = NotificationEngine(
            onNewBanner: { [weak self] banner in
                self?.presentNotification(banner)
            },
            onEnrichBanner: { [weak self] bundleOrApp, title, subtitle, body in
                self?.enrichOrPresentNotification(bundleOrApp: bundleOrApp, title: title, subtitle: subtitle, body: body)
            },
            onStatusChanged: { [weak self] logActive, axTrusted in
                self?.notifLogStreamActive = logActive
                self?.notifAXTrusted = axTrusted
            }
        )
        notifEngine?.start()

        // 4. Tick Loops
        slowTickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.handleSlowTick() }
        }
        fastTickTimer = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.handleFastTick() }
        }
    }

    func shutdown() {
        fastTickTimer?.invalidate()
        slowTickTimer?.invalidate()
        hardware.stop()
        mediaClient?.stop()
        notifEngine?.stop()
        lyricsTask?.cancel()
    }

    // MARK: - Unified Transient HUD Presentation

    func showHUD(_ hud: TransientHUD, duration: TimeInterval) {
        guard !isExpanded else { return }
        hudDismissItem?.cancel()
        withAnimation(Self.morphSpring) {
            activeHUD = hud
        }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(Self.morphSpring) {
                    self?.activeHUD = nil
                }
            }
        }
        hudDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    func dismissHUD() {
        hudDismissItem?.cancel()
        withAnimation(Self.morphSpring) {
            activeHUD = nil
        }
    }

    func handleHUDTap() {
        guard let hud = activeHUD else { return }
        switch hud {
        case .drive(let info) where info.mounted:
            NSWorkspace.shared.open(URL(fileURLWithPath: info.path))
            dismissHUD()
        case .download(let info):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: info.filePath)])
            dismissHUD()
        default:
            dismissHUD()
        }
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

    func fetchLyricsForCurrentTrack(force: Bool = false) {
        let current = track
        guard current.isAvailable else { lyricsState = .idle; return }
        lyricsTask?.cancel()
        lyricsState = .loading
        activeLyricIndex = -1

        let expectedKey = current.trackKey
        lyricsTask = Task { [weak self] in
            let bundle = await LyricsEngine.shared.fetchLyrics(for: current, bypassCache: force)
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
        if track.isAvailable { trackOffsets[track.trackKey] = lyricsOffsetSeconds }
        updateActiveLyricIndex()
    }

    func resetLyricsOffset() {
        lyricsOffsetSeconds = 0
        if track.isAvailable { trackOffsets[track.trackKey] = 0 }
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
            if bundle.lines[i].time <= adjusted { idx = i } else { break }
        }
        if idx != activeLyricIndex { activeLyricIndex = idx }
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
        withAnimation(Self.morphSpring) { selectedTab = tab }
    }

    func toggleLyricsDrawer() {
        withAnimation(Self.morphSpring) { showLyricsDrawer.toggle() }
        if showLyricsDrawer && track.isAvailable {
            if case .idle = lyricsState { fetchLyricsForCurrentTrack() }
        }
    }

    // MARK: - Dual-Engine Notifications

    func presentNotification(_ banner: NotificationBanner) {
        // If Engine B already presented the full sender + message text for this exact app within the last 1.5s,
        // don't overwrite it with Engine A's generic fallback ("New message" / "New notification")!
        if let existing = activeNotification,
           Date().timeIntervalSince(existing.receivedAt) < 1.8,
           (existing.bundleId.caseInsensitiveCompare(banner.bundleId) == .orderedSame ||
            existing.appName.caseInsensitiveCompare(banner.appName) == .orderedSame),
           (banner.body == "New message" || banner.body == "New notification"),
           existing.body != "New message" && existing.body != "New notification" {
            return
        }

        notifDismissItem?.cancel()
        notificationHistory.insert(banner, at: 0)
        if notificationHistory.count > 16 { notificationHistory.removeLast() }
        activeNotificationIcon = notifEngine?.iconForBanner(banner)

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
        notifDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.8, execute: item)
    }

    func enrichOrPresentNotification(bundleOrApp: String, title: String, subtitle: String, body: String) {
        // If Engine A just presented a notification from the same app within the last 3s, upgrade its text in place!
        if var current = activeNotification,
           Date().timeIntervalSince(current.receivedAt) < 3.5,
           (current.bundleId.caseInsensitiveCompare(bundleOrApp) == .orderedSame ||
            current.appName.caseInsensitiveCompare(bundleOrApp) == .orderedSame ||
            current.appName.caseInsensitiveCompare(title) == .orderedSame) {
            current.title = title
            current.subtitle = subtitle
            current.body = body
            current.isMutedByFocus = false
            activeNotification = current
            if let idx = notificationHistory.firstIndex(where: { $0.id == current.id }) {
                notificationHistory[idx] = current
            }
            return
        }

        let resolved = notifEngine?.resolveApp(named: bundleOrApp)
        let banner = NotificationBanner(
            appName: resolved?.name ?? bundleOrApp,
            bundleId: resolved?.bundleId ?? (bundleOrApp.contains(".") ? bundleOrApp : ""),
            title: title,
            subtitle: subtitle,
            body: body
        )
        presentNotification(banner)
    }

    func dismissNotification() {
        notifDismissItem?.cancel()
        withAnimation(Self.morphSpring) { activeNotification = nil }
    }

    func openActiveNotification() {
        guard let banner = activeNotification else { return }
        notifEngine?.activateApp(for: banner)
        dismissNotification()
    }

    func openNotification(_ banner: NotificationBanner) {
        notifEngine?.activateApp(for: banner)
    }

    func requestNotificationPermission() {
        notifEngine?.requestAccessibilityPrompt()
    }

    // MARK: - Live Testers

    func triggerRealSystemNotification() {
        notifEngine?.sendRealSystemTestNotification()
    }

    func triggerAirPodsDemo() {
        let demo = BluetoothDeviceAlert(
            name: "AirPods Pro",
            address: "00:00:00:00:00:00",
            category: .airpodsPro,
            connected: true,
            batteryLeft: 95,
            batteryRight: 92,
            batteryCase: 78
        )
        showHUD(.bluetooth(demo), duration: 4.0)
    }

    func triggerPowerDemo() {
        showHUD(.power(pluggedIn: true, percent: power.percent), duration: 3.2)
    }

    // MARK: - Expand / Timer

    func setExpanded(_ value: Bool) {
        guard isExpanded != value else { return }
        if value {
            updateClock()
            stats = hardware.sampleSystemStats()
            liveElapsed = track.interpolatedElapsed()
            updateActiveLyricIndex()
        }
        withAnimation(Self.morphSpring) { isExpanded = value }
    }

    func startTimer(minutes: Int) {
        timerTotal = minutes * 60
        timerRemaining = timerTotal
        withAnimation(Self.morphSpring) { timerRunning = true }
    }

    func toggleTimer() {
        guard timerTotal > 0 else { return }
        withAnimation(Self.morphSpring) { timerRunning.toggle() }
    }

    func resetTimer() {
        withAnimation(Self.morphSpring) {
            timerRunning = false
            timerTotal = 0
            timerRemaining = 0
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
            stats = hardware.sampleSystemStats()
        }
        if timerRunning {
            if timerRemaining > 0 {
                timerRemaining -= 1
            } else {
                timerRunning = false
                timerTotal = 0
                NSSound(named: "Glass")?.play()
                showHUD(.timerDone, duration: 4.0)
            }
        }
    }
}
