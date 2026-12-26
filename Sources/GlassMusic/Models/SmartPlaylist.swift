import Foundation
import Observation

/// A rule-based playlist over the local library that updates itself as files and play counts change.
struct SmartPlaylist: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var matchAll = true
    var rules: [SmartRule]
    var sort: SmartSort = .dateAddedNewest
    /// Maximum number of tracks; nil = unlimited.
    var limit: Int?
    var systemImage = "sparkles"
}

struct SmartRule: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var field: Field
    var op: Operator
    var text = ""
    var number: Double = 0

    enum Field: String, Codable, CaseIterable, Identifiable, Sendable {
        case title = "Title"
        case artist = "Artist"
        case album = "Album"
        case format = "Format"
        case lossless = "Lossless"
        case durationMinutes = "Length (min)"
        case addedWithinDays = "Added in Last (days)"
        case playCount = "Play Count"
        case playedWithinDays = "Played in Last (days)"

        var id: String { self.rawValue }

        var kind: Kind {
            switch self {
            case .title, .artist, .album, .format: .text
            case .lossless: .bool
            case .durationMinutes, .playCount: .number
            case .addedWithinDays, .playedWithinDays: .days
            }
        }

        enum Kind { case text, number, bool, days }

        var operators: [Operator] {
            switch self.kind {
            case .text: [.contains, .doesNotContain, .is, .isNot]
            case .number: [.greaterThan, .lessThan, .equals]
            case .bool: [.isTrue, .isFalse]
            case .days: [.within, .notWithin]
            }
        }
    }

    enum Operator: String, Codable, CaseIterable, Identifiable, Sendable {
        case contains = "contains"
        case doesNotContain = "does not contain"
        case `is` = "is"
        case isNot = "is not"
        case greaterThan = "greater than"
        case lessThan = "less than"
        case equals = "equals"
        case isTrue = "yes"
        case isFalse = "no"
        case within = "within"
        case notWithin = "not within"

        var id: String { self.rawValue }
    }

    /// Changing the field resets the operator to one that makes sense for it.
    mutating func setField(_ newField: Field) {
        self.field = newField
        if !newField.operators.contains(self.op) {
            self.op = newField.operators[0]
        }
    }
}

enum SmartSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case dateAddedNewest = "Recently Added"
    case title = "Title"
    case artist = "Artist"
    case mostPlayed = "Most Played"
    case recentlyPlayed = "Recently Played"
    case random = "Random"

    var id: String { self.rawValue }
}

/// Listening info per local track, derived from the player's play log.
struct LocalPlayStats: Sendable {
    var count = 0
    var lastPlayed: Date?

    static func build(from events: [PlayEvent]) -> [String: LocalPlayStats] {
        var stats: [String: LocalPlayStats] = [:]
        for event in events where event.song.videoId.hasPrefix("local://") {
            var entry = stats[event.song.videoId, default: LocalPlayStats()]
            entry.count += 1
            if entry.lastPlayed.map({ event.date > $0 }) ?? true { entry.lastPlayed = event.date }
            stats[event.song.videoId] = entry
        }
        return stats
    }
}

enum SmartPlaylistEvaluator {
    static func tracks(
        for playlist: SmartPlaylist,
        in library: [LocalTrack],
        stats: [String: LocalPlayStats],
        now: Date = Date()
    ) -> [LocalTrack] {
        var matched = library.filter { track in
            guard !playlist.rules.isEmpty else { return true }
            let results = playlist.rules.lazy.map { self.matches($0, track: track, stats: stats[track.stableVideoId], now: now) }
            return playlist.matchAll ? results.allSatisfy { $0 } : results.contains(true)
        }

        switch playlist.sort {
        case .dateAddedNewest:
            matched.sort { $0.dateAdded > $1.dateAdded }
        case .title:
            matched.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist:
            matched.sort {
                let cmp = $0.artist.localizedStandardCompare($1.artist)
                return cmp == .orderedSame ? $0.album.localizedStandardCompare($1.album) == .orderedAscending : cmp == .orderedAscending
            }
        case .mostPlayed:
            matched.sort { (stats[$0.stableVideoId]?.count ?? 0) > (stats[$1.stableVideoId]?.count ?? 0) }
        case .recentlyPlayed:
            matched.sort {
                (stats[$0.stableVideoId]?.lastPlayed ?? .distantPast) > (stats[$1.stableVideoId]?.lastPlayed ?? .distantPast)
            }
        case .random:
            // Stable within a session so the list doesn't reshuffle on every redraw.
            matched.sort { ($0.id.uuidString + playlist.id.uuidString).hashValue < ($1.id.uuidString + playlist.id.uuidString).hashValue }
        }

        if let limit = playlist.limit, limit > 0, matched.count > limit {
            matched = Array(matched.prefix(limit))
        }
        return matched
    }

    static func matches(_ rule: SmartRule, track: LocalTrack, stats: LocalPlayStats?, now: Date) -> Bool {
        switch rule.field {
        case .title: return self.matchText(track.title, rule)
        case .artist: return self.matchText(track.artist, rule)
        case .album: return self.matchText(track.album, rule)
        case .format: return self.matchText(track.streamInfo?.codecName ?? track.fileURL.pathExtension, rule)
        case .lossless:
            let lossless = track.streamInfo?.isLossless ?? false
            return rule.op == .isFalse ? !lossless : lossless
        case .durationMinutes: return self.matchNumber(track.duration / 60, rule)
        case .playCount: return self.matchNumber(Double(stats?.count ?? 0), rule)
        case .addedWithinDays: return self.matchWithin(track.dateAdded, rule, now: now)
        case .playedWithinDays: return self.matchWithin(stats?.lastPlayed, rule, now: now)
        }
    }

    private static func matchText(_ value: String, _ rule: SmartRule) -> Bool {
        let needle = rule.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch rule.op {
        case .contains: return needle.isEmpty || value.localizedCaseInsensitiveContains(needle)
        case .doesNotContain: return needle.isEmpty || !value.localizedCaseInsensitiveContains(needle)
        case .is: return value.compare(needle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        case .isNot: return value.compare(needle, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        default: return false
        }
    }

    private static func matchNumber(_ value: Double, _ rule: SmartRule) -> Bool {
        switch rule.op {
        case .greaterThan: return value > rule.number
        case .lessThan: return value < rule.number
        case .equals: return abs(value - rule.number) < 0.5
        default: return false
        }
    }

    private static func matchWithin(_ date: Date?, _ rule: SmartRule, now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-rule.number * 86400)
        let inside = date.map { $0 >= cutoff } ?? false
        return rule.op == .notWithin ? !inside : inside
    }
}

@MainActor
@Observable
final class SmartPlaylistStore {
    static let shared = SmartPlaylistStore()
    private static let defaultsKey = "glassmusic.smartPlaylists.v1"

    private(set) var playlists: [SmartPlaylist] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([SmartPlaylist].self, from: data)
        {
            self.playlists = decoded
        } else {
            self.playlists = Self.starterPlaylists
            self.persist()
        }
    }

    func save(_ playlist: SmartPlaylist) {
        if let idx = self.playlists.firstIndex(where: { $0.id == playlist.id }) {
            self.playlists[idx] = playlist
        } else {
            self.playlists.append(playlist)
        }
        self.persist()
    }

    func delete(_ playlist: SmartPlaylist) {
        self.playlists.removeAll { $0.id == playlist.id }
        self.persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(self.playlists) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    static let starterPlaylists: [SmartPlaylist] = [
        SmartPlaylist(
            name: "Recently Added",
            rules: [SmartRule(field: .addedWithinDays, op: .within, number: 30)],
            sort: .dateAddedNewest,
            systemImage: "clock.badge"
        ),
        SmartPlaylist(
            name: "Lossless",
            rules: [SmartRule(field: .lossless, op: .isTrue)],
            sort: .artist,
            systemImage: "waveform"
        ),
        SmartPlaylist(
            name: "Most Played",
            rules: [SmartRule(field: .playCount, op: .greaterThan, number: 0)],
            sort: .mostPlayed,
            limit: 50,
            systemImage: "flame"
        ),
        SmartPlaylist(
            name: "Never Played",
            rules: [SmartRule(field: .playCount, op: .equals, number: 0)],
            sort: .random,
            systemImage: "questionmark.circle"
        ),
    ]
}
