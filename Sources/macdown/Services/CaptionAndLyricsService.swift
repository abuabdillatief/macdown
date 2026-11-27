import Foundation

struct YouTubeCaptionTrackInfo: Equatable {
    let languageCode: String
    let kind: String?
    let baseURL: String
}

@MainActor
final class CaptionAndLyricsService: ObservableObject {
    @Published private(set) var currentTrack: MediaCaptionTrack?
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var statusNote: String?

    private var cache: [String: MediaCaptionTrack] = [:]
    private var activeTask: Task<Void, Never>?
    private var lastRequestedKey: String = ""

    private nonisolated static let browserAppNamesByBundleID: [String: String] = [
        "company.thebrowser.dia": "Dia",
        "company.thebrowser.Browser": "Arc",
        "com.google.Chrome": "Google Chrome",
        "com.brave.Browser": "Brave Browser",
        "com.apple.Safari": "Safari"
    ]

    func update(for media: NowPlayingState, enabled: Bool) {
        guard enabled, media.hasActiveMedia else {
            activeTask?.cancel()
            activeTask = nil
            lastRequestedKey = ""
            currentTrack = nil
            isLoading = false
            statusNote = nil
            return
        }

        let key = Self.makeTrackKey(
            bundleID: media.sourceBundleID,
            title: media.title,
            artist: media.artist
        )
        guard key != lastRequestedKey else { return }
        lastRequestedKey = key

        if let cached = cache[key] {
            currentTrack = cached.hasLines ? cached : nil
            isLoading = false
            statusNote = cached.hasLines ? nil : "No captions or lyrics found"
            return
        }

        activeTask?.cancel()
        currentTrack = nil
        isLoading = true
        statusNote = "Looking up captions…"

        let title = media.title
        let artist = media.artist
        let duration = media.duration
        let bundleID = media.sourceBundleID

        activeTask = Task { [weak self] in
            let resolved = await Self.resolveCaptionsOffMain(
                trackKey: key,
                title: title,
                artist: artist,
                duration: duration,
                bundleID: bundleID
            )
            guard !Task.isCancelled else { return }
            guard let self else { return }
            if self.cache.count > 32 {
                self.cache.removeAll()
            }
            self.cache[key] = resolved
            if self.lastRequestedKey == key {
                self.isLoading = false
                if resolved.hasLines {
                    self.currentTrack = resolved
                    self.statusNote = nil
                } else {
                    self.currentTrack = nil
                    self.statusNote = "No captions or lyrics found"
                }
            }
        }
    }

    func retry(for media: NowPlayingState, enabled: Bool) {
        let key = Self.makeTrackKey(
            bundleID: media.sourceBundleID,
            title: media.title,
            artist: media.artist
        )
        cache.removeValue(forKey: key)
        lastRequestedKey = ""
        update(for: media, enabled: enabled)
    }

    // MARK: - Off-Main Resolution Pipeline

    private nonisolated static func resolveCaptionsOffMain(
        trackKey: String,
        title: String,
        artist: String,
        duration: TimeInterval,
        bundleID: String?
    ) async -> MediaCaptionTrack {
        var youtubeURL: String?
        if let bundleID, let browserName = browserAppNamesByBundleID[bundleID] {
            youtubeURL = queryBrowserYouTubeURL(browserName: browserName, matchingTitle: title)
        }

        let isYouTubeMusic = youtubeURL?.lowercased().contains("music.youtube.com") ?? false
        let videoID = youtubeURL.flatMap { extractYouTubeVideoID(from: $0) }

        // For regular YouTube videos (talks, tutorials, podcasts, music videos): try YouTube CC first.
        if let videoID, !isYouTubeMusic {
            if let ytTrack = await fetchYouTubeCaptions(videoID: videoID, trackKey: trackKey) {
                return ytTrack
            }
        }

        // For music apps (Spotify, Apple Music, YouTube Music) or YouTube fallback: try LRCLIB synced lyrics.
        if let lrcTrack = await fetchLRCLIBLyrics(title: title, artist: artist, duration: duration, trackKey: trackKey) {
            return lrcTrack
        }

        // For YouTube Music without LRCLIB lyrics: fall back to YouTube timedtext captions.
        if let videoID, isYouTubeMusic {
            if let ytTrack = await fetchYouTubeCaptions(videoID: videoID, trackKey: trackKey) {
                return ytTrack
            }
        }

        return MediaCaptionTrack(
            trackKey: trackKey,
            source: .none,
            language: nil,
            lines: [],
            isSynced: false
        )
    }

    // MARK: - Browser Tab URL Discovery (Dia, Arc, Chrome, Brave, Safari)

    private nonisolated static func queryBrowserYouTubeURL(browserName: String, matchingTitle: String) -> String? {
        let script: String
        if browserName == "Safari" {
            script = """
            tell application "Safari"
                if (count of documents) = 0 then return ""
                set outLines to ""
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set u to URL of t
                            set tt to name of t
                            if u contains "youtube.com" or u contains "youtu.be" then
                                set outLines to outLines & tt & "\\t" & u & "\\n"
                            end if
                        end try
                    end repeat
                end repeat
                return outLines
            end tell
            """
        } else {
            script = """
            tell application "\(browserName)"
                if (count of windows) = 0 then return ""
                set outLines to ""
                repeat with w in windows
                    try
                        set atab to active tab of w
                        set au to URL of atab
                        set att to title of atab
                        if au contains "youtube.com" or au contains "youtu.be" then
                            set outLines to outLines & "ACTIVE\\t" & att & "\\t" & au & "\\n"
                        end if
                    end try
                    try
                        repeat with t in tabs of w
                            set u to URL of t
                            set tt to title of t
                            if u contains "youtube.com" or u contains "youtu.be" then
                                set outLines to outLines & "TAB\\t" & tt & "\\t" & u & "\\n"
                            end if
                        end repeat
                    end try
                end repeat
                return outLines
            end tell
            """
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(2.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8), !output.isEmpty else {
            return nil
        }

        let needle = matchingTitle.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let needlePrefix = String(needle.prefix(18))
        var activeFallback: String?
        var firstFallback: String?

        for rawLine in output.components(separatedBy: .newlines) where !rawLine.isEmpty {
            let parts = rawLine.components(separatedBy: "\t")
            let isActive: Bool
            let tabTitle: String
            let tabURL: String

            if parts.count >= 3 {
                isActive = parts[0] == "ACTIVE"
                tabTitle = parts[1]
                tabURL = parts[2]
            } else if parts.count == 2 {
                isActive = false
                tabTitle = parts[0]
                tabURL = parts[1]
            } else {
                continue
            }

            guard extractYouTubeVideoID(from: tabURL) != nil else { continue }
            if firstFallback == nil { firstFallback = tabURL }
            if isActive && activeFallback == nil { activeFallback = tabURL }

            let lowerTabTitle = tabTitle.lowercased()
            if !needlePrefix.isEmpty && (lowerTabTitle.contains(needlePrefix) || needle.contains(lowerTabTitle.replacingOccurrences(of: " - youtube", with: ""))) {
                return tabURL
            }
        }

        return activeFallback ?? firstFallback
    }

    // MARK: - YouTube Public Timedtext Captions

    private nonisolated static func fetchYouTubeCaptions(videoID: String, trackKey: String) async -> MediaCaptionTrack? {
        guard let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)") else { return nil }
        var req = URLRequest(url: watchURL)
        req.timeoutInterval = 6
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_2_1) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (htmlData, _) = try? await URLSession.shared.data(for: req),
              let html = String(data: htmlData, encoding: .utf8) else {
            return nil
        }

        let tracks = parseYouTubeCaptionTracks(fromHTML: html)
        guard let chosen = chooseBestYouTubeTrack(from: tracks) else {
            return nil
        }

        // Prefer json3 format; fall back to default XML timedtext.
        let json3URLString = chosen.baseURL.contains("fmt=")
            ? chosen.baseURL
            : chosen.baseURL + "&fmt=json3"

        if let url = URL(string: json3URLString) {
            var cReq = URLRequest(url: url)
            cReq.timeoutInterval = 6
            if let (data, _) = try? await URLSession.shared.data(for: cReq) {
                let lines = parseYouTubeJSON3Captions(data: data)
                if !lines.isEmpty {
                    return MediaCaptionTrack(
                        trackKey: trackKey,
                        source: .youtubeCaptions,
                        language: chosen.languageCode,
                        lines: lines,
                        isSynced: true
                    )
                }
            }
        }

        if let xmlURL = URL(string: chosen.baseURL) {
            var xReq = URLRequest(url: xmlURL)
            xReq.timeoutInterval = 6
            if let (data, _) = try? await URLSession.shared.data(for: xReq),
               let xml = String(data: data, encoding: .utf8) {
                let lines = parseYouTubeXMLCaptions(xml: xml)
                if !lines.isEmpty {
                    return MediaCaptionTrack(
                        trackKey: trackKey,
                        source: .youtubeCaptions,
                        language: chosen.languageCode,
                        lines: lines,
                        isSynced: true
                    )
                }
            }
        }

        return nil
    }

    // MARK: - LRCLIB Synced Lyrics

    private nonisolated static func fetchLRCLIBLyrics(
        title: String,
        artist: String,
        duration: TimeInterval,
        trackKey: String
    ) async -> MediaCaptionTrack? {
        let cleaned = cleanTrackMetadata(title: title, artist: artist)

        // 1. Try exact /api/get when both artist & track are available.
        if !cleaned.artist.isEmpty && !cleaned.track.isEmpty {
            var comps = URLComponents(string: "https://lrclib.net/api/get")
            var items = [
                URLQueryItem(name: "track_name", value: cleaned.track),
                URLQueryItem(name: "artist_name", value: cleaned.artist)
            ]
            if duration > 10 {
                items.append(URLQueryItem(name: "duration", value: "\(Int(round(duration)))"))
            }
            comps?.queryItems = items
            if let url = comps?.url {
                var req = URLRequest(url: url)
                req.timeoutInterval = 5
                req.setValue("macdown/0.2 (macOS notch)", forHTTPHeaderField: "User-Agent")
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let track = decodeLRCLIBRecord(obj, trackKey: trackKey) {
                    return track
                }
            }
        }

        // 2. Fallback to /api/search for looser YouTube / Spotify matches.
        let query = [cleaned.artist, cleaned.track].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty else { return nil }
        var comps = URLComponents(string: "https://lrclib.net/api/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("macdown/0.2 (macOS notch)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !list.isEmpty else {
            return nil
        }

        // Prefer synced entries closest in duration.
        let sorted = list.sorted { lhs, rhs in
            let lSynced = (lhs["syncedLyrics"] as? String)?.isEmpty == false
            let rSynced = (rhs["syncedLyrics"] as? String)?.isEmpty == false
            if lSynced != rSynced { return lSynced }
            if duration > 10 {
                let lDur = (lhs["duration"] as? NSNumber)?.doubleValue ?? 0
                let rDur = (rhs["duration"] as? NSNumber)?.doubleValue ?? 0
                return abs(lDur - duration) < abs(rDur - duration)
            }
            return false
        }

        for item in sorted {
            if let track = decodeLRCLIBRecord(item, trackKey: trackKey) {
                return track
            }
        }
        return nil
    }

    private nonisolated static func decodeLRCLIBRecord(
        _ obj: [String: Any],
        trackKey: String
    ) -> MediaCaptionTrack? {
        if let synced = obj["syncedLyrics"] as? String, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = parseLRC(synced)
            if !lines.isEmpty {
                return MediaCaptionTrack(
                    trackKey: trackKey,
                    source: .lrclibSynced,
                    language: nil,
                    lines: lines,
                    isSynced: true
                )
            }
        }
        if let plain = obj["plainLyrics"] as? String, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rawLines = plain
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !rawLines.isEmpty {
                let timed = rawLines.enumerated().map { idx, text in
                    TimedCaptionLine(id: idx, startTime: 0, endTime: nil, text: text)
                }
                return MediaCaptionTrack(
                    trackKey: trackKey,
                    source: .lrclibPlain,
                    language: nil,
                    lines: timed,
                    isSynced: false
                )
            }
        }
        return nil
    }

    // MARK: - Pure Static Parsers (Unit-Testable)

    nonisolated static func makeTrackKey(bundleID: String?, title: String, artist: String) -> String {
        "\(bundleID ?? "")|\(title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))|\(artist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    nonisolated static func extractYouTubeVideoID(from urlString: String) -> String? {
        guard let url = URL(string: urlString), let host = url.host?.lowercased() else {
            return nil
        }
        if host.contains("youtu.be") {
            let id = url.pathComponents.dropFirst().first
            return id.flatMap { $0.count == 11 ? $0 : nil }
        }
        guard host.contains("youtube.com") else { return nil }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = comps.queryItems?.first(where: { $0.name == "v" })?.value,
           v.count == 11 {
            return v
        }
        let pathParts = url.pathComponents
        if let idx = pathParts.firstIndex(where: { $0 == "shorts" || $0 == "embed" || $0 == "live" }),
           idx + 1 < pathParts.count {
            let candidate = pathParts[idx + 1]
            if candidate.count == 11 { return candidate }
        }
        return nil
    }

    nonisolated static func cleanTrackMetadata(title: String, artist: String) -> (artist: String, track: String) {
        var cleanArtist = artist
            .replacingOccurrences(of: " - Topic", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "VEVO", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip noisy YouTube suffixes like "(Official Lyric Video)", "[Official Audio]", "(HD)", etc.
        let noisePattern = #"\s*[\(\[](?:official|original|lyric|lyrics|music\s*video|audio|video|hd|4k|visualizer|remastered|live|mv|full\s*song)[^\)\]]*[\)\]]"#
        cleanTitle = cleanTitle.replacingOccurrences(
            of: noisePattern,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        // Split "Artist - Song" if present in title (always trust left side over YouTube uploader channel name).
        for sep in [" - ", " – ", " — "] {
            if let range = cleanTitle.range(of: sep) {
                let left = String(cleanTitle[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(cleanTitle[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    cleanArtist = left
                    cleanTitle = right
                    break
                }
            }
        }

        return (cleanArtist, cleanTitle)
    }

    nonisolated static func parseLRC(_ raw: String) -> [TimedCaptionLine] {
        let pattern = #"\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var parsed: [(time: TimeInterval, text: String)] = []

        for line in raw.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last!.range.location + matches.last!.range.length
            let lyricText = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricText.isEmpty else { continue }

            for match in matches {
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                var fracSeconds = 0.0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = nsLine.substring(with: match.range(at: 3))
                    if fracStr.count == 1 {
                        fracSeconds = (Double(fracStr) ?? 0) / 10.0
                    } else if fracStr.count == 2 {
                        fracSeconds = (Double(fracStr) ?? 0) / 100.0
                    } else {
                        fracSeconds = (Double(fracStr) ?? 0) / 1000.0
                    }
                }
                let time = (Double(minStr) ?? 0) * 60.0 + (Double(secStr) ?? 0) + fracSeconds
                parsed.append((time, lyricText))
            }
        }

        parsed.sort { $0.time < $1.time }
        return parsed.enumerated().map { idx, pair in
            let nextStart = (idx + 1 < parsed.count) ? parsed[idx + 1].time : nil
            return TimedCaptionLine(id: idx, startTime: pair.time, endTime: nextStart, text: pair.text)
        }
    }

    nonisolated static func parseYouTubeCaptionTracks(fromHTML html: String) -> [YouTubeCaptionTrackInfo] {
        guard let anchorRange = html.range(of: "\"captionTracks\":[") else {
            return []
        }
        let startIndex = html.index(before: anchorRange.upperBound) // points at '['
        var depth = 0
        var inString = false
        var escaped = false
        var endIndex: String.Index?

        var idx = startIndex
        while idx < html.endIndex {
            let ch = html[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "[" {
                    depth += 1
                } else if ch == "]" {
                    depth -= 1
                    if depth == 0 {
                        endIndex = html.index(after: idx)
                        break
                    }
                }
            }
            idx = html.index(after: idx)
        }

        guard let endIndex,
              let jsonData = String(html[startIndex..<endIndex]).data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]] else {
            return []
        }

        return array.compactMap { item in
            guard let baseURL = item["baseUrl"] as? String, !baseURL.isEmpty else { return nil }
            let lang = (item["languageCode"] as? String) ?? "unknown"
            let kind = item["kind"] as? String
            return YouTubeCaptionTrackInfo(languageCode: lang, kind: kind, baseURL: baseURL)
        }
    }

    nonisolated static func chooseBestYouTubeTrack(from tracks: [YouTubeCaptionTrackInfo]) -> YouTubeCaptionTrackInfo? {
        guard !tracks.isEmpty else { return nil }
        // 1. Manual English
        if let manualEn = tracks.first(where: { $0.languageCode.lowercased().hasPrefix("en") && $0.kind != "asr" }) {
            return manualEn
        }
        // 2. Auto-generated English
        if let autoEn = tracks.first(where: { $0.languageCode.lowercased().hasPrefix("en") }) {
            return autoEn
        }
        // 3. Any manual track
        if let manualAny = tracks.first(where: { $0.kind != "asr" }) {
            return manualAny
        }
        return tracks.first
    }

    nonisolated static func parseYouTubeJSON3Captions(data: Data) -> [TimedCaptionLine] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = root["events"] as? [[String: Any]] else {
            return []
        }

        var lines: [TimedCaptionLine] = []
        for event in events {
            guard let startMs = (event["tStartMs"] as? NSNumber)?.doubleValue,
                  let segs = event["segs"] as? [[String: Any]] else {
                continue
            }
            let joined = segs
                .compactMap { $0["utf8"] as? String }
                .joined()
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !joined.isEmpty else { continue }
            let startSec = startMs / 1000.0
            let durMs = (event["dDurationMs"] as? NSNumber)?.doubleValue
            let endSec = durMs.map { startSec + ($0 / 1000.0) }
            lines.append(TimedCaptionLine(id: lines.count, startTime: startSec, endTime: endSec, text: joined))
        }
        return lines
    }

    nonisolated static func parseYouTubeXMLCaptions(xml: String) -> [TimedCaptionLine] {
        let pattern = #"<text\s+[^>]*start="([^"]+)"[^>]*(?:dur="([^"]+)")?[^>]*>([\s\S]*?)</text>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsXML = xml as NSString
        let matches = regex.matches(in: xml, range: NSRange(location: 0, length: nsXML.length))

        var lines: [TimedCaptionLine] = []
        for match in matches {
            let startStr = nsXML.substring(with: match.range(at: 1))
            guard let startSec = Double(startStr) else { continue }
            var endSec: TimeInterval?
            if match.range(at: 2).location != NSNotFound,
               let dur = Double(nsXML.substring(with: match.range(at: 2))) {
                endSec = startSec + dur
            }
            let rawText = nsXML.substring(with: match.range(at: 3))
            let decoded = decodeHTMLEntities(rawText)
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decoded.isEmpty else { continue }
            lines.append(TimedCaptionLine(id: lines.count, startTime: startSec, endTime: endSec, text: decoded))
        }
        return lines
    }

    private nonisolated static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")

        // Numeric decimal entities like &#39; or &#x27;
        let decPattern = #"&#(\d+);"#
        if let regex = try? NSRegularExpression(pattern: decPattern) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length)).reversed()
            for m in matches {
                if let code = UInt32(ns.substring(with: m.range(at: 1))),
                   let scalar = UnicodeScalar(code) {
                    result = (result as NSString).replacingCharacters(in: m.range, with: String(scalar))
                }
            }
        }
        return result
    }
}
