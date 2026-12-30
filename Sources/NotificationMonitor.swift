import AppKit
import ApplicationServices
import Foundation

// Universal macOS Notification Interceptor (macOS 14 – 27.3+)
// Observes com.apple.notificationcenterui via AXObserver + lightweight fallback sweep
// to reliably capture banners/alerts from Telegram, AyuGram, WhatsApp, Chrome, Mail, Messages, Slack, and any app.

@MainActor
final class NotificationMonitor {
    private var observer: AXObserver?
    private var ncAppElement: AXUIElement?
    private var ncPid: pid_t = 0
    private var pollTimer: Timer?
    private var recentHashes: [String: Date] = [:]
    private let onBanner: (NotificationBanner) -> Void
    private let onStatusChanged: (Bool, pid_t) -> Void

    private(set) var isTrusted: Bool = false

    init(
        onBanner: @escaping (NotificationBanner) -> Void,
        onStatusChanged: @escaping (Bool, pid_t) -> Void
    ) {
        self.onBanner = onBanner
        self.onStatusChanged = onStatusChanged
    }

    func start() {
        checkTrustAndAttach()
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.checkTrustAndAttach()
                if self.isTrusted {
                    self.scanBannerWindows()
                }
            }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        detach()
    }

    func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [key: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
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
                "display notification \"Real macOS notification captured by NizomiyIsland!\" with title \"NizomiyIsland\" subtitle \"Live Verification\""
            ]
            try? proc.run()
        }
    }

    private func checkTrustAndAttach() {
        let trusted = AXIsProcessTrusted()
        let ncApp = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.notificationcenterui"
        })
        let currentNcPid = ncApp?.processIdentifier ?? 0

        if trusted != isTrusted || currentNcPid != ncPid {
            isTrusted = trusted
            if trusted && currentNcPid > 0 {
                attach(to: currentNcPid)
            } else {
                detach()
            }
            onStatusChanged(isTrusted, ncPid)
        }
    }

    private func detach() {
        if let obs = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        observer = nil
        ncAppElement = nil
        ncPid = 0
    }

    private func attach(to pid: pid_t) {
        detach()
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, _, refcon in
            guard let refcon = refcon else { return }
            let monitor = Unmanaged<NotificationMonitor>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in
                monitor.scheduleInspect(element)
            }
        }

        let err = AXObserverCreate(pid, callback, &obs)
        guard err == .success, let createdObs = obs else { return }

        let appEl = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        AXObserverAddNotification(createdObs, appEl, kAXWindowCreatedNotification as CFString, refcon)
        AXObserverAddNotification(createdObs, appEl, kAXCreatedNotification as CFString, refcon)
        AXObserverAddNotification(createdObs, appEl, kAXLayoutChangedNotification as CFString, refcon)
        AXObserverAddNotification(createdObs, appEl, kAXFocusedWindowChangedNotification as CFString, refcon)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(createdObs), .defaultMode)
        self.observer = createdObs
        self.ncAppElement = appEl
        self.ncPid = pid
    }

    private func scheduleInspect(_ element: AXUIElement) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            Task { @MainActor in
                self?.inspectRoot(element)
            }
        }
    }

    private func scanBannerWindows() {
        guard isTrusted, let appEl = ncAppElement else { return }
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let windows = winsRef as? [AXUIElement] else { return }
        for win in windows {
            inspectRoot(win)
        }
    }

    private func inspectRoot(_ root: AXUIElement) {
        // Ignore the full Notification Center / Widgets sidebar drawer (tall windows near screen height)
        if let size = copySizeAttr(root), size.height > 460 {
            // Still check if it explicitly contains an active banner subrole node
            var bannerNodes: [AXUIElement] = []
            findBannerContainers(root, depth: 0, maxDepth: 12, results: &bannerNodes)
            for node in bannerNodes {
                parseBannerNode(node)
            }
            return
        }

        // Locate discrete banner/alert nodes inside the window so stacked banners parse individually
        var bannerNodes: [AXUIElement] = []
        findBannerContainers(root, depth: 0, maxDepth: 12, results: &bannerNodes)

        if !bannerNodes.isEmpty {
            for node in bannerNodes {
                parseBannerNode(node)
            }
        } else {
            // Fallback for compact macOS 26/27 SwiftUI banner windows without legacy subroles
            parseBannerNode(root)
        }
    }

    private func findBannerContainers(
        _ el: AXUIElement,
        depth: Int,
        maxDepth: Int,
        results: inout [AXUIElement]
    ) {
        guard depth <= maxDepth else { return }
        let subrole = copyStringAttr(el, kAXSubroleAttribute as CFString) ?? ""
        let identifier = copyStringAttr(el, "AXIdentifier" as CFString) ?? ""

        if subrole == "AXNotificationCenterBanner" ||
           subrole == "AXNotificationCenterAlert" ||
           identifier.lowercased().contains("notificationbanner") ||
           identifier.lowercased().contains("notificationalert") {
            results.append(el)
            return
        }

        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                findBannerContainers(child, depth: depth + 1, maxDepth: maxDepth, results: &results)
            }
        }
    }

    private func parseBannerNode(_ node: AXUIElement) {
        var collectedTexts: [String] = []
        var candidateAppName: String = ""
        var containerDescriptions: [String] = []

        walkBanner(
            node,
            depth: 0,
            maxDepth: 18,
            texts: &collectedTexts,
            appName: &candidateAppName,
            descriptions: &containerDescriptions
        )

        // System chrome strings that should never be treated as notification content
        let ignored: Set<String> = [
            "Close", "Options", "Reply", "Clear", "Clear All", "Show Less", "Show More",
            "Notification Center", "Open", "Snooze", "Mute", "View", "Actions",
            "Notifications", "Widgets", "Edit Widgets", "Done", "now"
        ]

        var cleaned: [String] = []
        for raw in collectedTexts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !ignored.contains(trimmed) else { continue }
            if cleaned.last != trimmed {
                cleaned.append(trimmed)
            }
        }

        // macOS 15-27 SwiftUI banners often pack "AppName, Sender, Body" into AXDescription when static texts are merged
        if cleaned.isEmpty {
            for desc in containerDescriptions {
                let parts = desc
                    .components(separatedBy: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !ignored.contains($0) }
                if parts.count >= 2 {
                    cleaned = parts
                    break
                }
            }
        }

        guard !cleaned.isEmpty else { return }

        var appName = candidateAppName
        var title = ""
        var subtitle = ""
        var body = ""

        if appName.isEmpty && cleaned.count >= 2 {
            if resolveApp(named: cleaned[0]) != nil {
                appName = cleaned.removeFirst()
            }
        }

        if cleaned.count >= 3 {
            title = cleaned[0]
            subtitle = cleaned[1]
            body = cleaned.dropFirst(2).joined(separator: " ")
        } else if cleaned.count == 2 {
            title = cleaned[0]
            body = cleaned[1]
        } else if cleaned.count == 1 {
            title = cleaned[0]
        }

        if appName.isEmpty {
            appName = title.isEmpty ? "Notification" : title
        }

        guard !title.isEmpty || !body.isEmpty else { return }

        let resolved = resolveApp(named: appName)
        let banner = NotificationBanner(
            appName: resolved?.name ?? appName,
            bundleId: resolved?.bundleId ?? "",
            title: title,
            subtitle: subtitle,
            body: body
        )

        // Deduplicate within 7 seconds
        let now = Date()
        recentHashes = recentHashes.filter { now.timeIntervalSince($0.value) < 7.0 }
        guard recentHashes[banner.dedupKey] == nil else { return }
        recentHashes[banner.dedupKey] = now

        onBanner(banner)
    }

    private func walkBanner(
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

        // Capture app name or composite description from banner container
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
            if !text.isEmpty {
                texts.append(text)
            }
        }

        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                walkBanner(
                    child,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    texts: &texts,
                    appName: &appName,
                    descriptions: &descriptions
                )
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
               (lower.contains("chrome") && bid == "com.google.Chrome") ||
               (lower.contains("script editor") && bid == "com.apple.ScriptEditor2") {
                let icon = app.icon ?? NSWorkspace.shared.icon(forFile: app.bundleURL?.path ?? "/Applications")
                return (name.isEmpty ? rawName : name, bid, icon)
            }
        }

        let candidates = [
            "/Applications/\(rawName).app",
            "/System/Applications/\(rawName).app"
        ]
        for path in candidates {
            if FileManager.default.fileExists(atPath: path) {
                let bid = Bundle(path: path)?.bundleIdentifier ?? ""
                return (rawName, bid, NSWorkspace.shared.icon(forFile: path))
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
        return NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "Notification")
            ?? NSImage()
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
