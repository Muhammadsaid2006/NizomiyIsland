import AppKit
import ServiceManagement
import SwiftUI

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        ignoresMouseEvents = true
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = IslandState()
    private var panel: IslandPanel?
    private var statusItem: NSStatusItem?

    private var mouseGlobalMonitor: Any?
    private var mouseLocalMonitor: Any?
    private var clickGlobalMonitor: Any?

    private var expandWorkItem: DispatchWorkItem?
    private var collapseWorkItem: DispatchWorkItem?
    private var lastEvalTime: CFAbsoluteTime = 0

    // Panel larger than max expanded island + shadow so shadows never clip
    private let panelWidth: CGFloat = 520
    private let panelHeight: CGFloat = 400

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupPanel()
        setupStatusBar()
        state.start()
        setupPointerEngine()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.positionPanel() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        state.shutdown()
    }

    private func targetScreen() -> NSScreen? {
        if let notched = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notched
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func setupPanel() {
        let hosting = NSHostingView(rootView: IslandRootView(state: state))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        let p = IslandPanel(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
        p.contentView = hosting
        self.panel = p
        positionPanel()
        p.orderFrontRegardless()
    }

    private func positionPanel() {
        guard let screen = targetScreen(), let panel = panel else { return }
        let sf = screen.frame
        let topInset = screen.safeAreaInsets.top
        if topInset > 0 {
            let leftW = screen.auxiliaryTopLeftArea?.width ?? 0
            let rightW = screen.auxiliaryTopRightArea?.width ?? 0
            state.notchWidth = max(144, sf.width - leftW - rightW)
            state.notchHeight = topInset
        } else {
            state.notchWidth = 176
            state.notchHeight = 28
        }
        let x = sf.midX - panelWidth / 2
        let y = sf.maxY - panelHeight
        panel.setFrame(NSRect(x: x, y: y, width: panelWidth, height: panelHeight), display: true)
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "NizomiyIsland")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Open / Close Island", action: #selector(toggleIsland), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Toggle Synced Lyrics", action: #selector(toggleLyrics), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Send Real macOS Notification Test", action: #selector(sendRealNotif), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Preview Notification Pill", action: #selector(testNotif), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Test Charging Flash", action: #selector(testCharging), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLoginItem(_:)), keyEquivalent: "")
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit NizomiyIsland", action: #selector(quitApp), keyEquivalent: "q"))
        item.menu = menu
        self.statusItem = item
    }

    // MARK: - Smooth, Flicker-Free Hover & Click Engine

    private func setupPointerEngine() {
        let throttledCheck: () -> Void = { [weak self] in
            let now = CFAbsoluteTimeGetCurrent()
            guard let self = self, (now - self.lastEvalTime) >= 0.024 else { return }
            self.lastEvalTime = now
            Task { @MainActor in self.evaluatePointer() }
        }

        mouseGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
            throttledCheck()
        }
        mouseLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            throttledCheck()
            return event
        }
        clickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.state.isExpanded && !self.state.isPinnedOpen && !self.pointerInIsland(paddingX: 10, paddingBottom: 10) {
                    self.collapseWorkItem?.cancel()
                    self.collapseWorkItem = nil
                    self.state.setExpanded(false)
                } else if !self.state.isExpanded && self.state.activeNotification == nil && self.pointerInNotchTrigger() {
                    // Instant click-to-open on the notch
                    self.expandWorkItem?.cancel()
                    self.expandWorkItem = nil
                    self.state.setExpanded(true)
                }
            }
        }
    }

    private func pointerInIsland(paddingX: CGFloat, paddingBottom: CGFloat) -> Bool {
        guard let screen = targetScreen() else { return false }
        let loc = NSEvent.mouseLocation
        let sf = screen.frame
        let size = state.currentSize
        let w = max(size.width, state.notchWidth) + paddingX * 2
        let h = size.height + paddingBottom
        let rect = NSRect(x: sf.midX - w / 2, y: sf.maxY - h, width: w, height: h)
        return rect.contains(loc)
    }

    private func pointerInNotchTrigger() -> Bool {
        guard let screen = targetScreen() else { return false }
        let loc = NSEvent.mouseLocation
        let sf = screen.frame
        let size = state.currentSize
        let w = max(size.width, state.notchWidth) + 8
        let h = max(size.height, state.notchHeight) + 2
        let rect = NSRect(x: sf.midX - w / 2, y: sf.maxY - h, width: w, height: h)
        return rect.contains(loc)
    }

    private func evaluatePointer() {
        let overExactSurface = pointerInIsland(paddingX: 4, paddingBottom: 4)
        if panel?.ignoresMouseEvents == overExactSurface {
            panel?.ignoresMouseEvents = !overExactSurface
        }

        if !state.isExpanded {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil

            if state.activeNotification == nil && pointerInNotchTrigger() {
                if expandWorkItem == nil {
                    let item = DispatchWorkItem { [weak self] in
                        Task { @MainActor in
                            guard let self = self else { return }
                            self.expandWorkItem = nil
                            if !self.state.isExpanded && self.state.activeNotification == nil && self.pointerInNotchTrigger() {
                                self.state.setExpanded(true)
                            }
                        }
                    }
                    expandWorkItem = item
                    // 120ms intentional hover dwell avoids accidental opens while sweeping across menu bar
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
                }
            } else {
                expandWorkItem?.cancel()
                expandWorkItem = nil
            }
        } else {
            expandWorkItem?.cancel()
            expandWorkItem = nil

            // Generous exit hysteresis so hovering tabs/scrubber/lyrics never flickers closed
            let keepOpen = state.isPinnedOpen || pointerInIsland(paddingX: 24, paddingBottom: 24)
            if keepOpen {
                collapseWorkItem?.cancel()
                collapseWorkItem = nil
            } else if collapseWorkItem == nil {
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.collapseWorkItem = nil
                        if !self.state.isPinnedOpen && !self.pointerInIsland(paddingX: 20, paddingBottom: 20) {
                            self.state.setExpanded(false)
                        }
                    }
                }
                collapseWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: item)
            }
        }
    }

    @objc private func toggleIsland() {
        let next = !state.isExpanded
        state.isPinnedOpen = next
        state.setExpanded(next)
    }

    @objc private func toggleLyrics() {
        state.selectTab(.music)
        if !state.isExpanded {
            state.isPinnedOpen = true
            state.setExpanded(true)
            if !state.showLyricsDrawer {
                state.toggleLyricsDrawer()
            }
        } else {
            state.toggleLyricsDrawer()
        }
    }

    @objc private func sendRealNotif() {
        state.isPinnedOpen = false
        state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            self.state.triggerRealSystemNotification()
        }
    }

    @objc private func testNotif() {
        state.isPinnedOpen = false
        state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.state.triggerSimulatedNotification()
        }
    }

    @objc private func testCharging() {
        state.isPinnedOpen = false
        state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.state.triggerPowerFlash()
        }
    }

    @objc private func toggleLoginItem(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                sender.state = .off
            } else {
                try SMAppService.mainApp.register()
                sender.state = .on
            }
        } catch {
            NSLog("NizomiyIsland LoginItem error: \(error)")
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

@main
@MainActor
struct NizomiyIslandLauncher {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
