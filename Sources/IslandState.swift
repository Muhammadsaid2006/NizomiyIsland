import AppKit
import Combine
import SwiftUI

@MainActor
final class IslandState: ObservableObject {
    // True iOS Dynamic Island "Liquid / Water-Wave" Physics:
    // Higher mass = gentle, weighted start with zero sudden snap;
    // Lower damping = organic elastic water-wave ripple settle at the finish.
    static let liquidExpandSpring = Animation.interpolatingSpring(mass: 1.45, stiffness: 155, damping: 16.5, initialVelocity: 0)
    static let liquidCollapseSpring = Animation.interpolatingSpring(mass: 1.25, stiffness: 175, damping: 19.5, initialVelocity: 0)
    static let liquidMorphSpring = Animation.interpolatingSpring(mass: 1.35, stiffness: 165, damping: 17.5, initialVelocity: 0)
    static let expandedWidth: CGFloat = 436

    // UI State
    @Published var language: AppLanguage = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "uz") ?? .uz {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "appLanguage")
            onLanguageChanged?(language)
        }
    }
    var onLanguageChanged: ((AppLanguage) -> Void)?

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
    @Published var replaceNativeOSD: Bool = UserDefaults.standard.object(forKey: "replaceNativeOSD") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(replaceNativeOSD, forKey: "replaceNativeOSD")
            hardware.setReplaceNativeOSD(replaceNativeOSD)
        }
    }
    @Published var enableSongChangeToast: Bool = UserDefaults.standard.object(forKey: "enableSongChangeToast") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enableSongChangeToast, forKey: "enableSongChangeToast") }
    }
    @Published var osdTapActive: Bool = false

    // Hardware Notch Geometry
    @Published var notchWidth: CGFloat = 156
    @Published var notchHeight: CGFloat = 28

    // Universal Multi-App Now Playing
    @Published var players: [TrackInfo] = []
    @Published var primaryBundleId: String = ""
    @Published var lockedPlayerBundleId: String? = nil
    @Published var track: TrackInfo = TrackInfo()
    @Published var artwork: NSImage? = nil
    @Published var accentColor: Color = Color.white
    @Published var liveElapsed: Double = 0

    private var artworksByBundle: [String: NSImage] = [:]
    private var accentByBundle: [String: Color] = [:]
    private var appIconCache: [String: NSImage] = [:]
    private var previousPlayingByBundle: [String: Bool] = [:]
    private var previousTrackKeyByBundle: [String: String] = [:]
    private var recentlyActiveOrder: [String] = []
    private var hasInitializedMedia: Bool = false
    private var lastAnnouncedTrackKey: String = ""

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

    // MARK: - Priority Size & Spring Calculation

    var activePlayingCount: Int {
        players.filter { $0.isPlaying }.count
    }

    var notchDeadZone: CGFloat { notchWidth + 16 }

    func symmetricPillWidth(wingWidth: CGFloat) -> CGFloat {
        notchDeadZone + wingWidth * 2 + 24
    }

    var isShowingCompactLyricsStrip: Bool {
        !isExpanded && activeNotification == nil && activeHUD == nil && !timerRunning &&
        track.isPlaying && compactLyricsTicker && (currentLyricText?.isEmpty == false)
    }

    var currentSize: CGSize {
        if isExpanded {
            let h: CGFloat
            switch selectedTab {
            case .music:
                let multiExtra: CGFloat = players.count > 1 ? 30 : 0
                h = (showLyricsDrawer ? 362 : 204) + multiExtra
            case .settings:
                h = 266
            case .timer, .system:
                h = 200
            }
            return CGSize(width: Self.expandedWidth, height: h)
        }
        if activeNotification != nil {
            return CGSize(width: 360, height: 78)
        }
        if let hud = activeHUD {
            switch hud {
            case .trackChanged:
                return CGSize(width: 356, height: 78)
            case .bluetooth:
                return CGSize(width: 332, height: 76)
            case .drive, .download:
                return CGSize(width: 328, height: 72)
            case .audioRoute:
                return CGSize(width: 300, height: 68)
            case .volume, .brightness:
                return CGSize(width: symmetricPillWidth(wingWidth: 76), height: notchHeight)
            case .power:
                return CGSize(width: symmetricPillWidth(wingWidth: 54), height: notchHeight)
            case .timerDone:
                return CGSize(width: symmetricPillWidth(wingWidth: 60), height: notchHeight)
            case .capsLock:
                return CGSize(width: symmetricPillWidth(wingWidth: 54), height: notchHeight)
            }
        }
        if timerRunning {
            return CGSize(width: symmetricPillWidth(wingWidth: 54), height: notchHeight)
        }
        if track.isPlaying {
            if compactLyricsTicker, let line = currentLyricText, !line.isEmpty {
                // Dedicated strip strictly BELOW the physical camera notch so zero characters hide behind the camera!
                let desiredW = min(416, max(324, CGFloat(line.count) * 6.8 + 56))
                return CGSize(width: desiredW, height: notchHeight + 26)
            }
            let wingW: CGFloat = activePlayingCount > 1 ? 58 : 48
            return CGSize(width: symmetricPillWidth(wingWidth: wingW), height: notchHeight)
        }
        if power.percent <= 20 && !power.isPluggedIn {
            return CGSize(width: symmetricPillWidth(wingWidth: 54), height: notchHeight)
        }
        return CGSize(width: notchWidth, height: notchHeight)
    }

    var isShowingTallCard: Bool {
        if isExpanded { return false }
        if activeNotification != nil { return true }
        if let hud = activeHUD {
            switch hud {
            case .trackChanged, .bluetooth, .drive, .download, .audioRoute: return true
            default: return false
            }
        }
        return false
    }

    var activeMorphAnimation: Animation {
        if isExpanded || isShowingTallCard || isShowingCompactLyricsStrip {
            return Self.liquidExpandSpring
        }
        if activeHUD != nil || track.isPlaying || timerRunning {
            return Self.liquidMorphSpring
        }
        return Self.liquidCollapseSpring
    }

    func tr(_ key: LKey) -> String {
        language.s(key)
    }

    func setLanguage(_ lang: AppLanguage) {
        withAnimation(Self.liquidMorphSpring) {
            language = lang
        }
    }

    var currentLyricText: String? {
        guard case .loaded(let bundle) = lyricsState, bundle.isSynced,
              activeLyricIndex >= 0, activeLyricIndex < bundle.lines.count else { return nil }
        return bundle.lines[activeLyricIndex].text
    }

    // MARK: - Lifecycle

    func start() {
        updateClock()

        // 1. Hardware & OS Actions Engine + Native Volume/Brightness OSD Blocker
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
        hardware.onOSDTapStatusChanged = { [weak self] active in
            self?.osdTapActive = active
        }
        hardware.start(replaceNativeOSD: replaceNativeOSD)

        // 2. Universal Multi-Player Now Playing Bridge
        mediaClient = MediaRemoteClient { [weak self] batch in
            Task { @MainActor in
                self?.handleMediaBatch(batch)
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
        withAnimation(Self.liquidExpandSpring) {
            activeHUD = hud
        }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(Self.liquidCollapseSpring) {
                    self?.activeHUD = nil
                }
            }
        }
        hudDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    func dismissHUD() {
        hudDismissItem?.cancel()
        withAnimation(Self.liquidCollapseSpring) {
            activeHUD = nil
        }
    }

    func handleHUDTap() {
        guard let hud = activeHUD else { return }
        switch hud {
        case .trackChanged:
            hudDismissItem?.cancel()
            activeHUD = nil
            selectedTab = .music
            setExpanded(true)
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

    // MARK: - Multi-Player Media Resolution, Song-Change Sneak Peek & Lyrics

    func artworkFor(bundleId: String) -> NSImage? {
        let key = bundleId.isEmpty ? "default" : bundleId
        return artworksByBundle[key]
    }

    func accentFor(bundleId: String) -> Color {
        let key = bundleId.isEmpty ? "default" : bundleId
        return accentByBundle[key] ?? .white
    }

    func appIcon(for bundleId: String) -> NSImage? {
        guard !bundleId.isEmpty else { return nil }
        if let cached = appIconCache[bundleId] { return cached }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            appIconCache[bundleId] = icon
            return icon
        }
        return nil
    }

    private func handleMediaBatch(_ batch: MediaSnapshotBatch) {
        // 1. Update per-bundle artwork & accent caches
        for (key, img) in batch.updatedArtworks {
            artworksByBundle[key] = img
            accentByBundle[key] = extractAccentColor(from: img)
        }
        for key in batch.clearedArtworkBundles {
            artworksByBundle.removeValue(forKey: key)
            accentByBundle.removeValue(forKey: key)
        }

        // 2. Track which player most recently started playing or switched songs
        for p in batch.players {
            let key = p.bundleId.isEmpty ? "default" : p.bundleId
            let wasPlaying = previousPlayingByBundle[key] ?? false
            let prevKey = previousTrackKeyByBundle[key] ?? ""
            if (p.isPlaying && !wasPlaying) || (p.isPlaying && !prevKey.isEmpty && p.trackKey != prevKey) {
                recentlyActiveOrder.removeAll { $0 == key }
                recentlyActiveOrder.insert(key, at: 0)
            } else if p.isPlaying && !recentlyActiveOrder.contains(key) {
                recentlyActiveOrder.append(key)
            }
            previousPlayingByBundle[key] = p.isPlaying
            previousTrackKeyByBundle[key] = p.trackKey
        }

        primaryBundleId = batch.primaryBundleId
        let prevPlayerCount = players.count
        if prevPlayerCount != batch.players.count && isExpanded && selectedTab == .music {
            withAnimation(Self.liquidMorphSpring) {
                players = batch.players
            }
        } else {
            players = batch.players
        }

        // 3. Clear manual lock if the locked app closed / vanished
        if let locked = lockedPlayerBundleId,
           !players.contains(where: { $0.bundleId == locked }) {
            lockedPlayerBundleId = nil
        }

        // 4. Resolve active player using User Lock OR Smart Recency Priority
        let resolved = resolveActiveTrack()
        applyResolvedTrack(resolved, allowSneakPeek: true)
    }

    private func resolveActiveTrack() -> TrackInfo {
        guard !players.isEmpty else { return TrackInfo() }

        // Priority 1: User explicitly locked a player from the source switcher
        if let locked = lockedPlayerBundleId,
           let match = players.first(where: { $0.bundleId == locked }) {
            return match
        }

        // Priority 2 (Smart Auto): Among actively playing apps, choose the one that most recently started/switched
        let playing = players.filter { $0.isPlaying }
        if !playing.isEmpty {
            for key in recentlyActiveOrder {
                if let match = playing.first(where: { ($0.bundleId.isEmpty ? "default" : $0.bundleId) == key }) {
                    return match
                }
            }
            if let primary = playing.first(where: { $0.bundleId == primaryBundleId }) {
                return primary
            }
            return playing[0]
        }

        // Priority 3: All apps paused -> stay on current app if still present, else primary, else first
        if !track.bundleId.isEmpty,
           let keep = players.first(where: { $0.bundleId == track.bundleId }) {
            return keep
        }
        if let primary = players.first(where: { $0.bundleId == primaryBundleId }) {
            return primary
        }
        return players[0]
    }

    private func applyResolvedTrack(_ resolved: TrackInfo, allowSneakPeek: Bool) {
        let prevKey = track.trackKey
        let prevPlaying = track.isPlaying
        let prevBundle = track.bundleId

        if (prevPlaying != resolved.isPlaying || prevBundle != resolved.bundleId) && !isExpanded {
            withAnimation(resolved.isPlaying ? Self.liquidExpandSpring : Self.liquidCollapseSpring) {
                track = resolved
            }
        } else {
            track = resolved
        }

        liveElapsed = resolved.interpolatedElapsed()
        artwork = artworkFor(bundleId: resolved.bundleId)
        accentColor = accentFor(bundleId: resolved.bundleId)

        // Automatic Song-Change Sneak Peek pop-up when song advances to a new track
        if !hasInitializedMedia {
            hasInitializedMedia = true
            if resolved.isAvailable {
                lastAnnouncedTrackKey = resolved.trackKey
            }
        } else if allowSneakPeek && enableSongChangeToast && resolved.isAvailable && resolved.isPlaying && resolved.trackKey != lastAnnouncedTrackKey {
            lastAnnouncedTrackKey = resolved.trackKey
            if !isExpanded {
                let peek = TrackSneakPeek(
                    title: resolved.title,
                    artist: resolved.artist,
                    appName: resolved.appName,
                    bundleId: resolved.bundleId
                )
                showHUD(.trackChanged(peek), duration: 3.6)
            }
        } else if !allowSneakPeek && resolved.isAvailable {
            lastAnnouncedTrackKey = resolved.trackKey
        }

        // Sync 4-source lyrics whenever the active song changes
        if resolved.isAvailable && (resolved.trackKey != prevKey || resolved.bundleId != prevBundle) {
            lyricsOffsetSeconds = trackOffsets[resolved.trackKey] ?? 0
            activeLyricIndex = -1
            fetchLyricsForCurrentTrack()
        } else if !resolved.isAvailable {
            lyricsState = .idle
            activeLyricIndex = -1
        } else {
            updateActiveLyricIndex()
        }
    }

    func selectPlayer(_ bundleId: String?) {
        withAnimation(Self.liquidMorphSpring) {
            lockedPlayerBundleId = bundleId
        }
        let resolved = resolveActiveTrack()
        applyResolvedTrack(resolved, allowSneakPeek: false)
    }

    func pauseOtherPlayers() {
        let keepBid = track.bundleId
        for p in players where p.isPlaying && p.bundleId != keepBid && !p.bundleId.isEmpty {
            mediaClient?.sendCommand("pause", targetBundleId: p.bundleId)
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

    private var activeTargetBundleId: String? {
        track.bundleId.isEmpty ? nil : track.bundleId
    }

    func playPause() { mediaClient?.sendCommand("playpause", targetBundleId: activeTargetBundleId) }
    func nextTrack() { mediaClient?.sendCommand("next", targetBundleId: activeTargetBundleId) }
    func prevTrack() { mediaClient?.sendCommand("prev", targetBundleId: activeTargetBundleId) }
    func seek(to seconds: Double) {
        liveElapsed = seconds
        mediaClient?.sendCommand(String(format: "seek:%.2f", seconds), targetBundleId: activeTargetBundleId)
        updateActiveLyricIndex()
    }

    func selectTab(_ tab: IslandTab) {
        withAnimation(Self.liquidMorphSpring) { selectedTab = tab }
    }

    func tabTitle(_ tab: IslandTab) -> String {
        switch tab {
        case .music: return tr(.tabMusic)
        case .timer: return tr(.tabTimer)
        case .system: return tr(.tabSystem)
        case .settings: return tr(.tabSettings)
        }
    }

    func toggleLyricsDrawer() {
        withAnimation(Self.liquidMorphSpring) { showLyricsDrawer.toggle() }
        if showLyricsDrawer && track.isAvailable {
            if case .idle = lyricsState { fetchLyricsForCurrentTrack() }
        }
    }

    // MARK: - Dual-Engine Notifications

    func displayNotificationBody(_ banner: NotificationBanner) -> String {
        if banner.body == "New message" { return tr(.newMessage) }
        if banner.body == "New notification" { return tr(.newNotification) }
        return banner.body.isEmpty ? banner.subtitle : banner.body
    }

    func presentNotification(_ banner: NotificationBanner) {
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

        withAnimation(Self.liquidExpandSpring) {
            activeNotification = banner
        }

        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(Self.liquidCollapseSpring) {
                    self?.activeNotification = nil
                }
            }
        }
        notifDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.8, execute: item)
    }

    func enrichOrPresentNotification(bundleOrApp: String, title: String, subtitle: String, body: String) {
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
        withAnimation(Self.liquidCollapseSpring) { activeNotification = nil }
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

    func triggerSongChangeDemo() {
        let peek: TrackSneakPeek
        if track.isAvailable {
            peek = TrackSneakPeek(
                title: track.title,
                artist: track.artist,
                appName: track.appName,
                bundleId: track.bundleId
            )
        } else {
            peek = TrackSneakPeek(
                title: "Blinding Lights",
                artist: "The Weeknd",
                appName: "Music",
                bundleId: ""
            )
        }
        showHUD(.trackChanged(peek), duration: 3.6)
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
        withAnimation(value ? Self.liquidExpandSpring : Self.liquidCollapseSpring) {
            isExpanded = value
        }
    }

    func startTimer(minutes: Int) {
        timerTotal = minutes * 60
        timerRemaining = timerTotal
        withAnimation(Self.liquidExpandSpring) { timerRunning = true }
    }

    func toggleTimer() {
        guard timerTotal > 0 else { return }
        withAnimation(Self.liquidMorphSpring) { timerRunning.toggle() }
    }

    func resetTimer() {
        withAnimation(Self.liquidCollapseSpring) {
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
