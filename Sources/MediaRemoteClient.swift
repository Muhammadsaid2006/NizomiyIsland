import AppKit
import Foundation

struct MediaSnapshotBatch: @unchecked Sendable {
    var primaryBundleId: String
    var players: [TrackInfo]
    var updatedArtworks: [String: NSImage]
    var clearedArtworkBundles: Set<String>
}

// Manages Apple's /usr/bin/perl + libNizomiyMediaBridge.dylib to receive multi-player
// Now Playing metadata, per-app playback states, album art, and targeted transport commands.

final class MediaRemoteClient: @unchecked Sendable {
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private let queue = DispatchQueue(label: "uz.nizomiy.mediaclient")
    private var buffer = Data()
    private var shouldRun = false

    private let onBatch: @Sendable (MediaSnapshotBatch) -> Void

    init(onBatch: @escaping @Sendable (MediaSnapshotBatch) -> Void) {
        self.onBatch = onBatch
    }

    func start() {
        queue.async { [weak self] in
            self?.shouldRun = true
            self?.launchProcess()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.shouldRun = false
            self?.terminateProcess()
        }
    }

    func sendCommand(_ command: String, targetBundleId: String? = nil) {
        queue.async { [weak self] in
            guard let self = self,
                  let proc = self.process, proc.isRunning,
                  let fh = self.stdinPipe?.fileHandleForWriting else { return }
            let wire: String
            if let bid = targetBundleId, !bid.isEmpty {
                wire = "target:\(bid):\(command)\n"
            } else {
                wire = "\(command)\n"
            }
            if let data = wire.data(using: .utf8) {
                try? fh.write(contentsOf: data)
            }
        }
    }

    private func terminateProcess() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe?.fileHandleForWriting.close()
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        buffer.removeAll()
    }

    private func launchProcess() {
        terminateProcess()
        guard shouldRun, let resURL = Bundle.main.resourceURL else { return }
        let scriptPath = resURL.appendingPathComponent("media_bridge.pl").path
        let dylibPath = resURL.appendingPathComponent("libNizomiyMediaBridge.dylib").path
        guard FileManager.default.fileExists(atPath: scriptPath),
              FileManager.default.fileExists(atPath: dylibPath) else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = [scriptPath, dylibPath]

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        self.process = proc
        self.stdinPipe = inPipe
        self.stdoutPipe = outPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            self?.queue.async { self?.consume(chunk) }
        }

        proc.terminationHandler = { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 2.0) {
                guard let self = self, self.shouldRun else { return }
                self.launchProcess()
            }
        }

        try? proc.run()
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        let nl = UInt8(ascii: "\n")
        while let idx = buffer.firstIndex(of: nl) {
            let lineData = buffer.subdata(in: buffer.startIndex..<idx)
            buffer.removeSubrange(buffer.startIndex...idx)
            if !lineData.isEmpty { parseLine(lineData) }
        }
    }

    private func parseLine(_ data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["players"] as? [[String: Any]] else { return }

        let primaryBid = (root["primaryBundleId"] as? String) ?? ""
        var players: [TrackInfo] = []
        var artworks: [String: NSImage] = [:]
        var cleared: Set<String> = []

        for obj in arr {
            var info = TrackInfo()
            info.bundleId = (obj["bundleId"] as? String) ?? ""
            info.appName = ((obj["appName"] as? String) ?? "").replacingOccurrences(of: "\u{00A0}", with: " ")
            info.title = (obj["title"] as? String) ?? ""
            info.artist = (obj["artist"] as? String) ?? ""
            info.album = (obj["album"] as? String) ?? ""
            info.duration = (obj["duration"] as? Double) ?? 0
            info.elapsedTime = (obj["elapsedTime"] as? Double) ?? 0
            info.playbackRate = (obj["playbackRate"] as? Double) ?? 0
            info.timestamp = (obj["timestamp"] as? Double) ?? Date().timeIntervalSince1970
            info.isPlaying = (obj["isPlaying"] as? Bool) ?? false
            info.artworkHash = (obj["artworkHash"] as? String) ?? ""

            let key = info.bundleId.isEmpty ? "default" : info.bundleId
            if let b64 = obj["artworkBase64"] as? String,
               let imgData = Data(base64Encoded: b64),
               let img = NSImage(data: imgData) {
                artworks[key] = img
            } else if (obj["artworkCleared"] as? Bool) == true {
                cleared.insert(key)
            }

            if info.isAvailable {
                players.append(info)
            }
        }

        onBatch(MediaSnapshotBatch(
            primaryBundleId: primaryBid,
            players: players,
            updatedArtworks: artworks,
            clearedArtworkBundles: cleared
        ))
    }
}
