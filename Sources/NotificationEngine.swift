import AppKit
import ApplicationServices
import Foundation

// DUAL-ENGINE UNIVERSAL MACOS NOTIFICATION SYSTEM (macOS 14 – 27.3+)
//
// Engine A (Zero-Permission, Always Works — even when Focus / Do Not Disturb is ON!):
//   Streams real-time delivery events from `usernoted` / `com.apple.unc` via `/usr/bin/log stream`.
//   Captures the EXACT bundleId, real app icon, real app name, and Focus/DND mute status within ~50ms
//   for EVERY app (Telegram, AyuGram, WhatsApp, Chrome, Messages, Mail, Slack, etc.).
//
// Engine B (Accessibility Live Banner Enricher):
//   When Accessibility is granted AND Focus/DND is OFF, reads the exact Sender Title, Subtitle,
//   and Message Body off the live NotificationCenter banner (`AXObserver`) and upgrades the live
//   Dynamic Island banner with full message text!

private final class UncLogStreamWorker: @unchecked Sendable {
    private var process: Process?
    private var pipe: Pipe?
    private var buffer = Data()
    private let queue = DispatchQueue(label: "uz.nizomiy.notiflog")
    private var shouldRun = false

    private let onLine: @Sendable (String) -> Void
    private let onStateChange: @Sendable (Bool) -> Void

    init(onLine: @escaping @Sendable (String) -> Void, onStateChange: @escaping @Sendable (Bool) -> Void) {
        self.onLine = onLine
        self.onStateChange = onStateChange
    }

    func start() {
        queue.async { [weak self] in
            self?.shouldRun = true
            self?.spawn()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.shouldRun = false
            self?.terminate()
        }
    }

    private func terminate() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        pipe = nil
        buffer.removeAll()
        onStateChange(false)
    }

    private func spawn() {
        terminate()
        guard shouldRun else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream",
            "--style", "compact",
            "--predicate",
            "(process == \"usernoted\" OR process == \"NotificationCenter\") AND subsystem == \"com.apple.unc\" AND (eventMessage CONTAINS \"Delivering <NotificationRecord\" OR eventMessage CONTAINS \"muted by DND\")"
        ]

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        self.process = proc
        self.pipe = outPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            self?.queue.async { self?.consume(chunk) }
        }

        proc.terminationHandler = { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 3.0) {
                guard let self = self, self.shouldRun else { return }
                self.spawn()
            }
        }

        do {
            try proc.run()
            onStateChange(true)
        } catch {
            NSLog("NizomiyIsland: log stream failed: %@", error.localizedDescription)
        }
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        let nl = UInt8(ascii: "\n")
        while let idx = buffer.firstIndex(of: nl) {
            let lineData = buffer.subdata(in: buffer.startIndex..<idx)
            buffer.removeSubrange(buffer.startIndex...idx)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                onLine(line)
            }
        }
    }
}

@MainActor
final class NotificationEngine {
    // Callbacks
    private let onNewBanner: (NotificationBanner) -> Void
    private let onEnrichBanner: (String, String, String, String) -> Void
    private let onStatusChanged: (Bool, Bool) -> Void

    // Engine A: usernoted log stream worker
    private var logWorker: UncLogStreamWorker?
    private var logActive = false
    private var recentEventIds: [String: Date] = [:]
    private var pendingDndFlags: [String: Bool] = [:]

    // Engine B: AXObserver on NotificationCenter
    var autoDismissNativeBanners: Bool = true
    private var observer: AXObserver?
    private var ncAppElement: AXUIElement?
    private var ncPid: pid_t = 0
    private var axPollTimer: Timer?
    private var axTrusted: Bool = false
    private var recentAxHashes: [String: Date] = [:]

    init(
        onNewBanner: @escaping (NotificationBanner) -> Void,
        onEnrichBanner: @escaping (String, String, String, String) -> Void,
        onStatusChanged: @escaping (Bool, Bool) -> Void
    ) {
        self.onNewBanner = onNewBanner
        self.onEnrichBanner = onEnrichBanner
        self.onStatusChanged = onStatusChanged
    }

    func start() {
        startLogStream()
        startAXEnricher()
    }

    func stop() {
        logWorker?.stop()
        logWorker = nil
        stopAXEnricher()
    }

    func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [key: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        _ = CGRequestPostEventAccess()
        _ = CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func sendRealSystemTestNotification() {
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = [
                "-e",
                "display notification \"Live notification intercepted by NizomiyIsland!\" with title \"NizomiyIsland\" subtitle \"Live Test\""
            ]
            try? proc.run()
        }
    }

    // MARK: - Engine A: Zero-Permission `usernoted` Unified Log Stream

    private func startLogStream() {
        let worker = UncLogStreamWorker(
            onLine: { [weak self] line in
                Task { @MainActor in self?.parseLogLine(line) }
            },
            onStateChange: { [weak self] active in
                Task { @MainActor in
                    guard let self = self else { return }
                    self.logActive = active
                    self.onStatusChanged(active, self.axTrusted)
                }
            }
        )
        self.logWorker = worker
        worker.start()
    }

    private func parseLogLine(_ line: String) {
        // Track Focus/DND mute events for a notification UUID
        if line.contains("muted by DND") {
            if let uuid = extractFirstMatch(in: line, pattern: "\\(([A-F0-9-]{6,})\\) muted by DND") {
                Task { @MainActor [weak self] in
                    self?.pendingDndFlags[uuid] = true
                }
            }
            return
        }

        // Capture real incoming notification delivery:
        // Delivering <NotificationRecord app:"com.xxx.yyy" ident:"..." req:"..." uuid:"B9EBDA91" ...>
        guard line.contains("Delivering <NotificationRecord") else { return }
        guard let bundleId = extractFirstMatch(in: line, pattern: "app:\"([^\"]+)\"") else { return }
        let uuid = extractFirstMatch(in: line, pattern: "uuid:\"([^\"]+)\"") ?? UUID().uuidString

        // Ignore internal system noise
        let ignoredBundles: Set<String> = [
            "com.apple.notificationcenterui",
            "com.apple.controlcenter",
            "com.apple.SystemUIServer"
        ]
        if ignoredBundles.contains(bundleId) { return }

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let now = Date()
            self.recentEventIds = self.recentEventIds.filter { now.timeIntervalSince($0.value) < 8.0 }
            let dedupId = "\(bundleId)|\(uuid)"
            guard self.recentEventIds[dedupId] == nil else { return }
            self.recentEventIds[dedupId] = now

            // Trigger immediate burst AX banner scans so full sender & message body are captured ASAP
            if self.axTrusted {
                for delay in [0.12, 0.32, 0.65] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        Task { @MainActor in self?.scanBannerWindows() }
                    }
                }
            }

            // Wait 260ms so AXObserver has first chance to deliver full sender + body before fallback fires
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
                Task { @MainActor in
                    guard let self = self else { return }
                    let isMuted = self.pendingDndFlags.removeValue(forKey: uuid) ?? false
                    let appName = self.displayName(forBundleId: bundleId)
                    let fallbackBody = isMuted ? "New message" : "New notification"

                    let banner = NotificationBanner(
                        appName: appName,
                        bundleId: bundleId,
                        title: appName,
                        subtitle: "",
                        body: fallbackBody,
                        isMutedByFocus: isMuted,
                        isGenericFallback: true
                    )
                    self.onNewBanner(banner)
                }
            }
        }
    }

    private func extractFirstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    // MARK: - Engine B: AXObserver Live Banner Enricher (Full Sender & Message Text)

    private func startAXEnricher() {
        checkAXTrustAndAttach()
        axPollTimer?.invalidate()
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.checkAXTrustAndAttach()
                if self.axTrusted {
                    self.scanBannerWindows()
                }
            }
        }
    }

    private func stopAXEnricher() {
        axPollTimer?.invalidate()
        axPollTimer = nil
        detachAX()
    }

    private func checkAXTrustAndAttach() {
        let trusted = AXIsProcessTrusted()
        let ncApp = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.notificationcenterui"
        })
        let currentNcPid = ncApp?.processIdentifier ?? 0

        if trusted != axTrusted || currentNcPid != ncPid {
            axTrusted = trusted
            if trusted && currentNcPid > 0 {
                attachAX(to: currentNcPid)
            } else {
                detachAX()
            }
            onStatusChanged(logActive, axTrusted)
        }
    }

    private func detachAX() {
        if let obs = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        observer = nil
        ncAppElement = nil
        ncPid = 0
    }

    private func attachAX(to pid: pid_t) {
        detachAX()
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, _, refcon in
            guard let refcon = refcon else { return }
            let engine = Unmanaged<NotificationEngine>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in
                engine.scheduleAXInspect(element)
            }
        }

        guard AXObserverCreate(pid, callback, &obs) == .success, let createdObs = obs else { return }
        let appEl = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        AXObserverAddNotification(createdObs, appEl, kAXWindowCreatedNotification as CFString, refcon)
        AXObserverAddNotification(createdObs, appEl, kAXCreatedNotification as CFString, refcon)
        AXObserverAddNotification(createdObs, appEl, kAXLayoutChangedNotification as CFString, refcon)
        AXObserverAddNotification(createdObs, appEl, kAXValueChangedNotification as CFString, refcon)
        AXObserverAddNotification(createdObs, appEl, kAXFocusedUIElementChangedNotification as CFString, refcon)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(createdObs), .defaultMode)
        self.observer = createdObs
        self.ncAppElement = appEl
        self.ncPid = pid
    }

    private func scheduleAXInspect(_ element: AXUIElement) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
            Task { @MainActor in
                self?.inspectAXRoot(element)
            }
        }
    }

    private func scanBannerWindows() {
        guard axTrusted, let appEl = ncAppElement else { return }
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let windows = winsRef as? [AXUIElement] else { return }
        for win in windows {
            inspectAXRoot(win)
        }
    }

    private func inspectAXRoot(_ root: AXUIElement) {
        var bannerNodes: [AXUIElement] = []
        findBannerContainers(root, depth: 0, maxDepth: 16, results: &bannerNodes)

        if !bannerNodes.isEmpty {
            for node in bannerNodes {
                parseAXBanner(node)
            }
            return
        }

        // Ignore full Notification Center sidebar drawer (only if not a full-screen transparent banner overlay)
        if let size = copySizeAttr(root), size.height > 440, size.width < 520 {
            return
        }
        parseAXBanner(root)
    }

    private func findBannerContainers(_ el: AXUIElement, depth: Int, maxDepth: Int, results: inout [AXUIElement]) {
        guard depth <= maxDepth else { return }
        let role = copyStringAttr(el, kAXRoleAttribute as CFString) ?? ""
        let subrole = copyStringAttr(el, kAXSubroleAttribute as CFString) ?? ""
        let identifier = copyStringAttr(el, "AXIdentifier" as CFString) ?? ""
        let lowerId = identifier.lowercased()
        let lowerSub = subrole.lowercased()

        if subrole == "AXNotificationCenterBanner" ||
           subrole == "AXNotificationCenterAlert" ||
           lowerSub.contains("notificationcenterbanner") ||
           lowerSub.contains("notificationcenteralert") ||
           lowerId.contains("notificationbanner") ||
           lowerId.contains("notificationalert") ||
           lowerId.contains("bannerview") ||
           lowerId.contains("ncnotification") {
            results.append(el)
            return
        }

        // macOS 15-27.3 fallback: detect compact top-right floating banner groups inside full-screen NotificationCenter host window
        if depth >= 1 && (role == "AXGroup" || role == "AXButton" || role == "AXCell") {
            if let sz = copySizeAttr(el), let pos = copyPositionAttr(el),
               sz.width >= 240 && sz.width <= 460 && sz.height >= 40 && sz.height <= 220 {
                let screenW = NSScreen.main?.frame.width ?? 1280
                if pos.x >= screenW * 0.45 && pos.y <= 340 {
                    // Check if it carries real text/description (avoid empty layout containers)
                    let desc = copyStringAttr(el, kAXDescriptionAttribute as CFString) ?? ""
                    if !desc.isEmpty && !desc.lowercased().contains("notification center") {
                        results.append(el)
                        return
                    }
                }
            }
        }

        var chRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &chRef) == .success,
           let children = chRef as? [AXUIElement] {
            for c in children {
                findBannerContainers(c, depth: depth + 1, maxDepth: maxDepth, results: &results)
            }
        }
    }

    private func copyPositionAttr(_ el: AXUIElement) -> CGPoint? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &val) == .success,
              let axVal = val else { return nil }
        var pt = CGPoint.zero
        if CFGetTypeID(axVal) == AXValueGetTypeID() && AXValueGetValue(axVal as! AXValue, .cgPoint, &pt) {
            return pt
        }
        return nil
    }

    private func parseAXBanner(_ node: AXUIElement) {
        var texts: [String] = []
        var appName = ""
        var descriptions: [String] = []
        walkAX(node, depth: 0, maxDepth: 18, texts: &texts, appName: &appName, descriptions: &descriptions)

        let ignored: Set<String> = [
            "Close", "Options", "Reply", "Clear", "Clear All", "Show Less", "Show More",
            "Notification Center", "Open", "Snooze", "Mute", "View", "Actions",
            "Notifications", "Widgets", "Edit Widgets", "Done", "now"
        ]
        var cleaned: [String] = []
        for t in texts {
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !ignored.contains(trimmed) else { continue }
            if cleaned.last != trimmed { cleaned.append(trimmed) }
        }
        if cleaned.isEmpty {
            for desc in descriptions {
                let parts = desc.components(separatedBy: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !ignored.contains($0) }
                if parts.count >= 2 {
                    cleaned = parts
                    break
                }
            }
        }
        guard !cleaned.isEmpty else { return }

        if appName.isEmpty && cleaned.count >= 2, resolveApp(named: cleaned[0]) != nil {
            appName = cleaned.removeFirst()
        }

        let title = cleaned[0]
        let subtitle = cleaned.count >= 3 ? cleaned[1] : ""
        let body = cleaned.count >= 3 ? cleaned.dropFirst(2).joined(separator: " ") : (cleaned.count == 2 ? cleaned[1] : "")

        guard !title.isEmpty || !body.isEmpty else { return }
        let key = "\(appName)|\(title)|\(subtitle)|\(body)"
        let now = Date()
        recentAxHashes = recentAxHashes.filter { now.timeIntervalSince($0.value) < 7.0 }
        guard recentAxHashes[key] == nil else { return }
        recentAxHashes[key] = now

        let resolved = resolveApp(named: appName.isEmpty ? title : appName)
        let targetApp = resolved?.name ?? (appName.isEmpty ? title : appName)
        let targetBid = resolved?.bundleId ?? ""

        // Enrich an existing Engine A notification OR present directly if Engine A missed it
        onEnrichBanner(targetBid.isEmpty ? targetApp : targetBid, title, subtitle, body)

        // Optionally auto-dismiss the native top-right macOS banner so it only appears in NizomiyIsland
        if autoDismissNativeBanners && axTrusted {
            dismissNativeAXBanner(node)
        }
    }

    private func dismissNativeAXBanner(_ node: AXUIElement) {
        // 1. Check banner's own Accessibility actions (Close / Clear / Cancel) — NEVER AXPress on banner itself
        var actionsRef: CFArray?
        if AXUIElementCopyActionNames(node, &actionsRef) == .success,
           let actions = actionsRef as? [String] {
            for act in actions {
                let lower = act.lowercased()
                if act == kAXCancelAction || lower.contains("name:close") || lower.contains("name:clear") {
                    if AXUIElementPerformAction(node, act as CFString) == .success {
                        return
                    }
                }
            }
        }
        // 2. Fallback: find explicit "Close" / "Clear" AXButton inside this banner container
        if let closeBtn = findCloseButton(in: node, depth: 0, maxDepth: 6) {
            _ = AXUIElementPerformAction(closeBtn, kAXPressAction as CFString)
        }
    }

    private func findCloseButton(in el: AXUIElement, depth: Int, maxDepth: Int) -> AXUIElement? {
        guard depth <= maxDepth else { return nil }
        let role = copyStringAttr(el, kAXRoleAttribute as CFString) ?? ""
        if role == "AXButton" {
            let title = (copyStringAttr(el, kAXTitleAttribute as CFString) ?? "").lowercased()
            let desc = (copyStringAttr(el, kAXDescriptionAttribute as CFString) ?? "").lowercased()
            if title == "close" || title == "clear" || desc == "close" || desc == "clear" {
                return el
            }
        }
        var chRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &chRef) == .success,
           let children = chRef as? [AXUIElement] {
            for c in children {
                if let found = findCloseButton(in: c, depth: depth + 1, maxDepth: maxDepth) {
                    return found
                }
            }
        }
        return nil
    }

    private func walkAX(
        _ el: AXUIElement,
        depth: Int,
        maxDepth: Int,
        texts: inout [String],
        appName: inout String,
        descriptions: inout [String]
    ) {
        guard depth <= maxDepth else { return }
        let role = copyStringAttr(el, kAXRoleAttribute as CFString) ?? ""
        let subrole = copyStringAttr(el, kAXSubroleAttribute as CFString) ?? ""
        let desc = copyStringAttr(el, kAXDescriptionAttribute as CFString) ?? ""
        let title = copyStringAttr(el, kAXTitleAttribute as CFString) ?? ""
        let value = copyStringAttr(el, kAXValueAttribute as CFString) ?? ""

        if !desc.isEmpty && !desc.lowercased().contains("notification center") {
            if subrole.contains("NotificationCenter") || role == "AXGroup" || role == "AXWindow" {
                descriptions.append(desc)
                if appName.isEmpty {
                    let firstPart = desc.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !firstPart.isEmpty && firstPart.count < 42, resolveApp(named: firstPart) != nil {
                        appName = firstPart
                    }
                }
            }
        }
        if role == "AXStaticText" || role == "AXTextField" || role == "AXTextArea" || role == "AXHeading" {
            let text = !value.isEmpty ? value : (!title.isEmpty ? title : desc)
            if !text.isEmpty { texts.append(text) }
        }
        var chRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &chRef) == .success,
           let children = chRef as? [AXUIElement] {
            for c in children {
                walkAX(c, depth: depth + 1, maxDepth: maxDepth, texts: &texts, appName: &appName, descriptions: &descriptions)
            }
        }
    }

    private func copyStringAttr(_ el: AXUIElement, _ attr: CFString) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return val as? String
    }

    private func copySizeAttr(_ el: AXUIElement) -> CGSize? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &val) == .success,
              let axVal = val else { return nil }
        var size = CGSize.zero
        if CFGetTypeID(axVal) == AXValueGetTypeID() && AXValueGetValue(axVal as! AXValue, .cgSize, &size) {
            return size
        }
        return nil
    }

    // MARK: - App Icon & Activation Helpers

    func displayName(forBundleId bundleId: String) -> String {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleId }),
           let name = app.localizedName, !name.isEmpty {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            if let bundle = Bundle(url: url),
               let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String),
               !name.isEmpty {
                return name
            }
            return url.deletingPathExtension().lastPathComponent
        }
        // Friendly fallback from bundleId last segment
        return bundleId.components(separatedBy: ".").last ?? bundleId
    }

    func resolveApp(named rawName: String) -> (name: String, bundleId: String, icon: NSImage)? {
        let lower = rawName.lowercased()
        guard !lower.isEmpty else { return nil }

        for app in NSWorkspace.shared.runningApplications {
            let name = app.localizedName ?? ""
            let bid = app.bundleIdentifier ?? ""
            if name.lowercased() == lower ||
               (lower.contains("telegram") && (bid.lowercased().contains("telegram") || bid.lowercased().contains("ayugram"))) ||
               (lower.contains("ayugram") && bid.lowercased().contains("ayugram")) ||
               (lower.contains("whatsapp") && bid.lowercased().contains("whatsapp")) ||
               (lower.contains("chrome") && bid == "com.google.Chrome") {
                let icon = app.icon ?? NSWorkspace.shared.icon(forFile: app.bundleURL?.path ?? "/Applications")
                return (name.isEmpty ? rawName : name, bid, icon)
            }
        }
        for base in ["/Applications/\(rawName).app", "/System/Applications/\(rawName).app"] {
            if FileManager.default.fileExists(atPath: base) {
                let bid = Bundle(path: base)?.bundleIdentifier ?? ""
                return (rawName, bid, NSWorkspace.shared.icon(forFile: base))
            }
        }
        return nil
    }

    func iconForBanner(_ banner: NotificationBanner) -> NSImage {
        if !banner.bundleId.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: banner.bundleId) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let resolved = resolveApp(named: banner.appName) {
            return resolved.icon
        }
        return NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "Notification") ?? NSImage()
    }

    func activateApp(for banner: NotificationBanner) {
        if !banner.bundleId.isEmpty,
           let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == banner.bundleId }) {
            app.activate(options: [.activateAllWindows])
            return
        }
        if !banner.bundleId.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: banner.bundleId) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        if let resolved = resolveApp(named: banner.appName), !resolved.bundleId.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: resolved.bundleId) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
