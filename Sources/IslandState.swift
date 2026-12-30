import AppKit
import Combine
import SwiftUI

@MainActor
final class IslandState: ObservableObject {
    // True iOS Dynamic Island "Liquid / Water-Wave" Physics:
    // - Expanding: weighted smooth start + graceful elastic water-wave ripple settle (dampingRatio ~0.55)
    // - Collapsing: critically damped (dampingRatio >= 1.0) so it glides flush back into the physical notch
    //   with ZERO undershoot (never sinks inside its own notch!).
    static let liquidExpandSpring = Animation.interpolatingSpring(mass: 1.45, stiffness: 155, damping: 16.5, initialVelocity: 0)
    static let liquidCollapseSpring = Animation.interpolatingSpring(mass: 1.15, stiffness: 185, damping: 29.8, initialVelocity: 0)
    static let liquidMorphSpring = Animation.interpolatingSpring(mass: 1.30, stiffness: 170, damping: 21.0, initialVelocity: 0)
    static let expandedWidth: CGFloat = 436

    // Language & User Preferences
    @Published var language: AppLanguage = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "uz") ?? .uz {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "appLanguage")
            onLanguageChanged?(language)
        }
    }
    var onLanguageChanged: ((AppLanguage) -> Void)?

    @Published var notificationMode: NotificationPreviewMode = NotificationPreviewMode(
        rawValue: UserDefaults.standard.string(forKey: "notificationMode") ?? NotificationPreviewMode.fullOnly.rawValue
    ) ?? .fullOnly {
        didSet { UserDefaults.standard.set(notificationMode.rawValue, forKey: "notificationMode") }
    }

    @Published var isExpanded: Bool = false
    @Published var isMenuOpenHold: Bool = false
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
    @Published var autoDismissNativeBanners: Bool = UserDefaults.standard.object(forKey: "autoDismissNativeBanners") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoDismissNativeBanners, forKey: "autoDismissNativeBanners")
            notifEngine?.autoDismissNativeBanners = autoDismissNativeBanners
        }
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
    private var lastSkipCommandTime: CFAbsoluteTime = 0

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
    @Published var lastNotificationWasFocusMuted: Bool = false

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

    // File Shelf & Clipboard History
    @Published var shelfSubTab: ShelfSubTab = .files
    @Published var shelfFiles: [ShelfFileItem] = []
    @Published var clipboardItems: [ClipboardHistoryItem] = []
    @Published var isShelfDropTargeted: Bool = false
    @Published var copiedClipboardItemId: UUID? = nil

    // Subsystems
    private var mediaClient: MediaRemoteClient?
    private var notifEngine: NotificationEngine?
    private let hardware = HardwareEventsEngine()
    private let shelfEngine = ShelfClipboardEngine()

    private var fastTickTimer: Timer?
    private var slowTickTimer: Timer?

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE, MMM d"; return f
    }()

    // MARK: - Under-Notch Body Geometry (100% Clear of Camera & macOS 27.3 Live Activities Chevron ^)

    var activePlayingCount: Int {
        players.filter { $0.isPlaying }.count
    }

    var isShowingCompactLyricsStrip: Bool {
        !isExpanded && activeNotification == nil && activeHUD == nil && !timerRunning &&
        track.isPlaying && compactLyricsTicker && (currentLyricText?.isEmpty == false)
    }

    var notchDeadZone: CGFloat { notchWidth + 6 }

    func symmetricWingWidth(wing: CGFloat) -> CGFloat {
        notchDeadZone + wing * 2 + 18
    }

    // Seamless bezel-connected size (y = 0 flush with MacBook lid).
    // Resting playing/timer/power/caps sit on the LEFT and RIGHT wings at exact notchHeight (28pt),
    // compact enough to stay clear of the right-side menu bar chevron (<< / ^) and 0px behind the camera!
    var currentSize: CGSize {
        if isExpanded {
            let h: CGFloat
            switch selectedTab {
            case .music:
                let multiExtra: CGFloat = players.count > 1 ? 30 : 0
                h = (showLyricsDrawer ? 366 : 208) + multiExtra
            case .shelf:
                h = 232
            case .settings:
                h = 316
            case .timer, .system:
                h = 204
            }
            return CGSize(width: Self.expandedWidth, height: h)
        }
        if activeNotification != nil {
            return CGSize(width: 360, height: notchHeight + 60)
        }
        if let hud = activeHUD {
            switch hud {
            case .trackChanged:
                return CGSize(width: 356, height: notchHeight + 56)
            case .bluetooth:
                return CGSize(width: 336, height: notchHeight + 56)
            case .drive, .download:
                return CGSize(width: 330, height: notchHeight + 52)
            case .audioRoute:
                return CGSize(width: 306, height: notchHeight + 50)
            case .volume, .brightness:
                return CGSize(width: 240, height: notchHeight + 30)
            case .power:
                return CGSize(width: symmetricWingWidth(wing: 32), height: notchHeight)
            case .timerDone:
                return CGSize(width: symmetricWingWidth(wing: 42), height: notchHeight)
            case .capsLock:
                return CGSize(width: symmetricWingWidth(wing: 34), height: notchHeight)
            }
        }
        if timerRunning {
            return CGSize(width: symmetricWingWidth(wing: 34), height: notchHeight)
        }
        if track.isPlaying {
            if compactLyricsTicker, let line = currentLyricText, !line.isEmpty {
                let desiredW = min(404, max(284, CGFloat(line.count) * 6.8 + 86))
                return CGSize(width: desiredW, height: notchHeight + 28)
            }
            // Classic sleek LEFT (artwork) + RIGHT (equalizer) notch wings at exact 28pt height!
            // 162 + 22*2 + 18 = 224pt (+34pt each side -> clear of << chevron and 0px behind camera!)
            return CGSize(width: symmetricWingWidth(wing: 22), height: notchHeight)
        }
        if power.percent <= 20 && !power.isPluggedIn {
            return CGSize(width: symmetricWingWidth(wing: 32), height: notchHeight)
        }
        return CGSize(width: notchWidth, height: notchHeight)
    }

    var shapeTopRadius: CGFloat {
        let w = currentSize.width
        if w <= notchWidth + 2 { return 0 }
        if isExpanded { return 13 }
        if isShowingTallCard { return 11 }
        if currentSize.height > notchHeight + 1 { return 9 }
        return 6
    }

    var shapeBottomRadius: CGFloat {
        if isExpanded { return 26 }
        if isShowingTallCard { return 21 }
        if currentSize.height > notchHeight + 1 { return 15 }
        return 10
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
        if currentSize.width > notchWidth + 1 || currentSize.height > notchHeight + 1 {
            return Self.liquidMorphSpring
        }
        return Self.liquidCollapseSpring
    }

    var currentLyricText: String? {
        guard case .loaded(let bundle) = lyricsState, bundle.isSynced,
              activeLyricIndex >= 0, activeLyricIndex < bundle.lines.count else { return nil }
        return bundle.lines[activeLyricIndex].text
    }

    func tr(_ key: LKey) -> String {
        language.s(key)
    }

    func setLanguage(_ lang: AppLanguage) {
        withAnimation(Self.liquidMorphSpring) {
            language = lang
        }
    }

    func setNotificationMode(_ mode: NotificationPreviewMode) {
        withAnimation(Self.liquidMorphSpring) {
            notificationMode = mode
        }
    }

    func tabTitle(_ tab: IslandTab) -> String {
        switch tab {
        case .music: return tr(.tabMusic)
        case .shelf: return tr(.tabShelf)
        case .timer: return tr(.tabTimer)
        case .system: return tr(.tabSystem)
        case .settings: return tr(.tabSettings)
        }
    }

    func displayNotificationBody(_ banner: NotificationBanner) -> String {
        if banner.body == "New message" { return tr(.newMessage) }
        if banner.body == "New notification" { return tr(.newNotification) }
        return banner.body.isEmpty ? banner.subtitle : banner.body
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
            if case .power = self.activeHUD { return }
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
        notifEngine?.autoDismissNativeBanners = autoDismissNativeBanners
        notifEngine?.start()

        // 4. File Shelf (AirDrop) & Clipboard History
        shelfEngine.onShelfChanged = { [weak self] files in
            self?.shelfFiles = files
        }
        shelfEngine.onClipboardChanged = { [weak self] items in
            self?.clipboardItems = items
        }
        shelfEngine.start()

        // 5. Tick Loops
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
        shelfEngine.stop()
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
        for (key, img) in batch.updatedArtworks {
            artworksByBundle[key] = img
            accentByBundle[key] = extractAccentColor(from: img)
        }
        for key in batch.clearedArtworkBundles {
            artworksByBundle.removeValue(forKey: key)
            accentByBundle.removeValue(forKey: key)
        }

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
        let inSkipGrace = (CFAbsoluteTimeGetCurrent() - lastSkipCommandTime) < 0.9

        // During the brief 0.9s track-skip buffering gap, ignore transient empty-player glitches
        // so the island and player switcher never stutter or flash "Not Playing"!
        if inSkipGrace && batch.players.isEmpty && track.isAvailable {
            return
        }

        let prevPlayerCount = players.count
        if !inSkipGrace && prevPlayerCount != batch.players.count && isExpanded && selectedTab == .music {
            withAnimation(Self.liquidMorphSpring) {
                players = batch.players
            }
        } else if !inSkipGrace || batch.players.count >= players.count {
            players = batch.players
        }

        if let locked = lockedPlayerBundleId,
           !players.contains(where: { $0.bundleId == locked }) {
            lockedPlayerBundleId = nil
        }

        let resolved = resolveActiveTrack()
        applyResolvedTrack(resolved, allowSneakPeek: true)
    }

    private func resolveActiveTrack() -> TrackInfo {
        guard !players.isEmpty else { return TrackInfo() }

        if let locked = lockedPlayerBundleId,
           let match = players.first(where: { $0.bundleId == locked }) {
            return match
        }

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
        let inSkipGrace = (CFAbsoluteTimeGetCurrent() - lastSkipCommandTime) < 0.9

        // Ignore transient pause flicker while a track skip is buffering
        var smoothed = resolved
        if inSkipGrace && prevPlaying && !smoothed.isPlaying && smoothed.isAvailable {
            smoothed.isPlaying = true
        }

        if (prevPlaying != smoothed.isPlaying || prevBundle != smoothed.bundleId) && !isExpanded && !inSkipGrace {
            withAnimation(smoothed.isPlaying ? Self.liquidExpandSpring : Self.liquidCollapseSpring) {
                track = smoothed
            }
        } else {
            track = smoothed
        }

        if smoothed.trackKey != prevKey {
            liveElapsed = min(smoothed.duration > 0 ? smoothed.duration : 10, max(0, smoothed.interpolatedElapsed()))
        } else {
            liveElapsed = smoothed.interpolatedElapsed()
        }

        if let nextArt = artworkFor(bundleId: smoothed.bundleId) {
            artwork = nextArt
            accentColor = accentFor(bundleId: smoothed.bundleId)
        } else if !inSkipGrace && !smoothed.isAvailable {
            artwork = nil
            accentColor = .white
        }

        if !hasInitializedMedia {
            hasInitializedMedia = true
            if smoothed.isAvailable {
                lastAnnouncedTrackKey = smoothed.trackKey
            }
        } else if allowSneakPeek && enableSongChangeToast && smoothed.isAvailable && smoothed.isPlaying && smoothed.trackKey != lastAnnouncedTrackKey {
            lastAnnouncedTrackKey = smoothed.trackKey
            if !isExpanded {
                let peek = TrackSneakPeek(
                    title: smoothed.title,
                    artist: smoothed.artist,
                    appName: smoothed.appName,
                    bundleId: smoothed.bundleId
                )
                showHUD(.trackChanged(peek), duration: 3.6)
            }
        } else if !allowSneakPeek && smoothed.isAvailable {
            lastAnnouncedTrackKey = smoothed.trackKey
        }

        if smoothed.isAvailable && (smoothed.trackKey != prevKey || smoothed.bundleId != prevBundle) {
            lyricsOffsetSeconds = trackOffsets[smoothed.trackKey] ?? 0
            activeLyricIndex = -1
            fetchLyricsForCurrentTrack()
        } else if !smoothed.isAvailable {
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
        if idx != activeLyricIndex {
            withAnimation(.spring(response: 0.48, dampingFraction: 0.82)) {
                activeLyricIndex = idx
            }
        }
    }

    private var activeTargetBundleId: String? {
        track.bundleId.isEmpty ? nil : track.bundleId
    }

    func playPause() { mediaClient?.sendCommand("playpause", targetBundleId: activeTargetBundleId) }
    func nextTrack() {
        lastSkipCommandTime = CFAbsoluteTimeGetCurrent()
        mediaClient?.sendCommand("next", targetBundleId: activeTargetBundleId)
    }
    func prevTrack() {
        lastSkipCommandTime = CFAbsoluteTimeGetCurrent()
        mediaClient?.sendCommand("prev", targetBundleId: activeTargetBundleId)
    }
    func seek(to seconds: Double) {
        liveElapsed = seconds
        mediaClient?.sendCommand(String(format: "seek:%.2f", seconds), targetBundleId: activeTargetBundleId)
        updateActiveLyricIndex()
    }

    func selectTab(_ tab: IslandTab) {
        withAnimation(Self.liquidMorphSpring) { selectedTab = tab }
    }

    func selectShelfSubTab(_ sub: ShelfSubTab) {
        withAnimation(Self.liquidMorphSpring) { shelfSubTab = sub }
    }

    func openForFileDrag() {
        selectedTab = .shelf
        shelfSubTab = .files
        setExpanded(true)
    }

    func addShelfFiles(_ urls: [URL]) { shelfEngine.addFiles(urls) }
    func removeShelfFile(_ item: ShelfFileItem) { shelfEngine.removeShelfFile(item) }
    func clearShelf() { shelfEngine.clearShelf() }
    func shelfIcon(for item: ShelfFileItem) -> NSImage { shelfEngine.icon(for: item) }
    func openShelfFile(_ item: ShelfFileItem) { shelfEngine.openShelfFile(item) }
    func revealShelfFile(_ item: ShelfFileItem) { shelfEngine.revealShelfFile(item) }
    func airDropShelfFiles(_ items: [ShelfFileItem]) { shelfEngine.airDropShelfFiles(items) }
    func promptAddShelfFiles() { shelfEngine.promptAddFiles() }

    func copyClipboardItem(_ item: ClipboardHistoryItem) {
        shelfEngine.copyClipboardItem(item)
        copiedClipboardItemId = item.id
        let expected = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            if self?.copiedClipboardItemId == expected {
                self?.copiedClipboardItemId = nil
            }
        }
    }

    func togglePinClipboardItem(_ item: ClipboardHistoryItem) { shelfEngine.togglePinClipboardItem(item) }
    func deleteClipboardItem(_ item: ClipboardHistoryItem) { shelfEngine.deleteClipboardItem(item) }
    func clearClipboard() { shelfEngine.clearClipboard() }

    func toggleLyricsDrawer() {
        withAnimation(Self.liquidMorphSpring) { showLyricsDrawer.toggle() }
        if showLyricsDrawer && track.isAvailable {
            if case .idle = lyricsState { fetchLyricsForCurrentTrack() }
        }
    }

    // MARK: - Dual-Engine Notifications (User-Configurable Full Text vs All vs Off)

    func presentNotification(_ banner: NotificationBanner) {
        if banner.isMutedByFocus {
            lastNotificationWasFocusMuted = true
        } else if !banner.isGenericFallback {
            lastNotificationWasFocusMuted = false
        }

        guard notificationMode != .off else { return }

        // Always keep recent history updated
        if !banner.isGenericFallback || notificationMode == .allAlerts {
            notificationHistory.insert(banner, at: 0)
            if notificationHistory.count > 16 { notificationHistory.removeLast() }
        }

        // In "Full Text Only" mode, NEVER pop up generic "New message" / "New notification" placeholders!
        if banner.isGenericFallback && notificationMode == .fullOnly {
            return
        }

        // Don't overwrite a real full-text banner with a generic Engine A fallback
        if let existing = activeNotification,
           Date().timeIntervalSince(existing.receivedAt) < 2.0,
           (existing.bundleId.caseInsensitiveCompare(banner.bundleId) == .orderedSame ||
            existing.appName.caseInsensitiveCompare(banner.appName) == .orderedSame),
           banner.isGenericFallback && !existing.isGenericFallback {
            return
        }

        notifDismissItem?.cancel()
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
        guard notificationMode != .off else { return }
        lastNotificationWasFocusMuted = false

        if var current = activeNotification,
           Date().timeIntervalSince(current.receivedAt) < 3.5,
           (current.bundleId.caseInsensitiveCompare(bundleOrApp) == .orderedSame ||
            current.appName.caseInsensitiveCompare(bundleOrApp) == .orderedSame ||
            current.appName.caseInsensitiveCompare(title) == .orderedSame) {
            current.title = title
            current.subtitle = subtitle
            current.body = body
            current.isMutedByFocus = false
            current.isGenericFallback = false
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
            body: body,
            isMutedByFocus: false,
            isGenericFallback: false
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
        // Also preview a full-text message if user is testing in Full Text mode while Accessibility/Focus blocks OS banner
        notifEngine?.sendRealSystemTestNotification()
        if !notifAXTrusted {
            let demo = NotificationBanner(
                appName: "Telegram",
                bundleId: "ru.keepcoder.Telegram",
                title: "NizomiyIsland",
                subtitle: "",
                body: language == .uz ? "To'liq xabar ko'rinishi tayyor!"
                    : (language == .ru ? "Полный текст сообщений готов!" : "Full message preview ready!"),
                isMutedByFocus: false,
                isGenericFallback: false
            )
            presentNotification(demo)
        }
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
        if !value { isMenuOpenHold = false }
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
