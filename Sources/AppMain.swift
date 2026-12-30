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
    private var clickOutsideMonitor: Any?
    private var collapseWorkItem: DispatchWorkItem?
    private var expandWorkItem: DispatchWorkItem?

    private let panelWidth: CGFloat = 520
    private let panelHeight: CGFloat = 350

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupPanel()
        setupStatusBar()
        state.start()
        setupMouseTracking()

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
        menu.addItem(NSMenuItem(title: "Toggle Lyrics Panel", action: #selector(toggleLyrics), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Test Notification Banner", action: #selector(testNotif), keyEquivalent: ""))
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

    private func setupMouseTracking() {
        let movedHandler: () -> Void = { [weak self] in
            Task { @MainActor in self?.evaluatePointer() }
        }
        mouseGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
            movedHandler()
        }
        mouseLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            movedHandler()
            return event
        }
        // Close if user clicks outside while unpinned
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.state.isExpanded, !self.state.isPinnedOpen else { return }
                if !self.isPointerInsideActiveHitbox(padding: 8) {
                    self.state.setExpanded(false)
                }
            }
        }
    }

    private func isPointerInsideActiveHitbox(padding: CGFloat) -> Bool {
        guard let screen = targetScreen() else { return false }
        let loc = NSEvent.mouseLocation
        let sf = screen.frame
        let size = state.currentSize
        let hitW = max(size.width, state.notchWidth) + padding * 2
        let hitH = size.height + padding
        let rect = NSRect(x: sf.midX - hitW / 2, y: sf.maxY - hitH, width: hitW, height: hitH)
        return rect.contains(loc)
    }

    private func evaluatePointer() {
        guard let screen = targetScreen() else { return }
        let loc = NSEvent.mouseLocation
        let sf = screen.frame
        let size = state.currentSize

        // Exact interactive surface for click-through control
        let interactRect = NSRect(
            x: sf.midX - size.width / 2 - 4,
            y: sf.maxY - size.height - 4,
            width: size.width + 8,
            height: size.height + 6
        )
        let overSurface = interactRect.contains(loc)
        panel?.ignoresMouseEvents = !overSurface

        // Hover-to-open trigger zone (notch area when collapsed, generous box when expanded)
        if !state.isExpanded {
            let triggerW = max(size.width, state.notchWidth) + 16
            let triggerH = max(size.height, state.notchHeight) + 4
            let triggerRect = NSRect(x: sf.midX - triggerW / 2, y: sf.maxY - triggerH, width: triggerW, height: triggerH)
            if triggerRect.contains(loc) {
                // Only auto-expand on hover if no click-to-open notification is currently showing (let user click banner!)
                guard state.activeNotification == nil else { return }
                if expandWorkItem == nil {
                    let item = DispatchWorkItem { [weak self] in
                        Task { @MainActor in
                            guard let self = self else { return }
                            self.expandWorkItem = nil
                            if self.isPointerInsideActiveHitbox(padding: 12) && self.state.activeNotification == nil {
                                self.state.setExpanded(true)
                            }
                        }
                    }
                    expandWorkItem = item
                    // Tiny 90ms intentional dwell prevents accidental flicker when scrubbing top menu bar!
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: item)
                }
            } else {
                expandWorkItem?.cancel()
                expandWorkItem = nil
            }
        } else {
            // While expanded: generous exit hysteresis + respect Pin
            let stayInside = isPointerInsideActiveHitbox(padding: 20)
            if stayInside || state.isPinnedOpen {
                collapseWorkItem?.cancel()
                collapseWorkItem = nil
            } else if collapseWorkItem == nil {
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.collapseWorkItem = nil
                        if !self.state.isPinnedOpen && !self.isPointerInsideActiveHitbox(padding: 18) {
                            self.state.setExpanded(false)
                        }
                    }
                }
                collapseWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: item)
            }
        }
    }

    @objc private func toggleIsland() {
        let next = !state.isExpanded
        state.isPinnedOpen = next
        state.setExpanded(next)
    }

    @objc private func toggleLyrics() {
        state.selectedTab = .music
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

    @objc private func testNotif() {
        state.isPinnedOpen = false
        state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.state.triggerTestNotification()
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
