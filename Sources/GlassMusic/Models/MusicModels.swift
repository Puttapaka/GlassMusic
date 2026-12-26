import Foundation

enum LikeStatus: String, Sendable, Codable, Hashable {
    case like = "LIKE"
    case dislike = "DISLIKE"
    case indifferent = "INDIFFERENT"
}

struct ArtistRef: Identifiable, Hashable, Sendable, Codable {
    let id: String?
    let name: String

    var stableId: String { self.id ?? self.name }
}

struct AlbumRef: Identifiable, Hashable, Sendable, Codable {
    let id: String?
    let title: String

    var stableId: String { self.id ?? self.title }
}

struct Song: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let videoId: String
    let title: String
    let artists: [ArtistRef]
    let album: AlbumRef?
    let duration: TimeInterval?
    let thumbnailURL: URL?
    var likeStatus: LikeStatus?

    init(
        id: String? = nil,
        videoId: String,
        title: String,
        artists: [ArtistRef] = [],
        album: AlbumRef? = nil,
        duration: TimeInterval? = nil,
        thumbnailURL: URL? = nil,
        likeStatus: LikeStatus? = nil
    ) {
        self.id = id ?? videoId
        self.videoId = videoId
        self.title = title
        self.artists = artists
        self.album = album
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.likeStatus = likeStatus
    }

    var artistsDisplay: String {
        let names = self.artists.map(\.name).filter { !$0.isEmpty }
        return names.isEmpty ? "Unknown Artist" : names.joined(separator: ", ")
    }

    var highResThumbnailURL: URL? {
        ThumbnailURLHelper.upscale(self.thumbnailURL, size: 544)
    }

    var formattedDuration: String {
        guard let duration, duration.isFinite, duration > 0 else { return "" }
        let totalSeconds = Int(duration)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

struct Playlist: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let title: String
    let subtitle: String?
    let thumbnailURL: URL?
    let author: String?
    let trackCount: Int?
    var songs: [Song]

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        thumbnailURL: URL? = nil,
        author: String? = nil,
        trackCount: Int? = nil,
        songs: [Song] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.author = author
        self.trackCount = trackCount
        self.songs = songs
    }

    var browseId: String {
        if self.id.hasPrefix("VL") || self.id.hasPrefix("MPRE") || self.id.hasPrefix("FE") {
            return self.id
        }
        return "VL\(self.id)"
    }
}

struct Album: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let title: String
    let artists: [ArtistRef]
    let year: String?
    let thumbnailURL: URL?
    var songs: [Song]
    let playlistId: String?

    init(
        id: String,
        title: String,
        artists: [ArtistRef] = [],
        year: String? = nil,
        thumbnailURL: URL? = nil,
        songs: [Song] = [],
        playlistId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.year = year
        self.thumbnailURL = thumbnailURL
        self.songs = songs
        self.playlistId = playlistId
    }

    var artistsDisplay: String {
        let names = self.artists.map(\.name).filter { !$0.isEmpty }
        return names.isEmpty ? "Various Artists" : names.joined(separator: ", ")
    }
}

struct Artist: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let name: String
    let subtitle: String?
    let description: String?
    let thumbnailURL: URL?
    var topSongs: [Song]
    var albums: [Album]
    var playlists: [Playlist]
    var isSubscribed: Bool

    init(
        id: String,
        name: String,
        subtitle: String? = nil,
        description: String? = nil,
        thumbnailURL: URL? = nil,
        topSongs: [Song] = [],
        albums: [Album] = [],
        playlists: [Playlist] = [],
        isSubscribed: Bool = false
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.description = description
        self.thumbnailURL = thumbnailURL
        self.topSongs = topSongs
        self.albums = albums
        self.playlists = playlists
        self.isSubscribed = isSubscribed
    }
}

enum HomeItem: Identifiable, Hashable, Sendable {
    case song(Song)
    case playlist(Playlist)
    case album(Album)
    case artist(Artist)

    var id: String {
        switch self {
        case let .song(song): "song-\(song.id)"
        case let .playlist(playlist): "playlist-\(playlist.id)"
        case let .album(album): "album-\(album.id)"
        case let .artist(artist): "artist-\(artist.id)"
        }
    }

    var title: String {
        switch self {
        case let .song(song): song.title
        case let .playlist(playlist): playlist.title
        case let .album(album): album.title
        case let .artist(artist): artist.name
        }
    }

    var subtitle: String {
        switch self {
        case let .song(song): song.artistsDisplay
        case let .playlist(playlist): playlist.subtitle ?? playlist.author ?? "Playlist"
        case let .album(album): [album.artistsDisplay, album.year].compactMap { $0 }.joined(separator: " • ")
        case let .artist(artist): artist.subtitle ?? "Artist"
        }
    }

    var thumbnailURL: URL? {
        switch self {
        case let .song(song): song.thumbnailURL
        case let .playlist(playlist): playlist.thumbnailURL
        case let .album(album): album.thumbnailURL
        case let .artist(artist): artist.thumbnailURL
        }
    }
}

struct HomeSection: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let items: [HomeItem]
    let isQuickPicks: Bool

    init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String? = nil,
        items: [HomeItem],
        isQuickPicks: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.items = items
        self.isQuickPicks = isQuickPicks
    }
}

struct HomeResponse: Sendable {
    let sections: [HomeSection]
    let continuationToken: String?
}

extension Song {
    /// The same song with its artist filled in.
    func by(_ artist: ArtistRef) -> Song {
        Song(id: self.id, videoId: self.videoId, title: self.title, artists: [artist], album: self.album, duration: self.duration,
             thumbnailURL: self.thumbnailURL, likeStatus: self.likeStatus)
    }
}

struct SearchResponse: Sendable {
    let songs: [Song]
    let albums: [Album]
    let artists: [Artist]
    let playlists: [Playlist]

    var isEmpty: Bool {
        self.songs.isEmpty && self.albums.isEmpty && self.artists.isEmpty && self.playlists.isEmpty
    }
}

enum ThumbnailURLHelper {
    static func upscale(_ url: URL?, size: Int = 544) -> URL? {
        guard let url else { return nil }
        let raw = url.absoluteString
        if raw.contains("lh3.googleusercontent.com") || raw.contains("yt3.ggpht.com") {
            let pattern = #"=w\d+-h\d+[^&\s]*"#
            if let range = raw.range(of: pattern, options: .regularExpression) {
                let replaced = raw.replacingCharacters(in: range, with: "=w\(size)-h\(size)-l90-rj")
                return URL(string: replaced) ?? url
            }
            if let sRange = raw.range(of: #"=s\d+[^&\s]*"#, options: .regularExpression) {
                let replaced = raw.replacingCharacters(in: sRange, with: "=s\(size)")
                return URL(string: replaced) ?? url
            }
        }
        return url
    }
}
