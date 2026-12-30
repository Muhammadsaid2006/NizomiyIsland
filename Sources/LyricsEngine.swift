import Foundation

// 4-Source Synced Lyrics Engine:
// 1. LRCLIB (lrclib.net)
// 2. Musixmatch (apic-desktop.musixmatch.com)
// 3. NetEase Cloud Music (music.163.com)
// 4. Kugou Music (lyrics.kugou.com)
// + Smart YouTube / Yandex / Browser Title Cleaner + Deezer Track Normalization + Disk Cache

actor LyricsEngine {
    static let shared = LyricsEngine()

    private let session: URLSession
    private var memoryCache: [String: LyricsBundle] = [:]
    private var musixmatchToken: String?
    private var musixmatchTokenDate: Date?
    private let cacheDir: URL

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 7.0
        cfg.timeoutIntervalForResource = 12.0
        cfg.httpAdditionalHeaders = [
            "User-Agent": "NizomiyIsland/2.0 (https://github.com/Muhammadsaid2006/NizomiyIsland)"
        ]
        self.session = URLSession(configuration: cfg)

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.cacheDir = caches.appendingPathComponent("uz.nizomiy.island/lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    // MARK: - Public API

    func fetchLyrics(for track: TrackInfo) async -> LyricsBundle? {
        guard track.isAvailable else { return nil }
        let key = track.trackKey

        if let cached = memoryCache[key] {
            return cached.isEmpty ? nil : cached
        }
        if let disk = loadFromDisk(key: key) {
            memoryCache[key] = disk
            return disk.isEmpty ? nil : disk
        }

        // Step 0: Clean raw YouTube/browser titles (e.g. "Artist - Song (Official Video) [4K]")
        var (cleanTitle, cleanArtist) = cleanTrackMetadata(rawTitle: track.title, rawArtist: track.artist)

        // Optional Deezer normalization when artist looks like a YouTube channel or is empty
        if cleanArtist.isEmpty || cleanArtist.lowercased().contains("vevo") || cleanArtist.lowercased().contains("topic") || cleanArtist.lowercased().contains("official") {
            if let dz = await lookupDeezer(query: "\(cleanArtist) \(cleanTitle)") {
                cleanTitle = dz.title
                cleanArtist = dz.artist
            }
        }

        // Try all 4 major databases in priority order, preferring synced LRC over plain text
        var bestPlain: LyricsBundle? = nil

        // 1. LRCLIB
        if let res = await fetchFromLRCLIB(title: cleanTitle, artist: cleanArtist, album: track.album, duration: track.duration) {
            if res.isSynced {
                return storeAndReturn(res, key: key)
            }
            if bestPlain == nil { bestPlain = res }
        }

        // 2. Musixmatch
        if let res = await fetchFromMusixmatch(title: cleanTitle, artist: cleanArtist, duration: track.duration) {
            if res.isSynced {
                return storeAndReturn(res, key: key)
            }
            if bestPlain == nil { bestPlain = res }
        }

        // 3. NetEase Cloud Music
        if let res = await fetchFromNetEase(title: cleanTitle, artist: cleanArtist) {
            if res.isSynced {
                return storeAndReturn(res, key: key)
            }
            if bestPlain == nil { bestPlain = res }
        }

        // 4. Kugou Music
        if let res = await fetchFromKugou(title: cleanTitle, artist: cleanArtist, duration: track.duration) {
            if res.isSynced {
                return storeAndReturn(res, key: key)
            }
            if bestPlain == nil { bestPlain = res }
        }

        // Fallback: if cleaned metadata didn't hit a synced result, try Deezer-normalized pair once
        if let dz = await lookupDeezer(query: "\(cleanArtist) \(cleanTitle)"),
           (dz.title.lowercased() != cleanTitle.lowercased() || dz.artist.lowercased() != cleanArtist.lowercased()) {
            if let res = await fetchFromLRCLIB(title: dz.title, artist: dz.artist, album: "", duration: track.duration), res.isSynced {
                return storeAndReturn(res, key: key)
            }
            if let res = await fetchFromNetEase(title: dz.title, artist: dz.artist), res.isSynced {
                return storeAndReturn(res, key: key)
            }
        }

        if let plain = bestPlain {
            return storeAndReturn(plain, key: key)
        }

        return nil
    }

    private func storeAndReturn(_ bundle: LyricsBundle, key: String) -> LyricsBundle {
        memoryCache[key] = bundle
        saveToDisk(bundle, key: key)
        return bundle
    }

    // MARK: - Title / Artist Cleaner (handles YouTube, Yandex Music, Spotify)

    private func cleanTrackMetadata(rawTitle: String, rawArtist: String) -> (String, String) {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common YouTube suffixes
        let ytSuffixes = [" - YouTube", " | YouTube Music", " - YouTube Music", " — Яндекс Музыка"]
        for s in ytSuffixes {
            if title.hasSuffix(s) {
                title = String(title.dropLast(s.count))
            }
        }

        // Strip channel suffixes from artist
        let artistJunk = [" - Topic", "VEVO", " Official", " Music"]
        for j in artistJunk {
            if artist.hasSuffix(j) && artist.count > j.count + 2 {
                artist = String(artist.dropLast(j.count))
            }
        }

        // If title contains "Artist - Track" and artist is missing or generic (Chrome / YouTube)
        let separators = [" - ", " — ", " – ", " | "]
        if artist.isEmpty || artist.lowercased().contains("youtube") || artist.lowercased().contains("chrome") || artist.lowercased().contains("music") {
            for sep in separators {
                let parts = title.components(separatedBy: sep)
                if parts.count >= 2 {
                    let left = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    let right = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !left.isEmpty && !right.isEmpty {
                        artist = left
                        title = right
                        break
                    }
                }
            }
        }

        // Remove bracketed junk like (Official Music Video), [4K], (Lyrics), (Audio), (feat. ...)
        let patterns = [
            "\\((?i:official|music video|lyric|lyrics|audio|video|hd|4k|hq|mv|visualizer|live|explicit|clean|prod\\.?|feat\\.?|ft\\.?)[^)]*\\)",
            "\\[(?i:official|music video|lyric|lyrics|audio|video|hd|4k|hq|mv|visualizer|live|explicit|clean|prod\\.?|feat\\.?|ft\\.?)[^\\]]*\\]",
            "(?i)\\b(ft\\.|feat\\.)\\s+[^-–—(|\\[]+"
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p) {
                let range = NSRange(title.startIndex..<title.endIndex, in: title)
                title = regex.stringByReplacingMatches(in: title, range: range, withTemplate: "")
            }
        }

        title = title.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|")))
        artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)

        return (title.isEmpty ? rawTitle : title, artist)
    }

    // MARK: - 0. Deezer Normalization

    private func lookupDeezer(query: String) async -> (title: String, artist: String)? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty,
              let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.deezer.com/search?q=\(encoded)&limit=1") else { return nil }

        guard let (data, _) = try? await session.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]],
              let first = list.first,
              let t = first["title_short"] as? String ?? first["title"] as? String,
              let artistObj = first["artist"] as? [String: Any],
              let a = artistObj["name"] as? String else { return nil }
        return (t, a)
    }

    // MARK: - 1. LRCLIB

    private func fetchFromLRCLIB(title: String, artist: String, album: String, duration: Double) async -> LyricsBundle? {
        // Exact get first when artist is present
        if !artist.isEmpty {
            var comps = URLComponents(string: "https://lrclib.net/api/get")
            var items = [
                URLQueryItem(name: "track_name", value: title),
                URLQueryItem(name: "artist_name", value: artist)
            ]
            if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
            if duration > 10 { items.append(URLQueryItem(name: "duration", value: String(Int(round(duration))))) }
            comps?.queryItems = items

            if let url = comps?.url,
               let (data, resp) = try? await session.data(from: url),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let bundle = parseLRCLIBItem(obj) {
                return bundle
            }
        }

        // Broad search fallback
        var comps = URLComponents(string: "https://lrclib.net/api/search")
        let q = artist.isEmpty ? title : "\(artist) \(title)"
        comps?.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = comps?.url,
              let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }

        // Prefer synced track closest in duration
        let sorted = list.sorted { a, b in
            let aSync = (a["syncedLyrics"] as? String)?.isEmpty == false
            let bSync = (b["syncedLyrics"] as? String)?.isEmpty == false
            if aSync != bSync { return aSync }
            if duration > 10 {
                let da = abs(((a["duration"] as? Double) ?? 0) - duration)
                let db = abs(((b["duration"] as? Double) ?? 0) - duration)
                return da < db
            }
            return false
        }

        for item in sorted {
            if let bundle = parseLRCLIBItem(item) {
                return bundle
            }
        }
        return nil
    }

    private func parseLRCLIBItem(_ obj: [String: Any]) -> LyricsBundle? {
        let mTitle = (obj["trackName"] as? String) ?? ""
        let mArtist = (obj["artistName"] as? String) ?? ""
        if let synced = obj["syncedLyrics"] as? String, !synced.isEmpty {
            let lines = Self.parseLRC(synced)
            if !lines.isEmpty {
                return LyricsBundle(lines: lines, isSynced: true, source: .lrclib, matchedTitle: mTitle, matchedArtist: mArtist)
            }
        }
        if let plain = obj["plainLyrics"] as? String, !plain.isEmpty {
            let lines = Self.parsePlain(plain)
            if !lines.isEmpty {
                return LyricsBundle(lines: lines, isSynced: false, source: .lrclib, matchedTitle: mTitle, matchedArtist: mArtist)
            }
        }
        return nil
    }

    // MARK: - 2. Musixmatch

    private func getMusixmatchToken() async -> String? {
        if let token = musixmatchToken, let dt = musixmatchTokenDate, Date().timeIntervalSince(dt) < 600 {
            return token
        }
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: "https://apic-desktop.musixmatch.com/ws/1.1/token.get?app_id=web-desktop-app-v1.0&t=\(ts)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("x-mxm-user-id=", forHTTPHeaderField: "Cookie")
        req.setValue("musixmatch.com", forHTTPHeaderField: "Authority")

        guard let (data, _) = try? await session.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              let body = msg["body"] as? [String: Any],
              let token = body["user_token"] as? String,
              !token.isEmpty,
              !token.contains("UpgradeOnly") else { return nil }

        musixmatchToken = token
        musixmatchTokenDate = Date()
        return token
    }

    private func fetchFromMusixmatch(title: String, artist: String, duration: Double) async -> LyricsBundle? {
        guard let token = await getMusixmatchToken() else { return nil }

        var comps = URLComponents(string: "https://apic-desktop.musixmatch.com/ws/1.1/macro.subtitles.get")
        var items = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "namespace", value: "lyrics_richsynched"),
            URLQueryItem(name: "subtitle_format", value: "lrc"),
            URLQueryItem(name: "app_id", value: "web-desktop-app-v1.0"),
            URLQueryItem(name: "usertoken", value: token),
            URLQueryItem(name: "q_track", value: title)
        ]
        if !artist.isEmpty { items.append(URLQueryItem(name: "q_artist", value: artist)) }
        if duration > 10 { items.append(URLQueryItem(name: "f_subtitle_length", value: String(Int(round(duration))))) }
        comps?.queryItems = items

        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("x-mxm-user-id=", forHTTPHeaderField: "Cookie")

        guard let (data, _) = try? await session.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              let body = msg["body"] as? [String: Any],
              let calls = body["macro_calls"] as? [String: Any] else { return nil }

        // Check synced subtitles first
        if let subCall = calls["track.subtitles.get"] as? [String: Any],
           let subMsg = subCall["message"] as? [String: Any],
           let subBody = subMsg["body"] as? [String: Any],
           let subList = subBody["subtitle_list"] as? [[String: Any]],
           let first = subList.first,
           let sub = first["subtitle"] as? [String: Any],
           let lrc = sub["subtitle_body"] as? String, !lrc.isEmpty {
            let lines = Self.parseLRC(lrc)
            if !lines.isEmpty {
                return LyricsBundle(lines: lines, isSynced: true, source: .musixmatch, matchedTitle: title, matchedArtist: artist)
            }
        }

        // Plain lyrics fallback
        if let lyrCall = calls["track.lyrics.get"] as? [String: Any],
           let lyrMsg = lyrCall["message"] as? [String: Any],
           let lyrBody = lyrMsg["body"] as? [String: Any],
           let lyr = lyrBody["lyrics"] as? [String: Any],
           let plain = lyr["lyrics_body"] as? String, !plain.isEmpty {
            let cleaned = plain.components(separatedBy: "*******").first ?? plain
            let lines = Self.parsePlain(cleaned)
            if !lines.isEmpty {
                return LyricsBundle(lines: lines, isSynced: false, source: .musixmatch, matchedTitle: title, matchedArtist: artist)
            }
        }
        return nil
    }

    // MARK: - 3. NetEase Cloud Music (music.163.com)

    private func fetchFromNetEase(title: String, artist: String) async -> LyricsBundle? {
        let query = artist.isEmpty ? title : "\(artist) \(title)"
        var comps = URLComponents(string: "https://music.163.com/api/search/get")
        comps?.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "5")
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        guard let (data, _) = try? await session.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = obj["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else { return nil }

        for song in songs.prefix(3) {
            guard let songId = song["id"] as? Int else { continue }
            let mTitle = (song["name"] as? String) ?? title
            let mArtist = ((song["artists"] as? [[String: Any]])?.first?["name"] as? String) ?? artist

            guard let lyrURL = URL(string: "https://music.163.com/api/song/lyric?id=\(songId)&lv=1&kv=1&tv=-1") else { continue }
            var lyrReq = URLRequest(url: lyrURL)
            lyrReq.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

            guard let (lData, _) = try? await session.data(for: lyrReq),
                  let lObj = try? JSONSerialization.jsonObject(with: lData) as? [String: Any],
                  let lrcObj = lObj["lrc"] as? [String: Any],
                  let rawLrc = lrcObj["lyric"] as? String, !rawLrc.isEmpty else { continue }

            let lines = Self.parseLRC(rawLrc)
            if !lines.isEmpty {
                return LyricsBundle(lines: lines, isSynced: true, source: .netease, matchedTitle: mTitle, matchedArtist: mArtist)
            }
        }
        return nil
    }

    // MARK: - 4. Kugou Music (lyrics.kugou.com)

    private func fetchFromKugou(title: String, artist: String, duration: Double) async -> LyricsBundle? {
        let keyword = artist.isEmpty ? title : "\(artist) - \(title)"
        var comps = URLComponents(string: "https://lyrics.kugou.com/search")
        var items = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: keyword)
        ]
        if duration > 10 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration * 1000))))
        }
        comps?.queryItems = items

        guard let searchURL = comps?.url,
              let (data, _) = try? await session.data(from: searchURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = obj["candidates"] as? [[String: Any]],
              let best = candidates.first,
              let cid = best["id"] as? String,
              let accessKey = best["accesskey"] as? String else { return nil }

        var dlComps = URLComponents(string: "https://lyrics.kugou.com/download")
        dlComps?.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "id", value: cid),
            URLQueryItem(name: "accesskey", value: accessKey),
            URLQueryItem(name: "fmt", value: "lrc"),
            URLQueryItem(name: "charset", value: "utf8")
        ]

        guard let dlURL = dlComps?.url,
              let (dlData, _) = try? await session.data(from: dlURL),
              let dlObj = try? JSONSerialization.jsonObject(with: dlData) as? [String: Any],
              let b64 = dlObj["content"] as? String,
              let decodedData = Data(base64Encoded: b64),
              let rawLrc = String(data: decodedData, encoding: .utf8) else { return nil }

        let lines = Self.parseLRC(rawLrc)
        guard !lines.isEmpty else { return nil }
        return LyricsBundle(lines: lines, isSynced: true, source: .kugou, matchedTitle: title, matchedArtist: artist)
    }

    // MARK: - LRC & Plain Parsers

    static func parseLRC(_ raw: String) -> [LyricLine] {
        guard let regex = try? NSRegularExpression(pattern: "\\[(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?\\]") else {
            return []
        }

        var entries: [(Double, String)] = []
        let rawLines = raw.components(separatedBy: .newlines)

        for line in rawLines {
            let ns = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last!.range.location + matches.last!.range.length
            var text = ns.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            // Strip inline word timestamps like <00:12.34>
            if text.contains("<") {
                text = text.replacingOccurrences(of: "<\\d{1,3}:\\d{2}(?:[.:]\\d{1,3})?>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // Skip metadata headers / empty credit markers
            if text.isEmpty { continue }

            for m in matches {
                let minStr = ns.substring(with: m.range(at: 1))
                let secStr = ns.substring(with: m.range(at: 2))
                var frac: Double = 0
                if m.range(at: 3).location != NSNotFound {
                    let fStr = ns.substring(with: m.range(at: 3))
                    if let fVal = Double(fStr) {
                        frac = fStr.count == 3 ? fVal / 1000.0 : (fStr.count == 2 ? fVal / 100.0 : fVal / 10.0)
                    }
                }
                if let mins = Double(minStr), let secs = Double(secStr) {
                    entries.append((mins * 60.0 + secs + frac, text))
                }
            }
        }

        entries.sort { $0.0 < $1.0 }
        return entries.enumerated().map { idx, pair in
            LyricLine(id: idx, time: pair.0, text: pair.1)
        }
    }

    static func parsePlain(_ raw: String) -> [LyricLine] {
        let filtered = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return filtered.enumerated().map { idx, text in
            LyricLine(id: idx, time: -1, text: text)
        }
    }

    // MARK: - Lightweight Disk Cache

    private func diskFile(for key: String) -> URL {
        let safe = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .prefix(80)
        return cacheDir.appendingPathComponent("\(safe).json")
    }

    private func saveToDisk(_ bundle: LyricsBundle, key: String) {
        let dict: [String: Any] = [
            "isSynced": bundle.isSynced,
            "source": bundle.source.rawValue,
            "matchedTitle": bundle.matchedTitle,
            "matchedArtist": bundle.matchedArtist,
            "lines": bundle.lines.map { ["t": $0.time, "s": $0.text] }
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict) {
            try? data.write(to: diskFile(for: key))
        }
    }

    private func loadFromDisk(key: String) -> LyricsBundle? {
        let url = diskFile(for: key)
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = dict["lines"] as? [[String: Any]] else { return nil }

        let lines: [LyricLine] = arr.enumerated().compactMap { idx, item in
            guard let s = item["s"] as? String else { return nil }
            let t = (item["t"] as? Double) ?? -1
            return LyricLine(id: idx, time: t, text: s)
        }
        guard !lines.isEmpty else { return nil }
        let src = LyricsSource(rawValue: (dict["source"] as? String) ?? "") ?? .lrclib
        return LyricsBundle(
            lines: lines,
            isSynced: (dict["isSynced"] as? Bool) ?? false,
            source: src,
            matchedTitle: (dict["matchedTitle"] as? String) ?? "",
            matchedArtist: (dict["matchedArtist"] as? String) ?? ""
        )
    }
}
