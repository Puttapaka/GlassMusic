import Observation
import SwiftUI

/// Lyrics for the current song, shared by the player column, the full player and the timeline.
@MainActor
@Observable
final class LyricsModel {
    private(set) var result: LyricsResult?
    private(set) var isLoading = false
    private(set) var translated: [String] = []
    private(set) var romanized: [String] = []
    private(set) var isEnhancing = false
    private(set) var enhancementError: String?
    /// Stretches of the song that are sung, in seconds. Empty without synced lyrics.
    private(set) var sung: [ClosedRange<TimeInterval>] = []
    private var videoId: String?

    var lines: [String] {
        guard let result else { return [] }
        return result.timedLines.isEmpty ? result.text.components(separatedBy: .newlines) : result.timedLines.map(\.text)
    }

    func enhancementKey(_ theme: ThemeManager) -> String {
        "\(self.videoId ?? "")|\(self.lines.count)|\(theme.lyricsTranslationEnabled)|\(theme.lyricsTargetLanguage)|\(theme.lyricsRomanizationEnabled)"
    }

    func load(_ song: Song?, client: YTMusicClient) async {
        self.result = nil
        self.sung = []
        self.translated = []
        self.romanized = []
        self.enhancementError = nil
        self.videoId = song?.videoId
        guard let song, !song.isLive else {
            self.isLoading = false
            return
        }
        self.isLoading = true
        let found = await LyricsService.fetchLyrics(for: song, ytClient: client)
        guard !Task.isCancelled, self.videoId == song.videoId else { return }
        self.result = found
        self.sung = Self.sungRanges(found?.timedLines ?? [])
        self.isLoading = false
    }

    /// A line is sung from its timestamp until the next one, but no longer than a line plausibly lasts,
    /// so instrumental breaks show up as gaps.
    static func sungRanges(_ lines: [TimedLyricLine]) -> [ClosedRange<TimeInterval>] {
        var ranges: [ClosedRange<TimeInterval>] = []
        for (index, line) in lines.enumerated() where line.text.contains(where: \.isLetter) {
            let words = Double(line.text.split(separator: " ").count)
            let longest = min(9, max(2.5, words * 0.75))
            let next = index + 1 < lines.count ? lines[index + 1].startTime : .infinity
            let end = max(line.startTime, min(next, line.startTime + longest))
            if let last = ranges.last, line.startTime - last.upperBound < 1.5 {
                ranges[ranges.count - 1] = last.lowerBound ... max(last.upperBound, end)
            } else {
                ranges.append(line.startTime ... end)
            }
        }
        return ranges
    }

    func activeLine(at time: TimeInterval) -> Int? {
        self.result?.timedLines.last { $0.startTime <= time + 0.15 }?.id
    }

    func enhance() async {
        let theme = ThemeManager.shared
        let source = self.lines
        guard let videoId, !source.isEmpty, theme.lyricsTranslationEnabled || theme.lyricsRomanizationEnabled else {
            self.translated = []
            self.romanized = []
            self.enhancementError = nil
            return
        }
        self.isEnhancing = true
        self.enhancementError = nil
        defer { self.isEnhancing = false }
        var newTranslated: [String] = [], newRomanized: [String]?
        if theme.lyricsTranslationEnabled {
            do {
                let response = try await LyricsTranslationService.shared.translateLines(
                    source, cacheKey: videoId, targetLanguage: theme.lyricsTargetLanguage
                )
                newTranslated = response.translated
                if let rom = response.romanized, rom.count == source.count { newRomanized = rom }
            } catch {
                if !Task.isCancelled { self.enhancementError = "Couldn't translate these lyrics. \(error.localizedDescription)" }
            }
        }
        if theme.lyricsRomanizationEnabled, newRomanized == nil {
            newRomanized = await LyricsTranslationService.shared.romanizeLines(source, cacheKey: videoId)
        }
        guard !Task.isCancelled, self.videoId == videoId else { return }
        self.translated = newTranslated
        self.romanized = theme.lyricsRomanizationEnabled ? newRomanized ?? [] : []
    }
}
