import AppKit
import Foundation

// ULTRA-LIGHTWEIGHT FILE SHELF (AIRDROP) + CLIPBOARD HISTORY ENGINE (~0% IDLE CPU)
// - Shelf persists dropped file paths in UserDefaults, supports drag-in, drag-out, Quick Open,
//   Reveal in Finder, and 1-click native macOS AirDrop sharing.
// - Clipboard watcher checks NSPasteboard.general.changeCount (a single integer read) every 0.7s,
//   keeping the last 20 copied text entries with smart deduplication and pin support.

@MainActor
final class ShelfClipboardEngine {
    private let shelfKey = "nizomiy.shelf.paths.v1"
    private let maxShelfFiles = 12
    private let maxClipboardItems = 20

    private var pasteboardTimer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var suppressNextClipboardCapture: Bool = false

    var onShelfChanged: (([ShelfFileItem]) -> Void)?
    var onClipboardChanged: (([ClipboardHistoryItem]) -> Void)?

    private(set) var shelfFiles: [ShelfFileItem] = []
    private(set) var clipboardItems: [ClipboardHistoryItem] = []
    private var fileIconCache: [String: NSImage] = [:]

    func start() {
        loadShelf()
        lastChangeCount = NSPasteboard.general.changeCount
        // Seed initial clipboard text if present
        if let initial = readPlainTextFromPasteboard(), !initial.isEmpty {
            clipboardItems = [ClipboardHistoryItem(text: initial)]
            onClipboardChanged?(clipboardItems)
        }

        pasteboardTimer?.invalidate()
        pasteboardTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollPasteboard() }
        }
    }

    func stop() {
        pasteboardTimer?.invalidate()
        pasteboardTimer = nil
    }

    // MARK: - File Shelf

    private func loadShelf() {
        let saved = UserDefaults.standard.stringArray(forKey: shelfKey) ?? []
        let valid = saved.filter { FileManager.default.fileExists(atPath: $0) }
        shelfFiles = valid.map { ShelfFileItem(path: $0) }
        if valid.count != saved.count { persistShelf() }
        onShelfChanged?(shelfFiles)
    }

    private func persistShelf() {
        UserDefaults.standard.set(shelfFiles.map { $0.path }, forKey: shelfKey)
    }

    func addFiles(_ urls: [URL]) {
        var changed = false
        for url in urls {
            guard url.isFileURL else { continue }
            let path = url.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path) else { continue }
            if let existingIdx = shelfFiles.firstIndex(where: { $0.path == path }) {
                let item = shelfFiles.remove(at: existingIdx)
                shelfFiles.insert(item, at: 0)
            } else {
                shelfFiles.insert(ShelfFileItem(path: path), at: 0)
            }
            changed = true
        }
        if shelfFiles.count > maxShelfFiles {
            shelfFiles = Array(shelfFiles.prefix(maxShelfFiles))
        }
        if changed {
            persistShelf()
            onShelfChanged?(shelfFiles)
        }
    }

    func removeShelfFile(_ item: ShelfFileItem) {
        shelfFiles.removeAll { $0.id == item.id }
        fileIconCache.removeValue(forKey: item.path)
        persistShelf()
        onShelfChanged?(shelfFiles)
    }

    func clearShelf() {
        shelfFiles.removeAll()
        fileIconCache.removeAll()
        persistShelf()
        onShelfChanged?(shelfFiles)
    }

    func icon(for item: ShelfFileItem) -> NSImage {
        if let cached = fileIconCache[item.path] { return cached }
        let img = NSWorkspace.shared.icon(forFile: item.path)
        fileIconCache[item.path] = img
        return img
    }

    func openShelfFile(_ item: ShelfFileItem) {
        NSWorkspace.shared.open(item.url)
    }

    func revealShelfFile(_ item: ShelfFileItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func airDropShelfFiles(_ items: [ShelfFileItem]) {
        let urls = items.map { $0.url }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
        } else {
            // Fallback: reveal in Finder if AirDrop isn't currently available
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    func promptAddFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            addFiles(panel.urls)
        }
    }

    // MARK: - Clipboard History

    private func pollPasteboard() {
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        if suppressNextClipboardCapture {
            suppressNextClipboardCapture = false
            return
        }

        // Ignore transient/concealed password-manager pasteboard items (standard nspasteboard.org markers)
        let types = pb.types ?? []
        let concealedMarkers = [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType"
        ]
        if types.contains(where: { concealedMarkers.contains($0.rawValue) }) {
            return
        }

        guard let text = readPlainTextFromPasteboard() else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, text.count <= 12_000 else { return }

        if let idx = clipboardItems.firstIndex(where: { $0.text == text }) {
            let existing = clipboardItems.remove(at: idx)
            clipboardItems.insert(ClipboardHistoryItem(id: existing.id, text: text, copiedAt: Date(), isPinned: existing.isPinned), at: 0)
        } else {
            clipboardItems.insert(ClipboardHistoryItem(text: text), at: 0)
        }

        sortAndTrimClipboard()
        onClipboardChanged?(clipboardItems)
    }

    private func readPlainTextFromPasteboard() -> String? {
        NSPasteboard.general.string(forType: .string)
    }

    private func sortAndTrimClipboard() {
        let pinned = clipboardItems.filter { $0.isPinned }
        let unpinned = clipboardItems.filter { !$0.isPinned }
        let keepUnpinned = Array(unpinned.prefix(max(0, maxClipboardItems - pinned.count)))
        clipboardItems = pinned + keepUnpinned
    }

    func copyClipboardItem(_ item: ClipboardHistoryItem) {
        suppressNextClipboardCapture = true
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.text, forType: .string)
        lastChangeCount = pb.changeCount

        // Move copied item to top of its group
        if let idx = clipboardItems.firstIndex(where: { $0.id == item.id }) {
            let entry = clipboardItems.remove(at: idx)
            clipboardItems.insert(ClipboardHistoryItem(id: entry.id, text: entry.text, copiedAt: Date(), isPinned: entry.isPinned), at: 0)
            sortAndTrimClipboard()
            onClipboardChanged?(clipboardItems)
        }
    }

    func togglePinClipboardItem(_ item: ClipboardHistoryItem) {
        guard let idx = clipboardItems.firstIndex(where: { $0.id == item.id }) else { return }
        clipboardItems[idx].isPinned.toggle()
        sortAndTrimClipboard()
        onClipboardChanged?(clipboardItems)
    }

    func deleteClipboardItem(_ item: ClipboardHistoryItem) {
        clipboardItems.removeAll { $0.id == item.id }
        onClipboardChanged?(clipboardItems)
    }

    func clearClipboard() {
        clipboardItems.removeAll { !$0.isPinned }
        onClipboardChanged?(clipboardItems)
    }
}
