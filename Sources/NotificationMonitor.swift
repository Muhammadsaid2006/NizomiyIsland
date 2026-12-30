import AppKit
import ApplicationServices
import Foundation

// Universal macOS Notification Interceptor via Accessibility (AXObserver on NotificationCenter).
// Captures real incoming banners from Telegram, AyuGram, WhatsApp, Messages, Chrome, Mail, Slack, and any macOS app.

@MainActor
final class NotificationMonitor {
    private var observer: AXObserver?
    private var ncAppElement: AXUIElement?
    private var ncPid: pid_t = 0
    private var pollTimer: Timer?
    private var recentHashes: [String: Date] = [:]
    private let onBanner: (NotificationBanner) -> Void
    private let onTrustChanged: (Bool) -> Void

    private(set) var isTrusted: Bool = false

    init(
        onBanner: @escaping (NotificationBanner) -> Void,
        onTrustChanged: @escaping (Bool) -> Void
    ) {
        self.onBanner = onBanner
        self.onTrustChanged = onTrustChanged
    }

    func start() {
        checkTrustAndAttach()
        // Re-check trust / NC restarts + lightweight banner sweep every 1.2s when trusted
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.checkTrustAndAttach()
                if self.isTrusted {
                    self.scanOpenWindows()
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

    private func checkTrustAndAttach() {
        let trusted = AXIsProcessTrusted()
        if trusted != isTrusted {
            isTrusted = trusted
            onTrustChanged(trusted)
        }
        guard trusted else {
            detach()
            return
        }

        guard let ncApp = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.notificationcenterui"
        }) else { return }

        if ncPid != ncApp.processIdentifier || observer == nil {
            attach(to: ncApp.processIdentifier)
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
                monitor.inspectWindow(element)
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

    private func scanOpenWindows() {
        guard isTrusted, let appEl = ncAppElement else { return }
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let windows = winsRef as? [AXUIElement] else { return }
        for win in windows {
            extractBanners(from: win)
        }
    }

    private func inspectWindow(_ element: AXUIElement) {
        // Delay briefly so NotificationCenter finishes laying out the banner text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            Task { @MainActor in
                self?.extractBanners(from: element)
            }
        }
    }

    private func extractBanners(from root: AXUIElement) {
        var collectedTexts: [String] = []
        var candidateAppName: String = ""
        walkAX(root, depth: 0, maxDepth: 9, texts: &collectedTexts, appName: &candidateAppName)

        // Filter system chrome / action button labels
        let ignored: Set<String> = [
            "Close", "Options", "Reply", "Clear", "Clear All", "Show Less", "Show More",
            "Notification Center", "Open", "Snooze", "Mute", "View", "Actions", "Notifications"
        ]
        var cleaned: [String] = []
        for t in collectedTexts {
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !ignored.contains(trimmed) else { continue }
            if cleaned.last != trimmed {
                cleaned.append(trimmed)
            }
        }

        guard !cleaned.isEmpty else { return }

        // Typical macOS banner AX text order: [AppName (optional or in description), Title, Subtitle (optional), Body]
        var appName = candidateAppName
        var title = ""
        var subtitle = ""
        var body = ""

        if appName.isEmpty && cleaned.count >= 2 {
            // Check if first string matches a known installed/running app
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

        // Skip our own test or empty chrome
        if title.isEmpty && body.isEmpty { return }

        let resolved = resolveApp(named: appName)
        let banner = NotificationBanner(
            appName: resolved?.name ?? appName,
            bundleId: resolved?.bundleId ?? "",
            title: title,
            subtitle: subtitle,
            body: body
        )

        // Deduplicate within 6 seconds
        let now = Date()
        recentHashes = recentHashes.filter { now.timeIntervalSince($0.value) < 6.0 }
        guard recentHashes[banner.dedupKey] == nil else { return }
        recentHashes[banner.dedupKey] = now

        onBanner(banner)
    }

    private func walkAX(
        _ el: AXUIElement,
        depth: Int,
        maxDepth: Int,
        texts: inout [String],
        appName: inout String
    ) {
        guard depth <= maxDepth else { return }

        let role = copyStringAttr(el, kAXRoleAttribute as CFString) ?? ""
        let subrole = copyStringAttr(el, kAXSubroleAttribute as CFString) ?? ""
        let desc = copyStringAttr(el, kAXDescriptionAttribute as CFString) ?? ""
        let title = copyStringAttr(el, kAXTitleAttribute as CFString) ?? ""
        let value = copyStringAttr(el, kAXValueAttribute as CFString) ?? ""

        // Capture app name from banner/alert container description (e.g., "Telegram, ...")
        if appName.isEmpty && (subrole.contains("NotificationCenterBanner") || subrole.contains("NotificationCenterAlert") || role == "AXGroup") {
            if !desc.isEmpty && !desc.lowercased().contains("notification center") {
                let firstPart = desc.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !firstPart.isEmpty && firstPart.count < 42 {
                    if resolveApp(named: firstPart) != nil {
                        appName = firstPart
                    }
                }
            }
        }

        if role == "AXStaticText" {
            let text = !value.isEmpty ? value : (!title.isEmpty ? title : desc)
            if !text.isEmpty {
                texts.append(text)
            }
        }

        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                walkAX(child, depth: depth + 1, maxDepth: maxDepth, texts: &texts, appName: &appName)
            }
        }
    }

    private func copyStringAttr(_ el: AXUIElement, _ attr: CFString) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return val as? String
    }

    func resolveApp(named rawName: String) -> (name: String, bundleId: String, icon: NSImage)? {
        let lower = rawName.lowercased()
        guard !lower.isEmpty else { return nil }

        // Check running apps first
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

        // Check /Applications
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
