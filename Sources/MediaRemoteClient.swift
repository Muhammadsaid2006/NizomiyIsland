import AppKit
import Foundation

// Spawns Apple's /usr/bin/perl with our libNizomiyMediaBridge.dylib to receive
// universal Now Playing metadata, album artwork, playback state, and send transport commands
// for ANY macOS app (Yandex Music, Google Chrome / YouTube, Spotify, Apple Music, Safari, VLC, etc.).

final class MediaRemoteClient: @unchecked Sendable {
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private let queue = DispatchQueue(label: "uz.nizomiy.mediaclient")
    private var buffer = Data()
    private var shouldRun = false

    private let onUpdate: @Sendable (TrackInfo, NSImage?, Bool) -> Void

    init(onUpdate: @escaping @Sendable (TrackInfo, NSImage?, Bool) -> Void) {
        self.onUpdate = onUpdate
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

    func sendCommand(_ command: String) {
        queue.async { [weak self] in
            guard let fh = self?.stdinPipe?.fileHandleForWriting else { return }
            if let data = "\(command)\n".data(using: .utf8) {
                try? fh.write(contentsOf: data)
            }
        }
    }

    private func terminateProcess() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe?.fileHandleForWriting.close()
        if let p = process, p.isRunning {
            p.terminate()
        }
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        buffer.removeAll()
    }

    private func launchProcess() {
        terminateProcess()
        guard shouldRun else { return }

        guard let resURL = Bundle.main.resourceURL else { return }
        let scriptPath = resURL.appendingPathComponent("media_bridge.pl").path
        let dylibPath = resURL.appendingPathComponent("libNizomiyMediaBridge.dylib").path

        guard FileManager.default.fileExists(atPath: scriptPath),
              FileManager.default.fileExists(atPath: dylibPath) else {
            NSLog("NizomiyIsland: Missing media bridge resources at %@", resURL.path)
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = [scriptPath, dylibPath]

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        self.process = proc
        self.stdinPipe = inPipe
        self.stdoutPipe = outPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            self?.queue.async {
                self?.consume(chunk)
            }
        }

        proc.terminationHandler = { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 2.0) {
                guard let self = self, self.shouldRun else { return }
                self.launchProcess()
            }
        }

        do {
            try proc.run()
        } catch {
            NSLog("NizomiyIsland: Failed to start media bridge: %@", error.localizedDescription)
        }
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        let newline = UInt8(ascii: "\n")
        while let idx = buffer.firstIndex(of: newline) {
            let lineData = buffer.subdata(in: buffer.startIndex..<idx)
            buffer.removeSubrange(buffer.startIndex...idx)
            if !lineData.isEmpty {
                parseLine(lineData)
            }
        }
    }

    private func parseLine(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        var info = TrackInfo()
        info.title = (obj["title"] as? String) ?? ""
        info.artist = (obj["artist"] as? String) ?? ""
        info.album = (obj["album"] as? String) ?? ""
        info.duration = (obj["duration"] as? Double) ?? 0
        info.elapsedTime = (obj["elapsedTime"] as? Double) ?? 0
        info.playbackRate = (obj["playbackRate"] as? Double) ?? 0
        info.timestamp = (obj["timestamp"] as? Double) ?? Date().timeIntervalSince1970
        info.isPlaying = (obj["isPlaying"] as? Bool) ?? false
        info.appName = (obj["appName"] as? String) ?? ""
        info.bundleId = (obj["bundleId"] as? String) ?? ""
        info.artworkHash = (obj["artworkHash"] as? String) ?? ""

        var decodedArt: NSImage? = nil
        let cleared = (obj["artworkCleared"] as? Bool) ?? false
        if let b64 = obj["artworkBase64"] as? String,
           let imgData = Data(base64Encoded: b64) {
            decodedArt = NSImage(data: imgData)
        }

        onUpdate(info, decodedArt, cleared)
    }
}
