import Foundation

/// Where something plays from. Every ID carries its source, so songs, albums and playlists from
/// different services can share one list and one queue.
enum MusicSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleMusic
    case youtubeMusic
    case radio
    case files

    var id: String { self.rawValue }

    init(id: String) {
        self = if id.hasPrefix("applemusic://") { .appleMusic }
        else if id.hasPrefix("local://") { .files }
        else if id.hasPrefix("radio://") { .radio }
        else { .youtubeMusic }
    }

    /// Sources this build can use.
    static var available: [MusicSource] {
        AppEdition.includesYouTube ? Self.allCases : [.appleMusic, .radio, .files]
    }

    var title: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .youtubeMusic: "YouTube Music"
        case .radio: "Radio"
        case .files: "Files"
        }
    }

    var symbol: String {
        switch self {
        case .appleMusic: "music.note"
        case .youtubeMusic: "play.rectangle.fill"
        case .radio: "antenna.radiowaves.left.and.right"
        case .files: "folder.fill"
        }
    }

    var playback: PlaybackSource {
        switch self {
        case .appleMusic: .appleMusic
        case .youtubeMusic: .youtubeMusic
        case .radio: .radio
        case .files: .local
        }
    }
}

extension Song {
    var source: MusicSource { MusicSource(id: self.videoId) }

    /// An Apple Music station: one entry that keeps playing different songs.
    var isAppleStation: Bool { self.videoId.hasPrefix("applemusic://ra.") }
    var isLive: Bool { self.source == .radio || self.isAppleStation }

    /// Artist without the "Unknown Artist" placeholder.
    var artistName: String? {
        self.artists.first.map(\.name).flatMap { $0.isEmpty || $0 == "Unknown Artist" ? nil : $0 }
    }

    func with(thumbnail url: URL?) -> Song {
        Song(id: self.id, videoId: self.videoId, title: self.title, artists: self.artists, album: self.album,
             duration: self.duration, thumbnailURL: url, likeStatus: self.likeStatus)
    }
}

extension HomeItem {
    var source: MusicSource {
        switch self {
        case let .song(song): song.source
        case let .playlist(playlist): MusicSource(id: playlist.id)
        case let .album(album): MusicSource(id: album.id)
        case let .artist(artist): MusicSource(id: artist.id)
        }
    }
}

extension HomeSection {
    var source: MusicSource? { self.items.first?.source }
}

/// The same recording found on more than one service, shown as one row.
struct SongMatch: Identifiable, Hashable, Sendable {
    /// Best source first.
    var versions: [Song]
    var id: String { self.versions[0].videoId }
    var song: Song { self.versions[0] }

    /// Merges results from every service. The order alternates between services, so none of them
    /// is buried, and `preferred` decides which version of a shared song plays.
    static func merge(_ lists: [[Song]], preferred: [MusicSource]) -> [SongMatch] {
        var result: [SongMatch] = []
        var index: [String: Int] = [:]
        for position in 0 ..< (lists.map(\.count).max() ?? 0) {
            for list in lists where position < list.count {
                let song = list[position]
                let key = Self.key(song)
                if let key, let hit = index[key], !result[hit].versions.contains(where: { $0.source == song.source }),
                   Self.sameLength(result[hit].song, song)
                {
                    result[hit].versions.append(song)
                } else {
                    if let key, index[key] == nil { index[key] = result.count }
                    result.append(SongMatch(versions: [song]))
                }
            }
        }
        func rank(_ song: Song) -> Int { preferred.firstIndex(of: song.source) ?? preferred.count }
        return result.map { SongMatch(versions: $0.versions.sorted { rank($0) < rank($1) }) }
    }

    private static func sameLength(_ a: Song, _ b: Song) -> Bool {
        guard let x = a.duration, let y = b.duration, x > 0, y > 0 else { return true }
        return abs(x - y) <= 5
    }

    /// Title and first artist, without credits and "official video" notes. Live versions and
    /// remixes keep their note, because they are different recordings.
    static func key(_ song: Song) -> String? {
        guard let artist = song.artistName else { return nil }
        func plain(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        var title = song.title.replacingOccurrences(
            of: #"\s*[\(\[][^\)\]]*\b(feat|ft|with|official|video|audio|lyric|lyrics)\b[^\)\]]*[\)\]]"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        title = title.replacingOccurrences(of: #"\s+(feat|ft)\.?\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let first = artist.components(separatedBy: CharacterSet(charactersIn: ",&")).first ?? artist
        let name = plain(title), who = plain(first)
        return name.isEmpty || who.isEmpty ? nil : name + "|" + who
    }
}
