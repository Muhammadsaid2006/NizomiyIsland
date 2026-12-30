import Foundation

// 4-Source Synced Lyrics Engine (v3.1):
// 1. LRCLIB (lrclib.net)
// 2. NetEase Cloud Music (music.163.com)
// 3. Kugou Music (lyrics.kugou.com)
// 4. Musixmatch (apic-desktop.musixmatch.com — strictly validated against gibberish honeypots!)
// + Multi-variant YouTube / Dual-Language ("Latin | Cyrillic") cleaner + Deezer normalization + Relevance validation

actor LyricsEngine {
    static let shared = LyricsEngine()

    private let session: URLSession
    private var memoryCache: [String: LyricsBundle] = [:]
    private var musixmatchToken: String?
    private var musixmatchTokenDate: Date?
    private let cacheDir: URL

    struct SearchCandidate {
        let artist: String
        let title: String
    }

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 7.0
        cfg.timeoutIntervalForResource = 12.0
        cfg.httpAdditionalHeaders = [
            "User-Agent": "NizomiyIsland/3.1 (https://github.com/Muhammadsaid2006/NizomiyIsland)"
        ]
        self.session = URLSession(configuration: cfg)

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        // v2 cache folder automatically ignores any poisoned v2.0 cache entries
        self.cacheDir = caches.appendingPathComponent("uz.nizomiy.island/lyrics_v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    // MARK: - Public API

    func fetchLyrics(for track: TrackInfo, bypassCache: Bool = false) async -> LyricsBundle? {
        guard track.isAvailable else { return nil }
        let key = track.trackKey

        if !bypassCache {
            if let cached = memoryCache[key] {
                return cached.isEmpty ? nil : cached
            }
            if let disk = loadFromDisk(key: key) {
                if Self.isValidLyrics(disk) {
                    memoryCache[key] = disk
                    return disk.isEmpty ? nil : disk
                }
            }
        }

        // Skip obvious non-music browser videos (reviews, gaming benchmarks, streams, tutorials)
        if Self.looksLikeNonMusicVideo(title: track.title, appName: track.appName) {
            return nil
        }

        // Build ordered candidate pairs (handles "Rayhon - Orzuinga ishon | Райхон - Орзуинга ишон" + "RizaNovaUZ")
        var candidates = buildSearchCandidates(rawTitle: track.title, rawArtist: track.artist, appName: track.appName)

        // Try Deezer normalization on the primary candidate to get canonical artist/title if needed
        if let primary = candidates.first,
           let dz = await lookupDeezer(query: "\(primary.artist) \(primary.title)") {
            let dzCandidate = SearchCandidate(artist: dz.artist, title: dz.title)
            if Self.sharesRelevantToken(queryTitle: primary.title, queryArtist: primary.artist, foundTitle: dz.title, foundArtist: dz.artist) {
                candidates.insert(dzCandidate, at: 1)
            }
        }

        var bestPlain: LyricsBundle? = nil

        for cand in candidates.prefix(3) {
            // 1. LRCLIB (highest quality synced LRC, great international + Uzbek + Russian + English coverage)
            if let res = await fetchFromLRCLIB(title: cand.title, artist: cand.artist, album: track.album, duration: track.duration),
               Self.isValidLyrics(res) {
                if res.isSynced { return storeAndReturn(res, key: key) }
                if bestPlain == nil { bestPlain = res }
            }

            // 2. NetEase Cloud Music
            if let res = await fetchFromNetEase(title: cand.title, artist: cand.artist),
               Self.isValidLyrics(res) {
                if res.isSynced { return storeAndReturn(res, key: key) }
                if bestPlain == nil { bestPlain = res }
            }

            // 3. Kugou Music
            if let res = await fetchFromKugou(title: cand.title, artist: cand.artist, duration: track.duration),
               Self.isValidLyrics(res) {
                if res.isSynced { return storeAndReturn(res, key: key) }
                if bestPlain == nil { bestPlain = res }
            }

            // 4. Musixmatch (strictly verified against anti-bot gibberish honeypots)
            if let res = await fetchFromMusixmatch(title: cand.title, artist: cand.artist, duration: track.duration),
               Self.isValidLyrics(res) {
                if res.isSynced { return storeAndReturn(res, key: key) }
                if bestPlain == nil { bestPlain = res }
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

    // MARK: - Smart Multi-Variant Cleaner (YouTube, Dual-Language, Record Labels, Yandex, Spotify)

    private func buildSearchCandidates(rawTitle: String, rawArtist: String, appName: String) -> [SearchCandidate] {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip browser/app trailing suffixes
        for suffix in [" - YouTube", " | YouTube Music", " - YouTube Music", " — Яндекс Музыка", " - Яндекс Музыка"] {
            if title.hasSuffix(suffix) { title = String(title.dropLast(suffix.count)) }
        }
        for junk in [" - Topic", "VEVO", " Official", " Music"] {
            if artist.hasSuffix(junk) && artist.count > junk.count + 2 {
                artist = String(artist.dropLast(junk.count))
            }
        }

        var results: [SearchCandidate] = []
        var seen = Set<String>()
        func add(_ a: String, _ t: String) {
            let ca = sanitizeField(a)
            let ct = sanitizeTitle(t)
            guard !ct.isEmpty else { return }
            let k = "\(ca.lowercased())|\(ct.lowercased())"
            if !seen.contains(k) {
                seen.insert(k)
                results.append(SearchCandidate(artist: ca, title: ct))
            }
        }

        // Handle dual-language pipe titles like: "Rayhon - Orzuinga ishon | Райхон - Орзуинга ишон"
        let pipeSegments = title.components(separatedBy: " | ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for seg in pipeSegments {
            if let (left, right) = splitArtistAndSong(seg) {
                // In YouTube/Chrome (e.g. channel "RizaNovaUZ"), the left side of "Artist - Song" IS the real artist!
                add(left, right)
            } else {
                add(artist, seg)
            }
        }

        // Always include direct (rawArtist, cleaned primary segment) as fallback (e.g., Yandex Music / Spotify where artist is accurate)
        if let firstSeg = pipeSegments.first {
            add(artist, firstSeg)
        } else {
            add(artist, title)
        }

        return results
    }

    private func splitArtistAndSong(_ text: String) -> (String, String)? {
        for sep in [" - ", " — ", " – "] {
            let parts = text.components(separatedBy: sep)
            if parts.count >= 2 {
                let left = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty && left.count <= 60 {
                    return (left, right)
                }
            }
        }
        return nil
    }

    private func sanitizeField(_ raw: String) -> String {
        var s = raw
        // Strip parenthesized aliases like "Azizxo'ja (Azik)" -> "Azizxo'ja"
        if let r = try? NSRegularExpression(pattern: "\\s*\\([^)]*\\)") {
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: "")
        }
        return s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sanitizeTitle(_ raw: String) -> String {
        var title = raw
        let patterns = [
            "\\((?i:official|music video|lyric|lyrics|audio|video|hd|4k|hq|mv|visualizer|live|explicit|clean|prod\\.?|feat\\.?|ft\\.?|premyera|премьера|клип|премьера трека|премьера клипа|concert|version|remix|acoustic)[^)]*\\)",
            "\\[(?i:official|music video|lyric|lyrics|audio|video|hd|4k|hq|mv|visualizer|live|explicit|clean|prod\\.?|feat\\.?|ft\\.?|premyera|премьера|клип)[^\\]]*\\]",
            "(?i)\\b(ft\\.|feat\\.)\\s+[^-–—(|\\[]+"
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p) {
                title = regex.stringByReplacingMatches(in: title, range: NSRange(title.startIndex..<title.endIndex, in: title), withTemplate: "")
            }
        }
        title = title.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|")))
        return title
    }

    private static func looksLikeNonMusicVideo(title: String, appName: String) -> Bool {
        let app = appName.lowercased()
        let isBrowser = app.contains("chrome") || app.contains("safari") || app.contains("arc") || app.contains("brave") || app.contains("firefox")
        guard isBrowser else { return false }
        let lower = title.lowercased()
        let nonMusicHints = [
            "rtx ", "gtx ", "benchmark", "gameplay", "walkthrough", "review", "unboxing",
            "tier-list", "tir-list", "tutorial", "podcast", "stream", "прохождение",
            "обзор", "protsessor", "iphone ", "macbook ", "gta 5", "gta v"
        ]
        return nonMusicHints.contains(where: { lower.contains($0) })
    }

    // MARK: - Honeypot & Relevance Validation

    static func isValidLyrics(_ bundle: LyricsBundle) -> Bool {
        guard !bundle.lines.isEmpty else { return false }

        // 1. Detect Musixmatch anti-bot gibberish honeypot:
        //    It generates fake lines spaced at EXACT 4.000s intervals (12, 16, 20, 24, 28, ...)
        if bundle.isSynced && bundle.lines.count >= 8 {
            var exact4sCount = 0
            let checkCount = min(bundle.lines.count - 1, 20)
            for i in 0..<checkCount {
                let dt = bundle.lines[i + 1].time - bundle.lines[i].time
                if abs(dt - 4.0) < 0.01 {
                    exact4sCount += 1
                }
            }
            if Double(exact4sCount) / Double(checkCount) >= 0.70 {
                return false
            }
        }

        // 2. Reject known gibberish/blocked placeholder strings
        let joinedSample = bundle.lines.prefix(5).map(\.text).joined(separator: " ").lowercased()
        if joinedSample.contains("not authorized") || joinedSample.contains("restricted") || joinedSample.contains("wob gopini") {
            return false
        }
        return true
    }

    static func sharesRelevantToken(queryTitle: String, queryArtist: String, foundTitle: String, foundArtist: String) -> Bool {
        func tokens(_ s: String) -> Set<String> {
            let cleaned = s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            return Set(cleaned.filter { $0.count >= 2 })
        }
        let qt = tokens(queryTitle)
        let ft = tokens(foundTitle)
        if qt.isEmpty || ft.isEmpty { return true }
        if !qt.intersection(ft).isEmpty { return true }

        // Also accept if artist matches closely AND at least substring overlap exists
        let qa = tokens(queryArtist)
        let fa = tokens(foundArtist)
        if !qa.isEmpty && !qa.intersection(fa).isEmpty {
            let qFlat = queryTitle.lowercased().filter { $0.isLetter || $0.isNumber }
            let fFlat = foundTitle.lowercased().filter { $0.isLetter || $0.isNumber }
            if qFlat.count >= 3 && (fFlat.contains(qFlat) || qFlat.contains(fFlat)) {
                return true
            }
        }
        return false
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
               let bundle = parseLRCLIBItem(obj, queryTitle: title, queryArtist: artist) {
                return bundle
            }
        }

        var comps = URLComponents(string: "https://lrclib.net/api/search")
        let q = artist.isEmpty ? title : "\(artist) \(title)"
        comps?.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = comps?.url,
              let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }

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
            if let bundle = parseLRCLIBItem(item, queryTitle: title, queryArtist: artist) {
                return bundle
            }
        }
        return nil
    }

    private func parseLRCLIBItem(_ obj: [String: Any], queryTitle: String, queryArtist: String) -> LyricsBundle? {
        let mTitle = (obj["trackName"] as? String) ?? ""
        let mArtist = (obj["artistName"] as? String) ?? ""
        guard Self.sharesRelevantToken(queryTitle: queryTitle, queryArtist: queryArtist, foundTitle: mTitle, foundArtist: mArtist) else {
            return nil
        }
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

    // MARK: - 2. NetEase Cloud Music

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

        for song in songs.prefix(4) {
            guard let songId = song["id"] as? Int else { continue }
            let mTitle = (song["name"] as? String) ?? ""
            let mArtist = ((song["artists"] as? [[String: Any]])?.first?["name"] as? String) ?? ""
            guard Self.sharesRelevantToken(queryTitle: title, queryArtist: artist, foundTitle: mTitle, foundArtist: mArtist) else {
                continue
            }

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

    // MARK: - 3. Kugou Music

    private func fetchFromKugou(title: String, artist: String, duration: Double) async -> LyricsBundle? {
        let keyword = artist.isEmpty ? title : "\(artist) - \(title)"
        var comps = URLComponents(string: "https://lyrics.kugou.com/search")
        var items = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: keyword)
        ]
        if duration > 10 { items.append(URLQueryItem(name: "duration", value: String(Int(duration * 1000)))) }
        comps?.queryItems = items

        guard let searchURL = comps?.url,
              let (data, _) = try? await session.data(from: searchURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = obj["candidates"] as? [[String: Any]] else { return nil }

        for best in candidates.prefix(3) {
            let mTitle = (best["song"] as? String) ?? ""
            let mArtist = (best["singer"] as? String) ?? ""
            guard Self.sharesRelevantToken(queryTitle: title, queryArtist: artist, foundTitle: mTitle, foundArtist: mArtist),
                  let cid = best["id"] as? String,
                  let accessKey = best["accesskey"] as? String else { continue }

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
                  let rawLrc = String(data: decodedData, encoding: .utf8) else { continue }

            let lines = Self.parseLRC(rawLrc)
            if !lines.isEmpty {
                return LyricsBundle(lines: lines, isSynced: true, source: .kugou, matchedTitle: mTitle, matchedArtist: mArtist)
            }
        }
        return nil
    }

    // MARK: - 4. Musixmatch (Strictly Validated)

    private func getMusixmatchToken() async -> String? {
        if let token = musixmatchToken, let dt = musixmatchTokenDate, Date().timeIntervalSince(dt) < 600 {
            return token
        }
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: "https://apic-desktop.musixmatch.com/ws/1.1/token.get?app_id=web-desktop-app-v1.0&t=\(ts)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("x-mxm-user-id=", forHTTPHeaderField: "Cookie")

        guard let (data, _) = try? await session.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              let header = msg["header"] as? [String: Any],
              (header["status_code"] as? Int) == 200,
              let body = msg["body"] as? [String: Any],
              let token = body["user_token"] as? String,
              !token.isEmpty,
              !token.contains("UpgradeOnly") else { return nil }

        musixmatchToken = token
        musixmatchTokenDate = Date()
        return token
    }

    private func fetchFromMusixmatch(title: String, artist: String, duration: Double) async -> LyricsBundle? {
        guard !artist.isEmpty, let token = await getMusixmatchToken() else { return nil }

        var comps = URLComponents(string: "https://apic-desktop.musixmatch.com/ws/1.1/macro.subtitles.get")
        var items = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "namespace", value: "lyrics_richsynched"),
            URLQueryItem(name: "subtitle_format", value: "lrc"),
            URLQueryItem(name: "app_id", value: "web-desktop-app-v1.0"),
            URLQueryItem(name: "usertoken", value: token),
            URLQueryItem(name: "q_track", value: title),
            URLQueryItem(name: "q_artist", value: artist)
        ]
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

        // Require verified track match from matcher.track.get
        if let trkCall = calls["matcher.track.get"] as? [String: Any],
           let trkMsg = trkCall["message"] as? [String: Any],
           let trkBody = trkMsg["body"] as? [String: Any],
           let trk = trkBody["track"] as? [String: Any] {
            let mTitle = (trk["track_name"] as? String) ?? ""
            let mArtist = (trk["artist_name"] as? String) ?? ""
            guard Self.sharesRelevantToken(queryTitle: title, queryArtist: artist, foundTitle: mTitle, foundArtist: mArtist) else {
                return nil
            }
        }

        if let subCall = calls["track.subtitles.get"] as? [String: Any],
           let subMsg = subCall["message"] as? [String: Any],
           let subBody = subMsg["body"] as? [String: Any],
           let subList = subBody["subtitle_list"] as? [[String: Any]],
           let first = subList.first,
           let sub = first["subtitle"] as? [String: Any],
           let lrc = sub["subtitle_body"] as? String, !lrc.isEmpty {
            let lines = Self.parseLRC(lrc)
            let bundle = LyricsBundle(lines: lines, isSynced: true, source: .musixmatch, matchedTitle: title, matchedArtist: artist)
            if Self.isValidLyrics(bundle) { return bundle }
        }

        if let lyrCall = calls["track.lyrics.get"] as? [String: Any],
           let lyrMsg = lyrCall["message"] as? [String: Any],
           let lyrBody = lyrMsg["body"] as? [String: Any],
           let lyr = lyrBody["lyrics"] as? [String: Any],
           let plain = lyr["lyrics_body"] as? String, !plain.isEmpty {
            let cleaned = plain.components(separatedBy: "*******").first ?? plain
            let lines = Self.parsePlain(cleaned)
            let bundle = LyricsBundle(lines: lines, isSynced: false, source: .musixmatch, matchedTitle: title, matchedArtist: artist)
            if Self.isValidLyrics(bundle) { return bundle }
        }
        return nil
    }

    // MARK: - LRC & Plain Parsers

    static func parseLRC(_ raw: String) -> [LyricLine] {
        guard let regex = try? NSRegularExpression(pattern: "\\[(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?\\]") else { return [] }
        var entries: [(Double, String)] = []

        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last!.range.location + matches.last!.range.length
            var text = ns.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.contains("<") {
                text = text.replacingOccurrences(of: "<\\d{1,3}:\\d{2}(?:[.:]\\d{1,3})?>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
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
        return entries.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    static func parsePlain(_ raw: String) -> [LyricLine] {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { LyricLine(id: $0.offset, time: -1, text: $0.element) }
    }

    // MARK: - Disk Cache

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
            return LyricLine(id: idx, time: (item["t"] as? Double) ?? -1, text: s)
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
