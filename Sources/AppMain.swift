import AppKit
import Darwin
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

    private let panelWidth: CGFloat = 560
    private let panelHeight: CGFloat = 520

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupPanel()
        setupStatusBar()
        state.onLanguageChanged = { [weak self] _ in
            self?.rebuildStatusMenu()
        }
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
        self.statusItem = item
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        guard let item = statusItem else { return }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: state.tr(.menuOpenClose), action: #selector(toggleIsland), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: state.tr(.menuToggleLyrics), action: #selector(toggleLyrics), keyEquivalent: ""))

        let langParent = NSMenuItem(title: state.tr(.menuLanguage), action: nil, keyEquivalent: "")
        let langSub = NSMenu()
        for lang in AppLanguage.allCases {
            let li = NSMenuItem(title: lang.nativeName, action: #selector(selectLanguageMenuItem(_:)), keyEquivalent: "")
            li.representedObject = lang.rawValue
            li.state = (state.language == lang) ? .on : .off
            langSub.addItem(li)
        }
        langParent.submenu = langSub
        menu.addItem(langParent)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: state.tr(.menuSendRealNotif), action: #selector(sendRealNotif), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: state.tr(.menuPreviewSong), action: #selector(testSongToast), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: state.tr(.menuPreviewAirPods), action: #selector(testAirPods), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: state.tr(.menuTestCharge), action: #selector(testCharging), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        let loginItem = NSMenuItem(title: state.tr(.menuLaunchAtLogin), action: #selector(toggleLoginItem(_:)), keyEquivalent: "")
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: state.tr(.menuQuit), action: #selector(quitApp), keyEquivalent: "q"))
        item.menu = menu
    }

    // MARK: - 2-Zone Hover & Click Engine (100% Clear of macOS 27.3 Live Activities Chevron ^)

    private func setupPointerEngine() {
        let throttledCheck: () -> Void = { [weak self] in
            let now = CFAbsoluteTimeGetCurrent()
            guard let self = self, (now - self.lastEvalTime) >= 0.024 else { return }
            self.lastEvalTime = now
            Task { @MainActor in self.evaluatePointer() }
        }

        mouseGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            if event.type == .leftMouseDragged {
                let isDraggingFile = NSPasteboard(name: .drag).types?.contains(.fileURL) ?? false
                if isDraggingFile {
                    Task { @MainActor in
                        guard let self = self else { return }
                        if !self.state.isExpanded && self.pointerInTriggerZone() {
                            self.panel?.ignoresMouseEvents = false
                            self.state.openForFileDrag()
                            return
                        }
                    }
                }
            }
            throttledCheck()
        }
        mouseLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            throttledCheck()
            return event
        }
        clickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.state.isExpanded && !self.pointerInIsland(paddingX: 10, paddingBottom: 10) {
                    self.collapseWorkItem?.cancel()
                    self.collapseWorkItem = nil
                    self.state.isMenuOpenHold = false
                    self.state.setExpanded(false)
                } else if !self.state.isExpanded && !self.state.isShowingTallCard && self.pointerInTriggerZone() {
                    self.expandWorkItem?.cancel()
                    self.expandWorkItem = nil
                    self.state.setExpanded(true)
                }
            }
        }
    }

    // Zone 1: Hardware Notch + Left Wing — keeps right trigger tucked inside the notch / right wing
    // so hovering or clicking macOS 27.3's Live Activities chevron (^ / <<) NEVER triggers or loses clicks!
    private func pointerInHardwareNotch() -> Bool {
        guard let screen = targetScreen() else { return false }
        let loc = NSEvent.mouseLocation
        let sf = screen.frame
        let leftExtent = max(state.notchWidth / 2, state.currentSize.width / 2)
        // Strictly stop before the right-side menu bar chevron (<< / ^)
        let rightExtent = state.isExpanded ? (state.currentSize.width / 2) : (state.notchWidth / 2 + 22)
        let leftX = sf.midX - leftExtent
        let rightX = sf.midX + rightExtent
        let rect = NSRect(
            x: leftX,
            y: sf.maxY - state.notchHeight,
            width: max(40, rightX - leftX),
            height: state.notchHeight
        )
        return rect.contains(loc)
    }

    // Zone 2: Visible Island Body strictly BELOW the menu bar (y <= sf.maxY - notchHeight)
    private func pointerInBody(paddingX: CGFloat, paddingBottom: CGFloat) -> Bool {
        let size = state.currentSize
        let bodyH = max(0, size.height - state.notchHeight)
        guard bodyH > 0.5, let screen = targetScreen() else { return false }
        let loc = NSEvent.mouseLocation
        let sf = screen.frame
        let w = size.width + paddingX * 2
        let h = bodyH + paddingBottom
        let rect = NSRect(
            x: sf.midX - w / 2,
            y: sf.maxY - state.notchHeight - h,
            width: w,
            height: h
        )
        return rect.contains(loc)
    }

    private func pointerInIsland(paddingX: CGFloat, paddingBottom: CGFloat) -> Bool {
        pointerInHardwareNotch() || pointerInBody(paddingX: paddingX, paddingBottom: paddingBottom)
    }

    private func pointerInTriggerZone() -> Bool {
        pointerInHardwareNotch() || pointerInBody(paddingX: 2, paddingBottom: 2)
    }

    private func evaluatePointer() {
        let overInteractiveSurface = pointerInIsland(paddingX: 2, paddingBottom: 4)
        if panel?.ignoresMouseEvents == overInteractiveSurface {
            panel?.ignoresMouseEvents = !overInteractiveSurface
        }

        if !state.isExpanded {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil

            if !state.isShowingTallCard && pointerInTriggerZone() {
                if expandWorkItem == nil {
                    let item = DispatchWorkItem { [weak self] in
                        Task { @MainActor in
                            guard let self = self else { return }
                            self.expandWorkItem = nil
                            if !self.state.isExpanded && !self.state.isShowingTallCard && self.pointerInTriggerZone() {
                                self.state.setExpanded(true)
                            }
                        }
                    }
                    expandWorkItem = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: item)
                }
            } else {
                expandWorkItem?.cancel()
                expandWorkItem = nil
            }
        } else {
            expandWorkItem?.cancel()
            expandWorkItem = nil

            let keepOpen = state.isMenuOpenHold || pointerInIsland(paddingX: 22, paddingBottom: 22)
            if keepOpen {
                collapseWorkItem?.cancel()
                collapseWorkItem = nil
            } else if collapseWorkItem == nil {
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        guard let self = self else { return }
                        self.collapseWorkItem = nil
                        if !self.state.isMenuOpenHold && !self.pointerInIsland(paddingX: 18, paddingBottom: 18) {
                            self.state.setExpanded(false)
                        }
                    }
                }
                collapseWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: item)
            }
        }
    }

    @objc private func selectLanguageMenuItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let lang = AppLanguage(rawValue: raw) {
            state.setLanguage(lang)
        }
    }

    @objc private func toggleIsland() {
        let next = !state.isExpanded
        state.isMenuOpenHold = next
        state.setExpanded(next)
    }

    @objc private func toggleLyrics() {
        state.selectTab(.music)
        if !state.isExpanded {
            state.isMenuOpenHold = true
            state.setExpanded(true)
            if !state.showLyricsDrawer { state.toggleLyricsDrawer() }
        } else {
            state.toggleLyricsDrawer()
        }
    }

    @objc private func sendRealNotif() {
        state.isMenuOpenHold = false; state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.state.triggerRealSystemNotification() }
    }

    @objc private func testSongToast() {
        state.isMenuOpenHold = false; state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { self.state.triggerSongChangeDemo() }
    }

    @objc private func testAirPods() {
        state.isMenuOpenHold = false; state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.state.triggerAirPodsDemo() }
    }

    @objc private func testCharging() {
        state.isMenuOpenHold = false; state.setExpanded(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.state.triggerPowerDemo() }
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
        // Never terminate if a child helper pipe closes unexpectedly
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
