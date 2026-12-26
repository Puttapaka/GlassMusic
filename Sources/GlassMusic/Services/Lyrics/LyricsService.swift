import Foundation

struct LyricWord: Identifiable, Hashable, Sendable {
    let id: Int
    let startTime: TimeInterval
    let text: String
}

struct TimedLyricLine: Identifiable, Hashable, Sendable {
    let id: Int
    let startTimeMs: Int
    let text: String
    let words: [LyricWord]

    var startTime: TimeInterval {
        TimeInterval(self.startTimeMs) / 1000.0
    }
}

struct LyricsResult: Sendable {
    let text: String
    let source: String?
    let timedLines: [TimedLyricLine]

    var isEmpty: Bool {
        self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.timedLines.isEmpty
    }
}

enum LyricsService {
    private static let userAgent = "GlassMusic/1.0 (https://github.com/glassmusic)"

    static func fetchLyrics(for song: Song, ytClient: YTMusicClient?) async -> LyricsResult? {
        if let lrclib = await self.fetchFromLRCLIB(
            title: song.title,
            artist: song.artistsDisplay,
            duration: song.duration
        ) {
            return lrclib
        }

        if let ytClient, song.source == .youtubeMusic {
            return try? await ytClient.getLyrics(videoId: song.videoId)
        }
        return nil
    }

    private static func fetchFromLRCLIB(
        title: String,
        artist: String,
        duration: TimeInterval?
    ) async -> LyricsResult? {
        let cleanTitle = self.cleanMetadata(title)
        let cleanArtist = self.cleanMetadata(artist)
        guard !cleanTitle.isEmpty else { return nil }

        if let exact = await self.queryLRCLIBGet(title: cleanTitle, artist: cleanArtist, duration: duration) {
            return exact
        }
        return await self.queryLRCLIBSearch(query: "\(cleanTitle) \(cleanArtist)")
    }

    private static func queryLRCLIBGet(
        title: String,
        artist: String,
        duration: TimeInterval?
    ) async -> LyricsResult? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        if let duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 8

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        return self.parseLRCLIBRecord(json)
    }

    private static func queryLRCLIBSearch(query: String) async -> LyricsResult? {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 8

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode),
              let records = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }

        for record in records {
            if let synced = record["syncedLyrics"] as? String, !synced.isEmpty,
               let parsed = self.parseLRCLIBRecord(record)
            {
                return parsed
            }
        }
        if let first = records.first {
            return self.parseLRCLIBRecord(first)
        }
        return nil
    }

    private static func parseLRCLIBRecord(_ json: [String: Any]) -> LyricsResult? {
        let synced = (json["syncedLyrics"] as? String) ?? ""
        let plain = (json["plainLyrics"] as? String) ?? ""

        let timedLines = self.parseLRC(synced)
        if !timedLines.isEmpty {
            let plainFallback = plain.isEmpty ? timedLines.map(\.text).joined(separator: "\n") : plain
            return LyricsResult(text: plainFallback, source: "Synced Lyrics • LRCLIB", timedLines: timedLines)
        }

        if !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return LyricsResult(text: plain, source: "Lyrics • LRCLIB", timedLines: [])
        }
        return nil
    }

    static func parseLRC(_ lrc: String) -> [TimedLyricLine] {
        guard !lrc.isEmpty else { return [] }
        let linePattern = #"^\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]\s*(.*)$"#
        guard let lineRegex = try? NSRegularExpression(pattern: linePattern) else { return [] }

        struct RawLine {
            let startMs: Int
            let content: String
        }

        var rawLines: [RawLine] = []
        for raw in lrc.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            guard let match = lineRegex.firstMatch(in: trimmed, range: range),
                  let minRange = Range(match.range(at: 1), in: trimmed),
                  let secRange = Range(match.range(at: 2), in: trimmed),
                  let textRange = Range(match.range(at: 4), in: trimmed)
            else { continue }

            let mins = Int(trimmed[minRange]) ?? 0
            let secs = Int(trimmed[secRange]) ?? 0
            var millis = 0
            if let msRange = Range(match.range(at: 3), in: trimmed) {
                let rawMs = String(trimmed[msRange])
                if rawMs.count == 1 { millis = (Int(rawMs) ?? 0) * 100 }
                else if rawMs.count == 2 { millis = (Int(rawMs) ?? 0) * 10 }
                else { millis = Int(rawMs.prefix(3)) ?? 0 }
            }

            let totalMs = (mins * 60 + secs) * 1000 + millis
            let content = String(trimmed[textRange]).trimmingCharacters(in: .whitespaces)
            if !content.isEmpty {
                rawLines.append(RawLine(startMs: totalMs, content: content))
            }
        }

        rawLines.sort { $0.startMs < $1.startMs }

        var result: [TimedLyricLine] = []
        for (idx, line) in rawLines.enumerated() {
            let nextStartSec: TimeInterval = if idx + 1 < rawLines.count {
                TimeInterval(rawLines[idx + 1].startMs) / 1000.0
            } else {
                TimeInterval(line.startMs) / 1000.0 + 4.0
            }
            let lineStartSec = TimeInterval(line.startMs) / 1000.0
            let lineDuration = max(0.8, min(nextStartSec - lineStartSec, 12.0))

            let (cleanText, words) = self.parseWords(
                in: line.content,
                lineStart: lineStartSec,
                lineDuration: lineDuration
            )
            result.append(TimedLyricLine(
                id: idx,
                startTimeMs: line.startMs,
                text: cleanText,
                words: words
            ))
        }
        return result
    }

    private static func parseWords(
        in content: String,
        lineStart: TimeInterval,
        lineDuration: TimeInterval
    ) -> (String, [LyricWord]) {
        let wordTagPattern = #"<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>\s*([^<]+)"#
        if let regex = try? NSRegularExpression(pattern: wordTagPattern) {
            let range = NSRange(content.startIndex..., in: content)
            let matches = regex.matches(in: content, range: range)
            if !matches.isEmpty {
                var words: [LyricWord] = []
                var rebuilt = ""
                for (i, match) in matches.enumerated() {
                    guard let minR = Range(match.range(at: 1), in: content),
                          let secR = Range(match.range(at: 2), in: content),
                          let txtR = Range(match.range(at: 4), in: content)
                    else { continue }
                    let mins = Int(content[minR]) ?? 0
                    let secs = Int(content[secR]) ?? 0
                    var millis = 0
                    if let msR = Range(match.range(at: 3), in: content) {
                        let rawMs = String(content[msR])
                        if rawMs.count == 1 { millis = (Int(rawMs) ?? 0) * 100 }
                        else if rawMs.count == 2 { millis = (Int(rawMs) ?? 0) * 10 }
                        else { millis = Int(rawMs.prefix(3)) ?? 0 }
                    }
                    let startTime = TimeInterval(mins * 60 + secs) + TimeInterval(millis) / 1000.0
                    let token = String(content[txtR]).trimmingCharacters(in: .whitespaces)
                    if !token.isEmpty {
                        words.append(LyricWord(id: i, startTime: startTime, text: token))
                        rebuilt += (rebuilt.isEmpty ? "" : " ") + token
                    }
                }
                if !words.isEmpty {
                    return (rebuilt, words)
                }
            }
        }

        let tokens = content.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return (content, []) }
        let totalChars = max(1, tokens.reduce(0) { $0 + $1.count })
        var cursor = lineStart
        var words: [LyricWord] = []
        for (i, token) in tokens.enumerated() {
            words.append(LyricWord(id: i, startTime: cursor, text: token))
            let share = Double(token.count) / Double(totalChars)
            cursor += lineDuration * share
        }
        return (content, words)
    }

    private static func cleanMetadata(_ value: String) -> String {
        value
            .replacingOccurrences(of: #"\s*\(feat\.[^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[[^\]]*\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
