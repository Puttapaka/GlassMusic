import Foundation

/// Opens an album, playlist or artist from whichever service it belongs to.
@MainActor
struct MusicCatalog {
    let client: YTMusicClient
    private var apple: AppleMusicService { .shared }
    private var files: LocalLibraryStore { .shared }

    func record(_ record: Playlist, isAlbum: Bool) async throws -> Playlist {
        switch MusicSource(id: record.id) {
        case .appleMusic:
            isAlbum ? try await self.apple.album(id: record.id, title: record.title) : try await self.apple.playlist(id: record.id, title: record.title)
        case .files:
            self.files.album(id: record.id) ?? record
        default:
            isAlbum ? try await self.client.getAlbum(id: record.id, title: record.title) : try await self.client.getPlaylist(id: record.id, title: record.title)
        }
    }

    func artist(_ artist: Artist) async throws -> Artist {
        switch MusicSource(id: artist.id) {
        case .appleMusic: try await self.apple.artist(id: artist.id, name: artist.name)
        case .files: self.files.artist(named: artist.name) ?? artist
        default: try await self.client.getArtist(id: artist.id, name: artist.name)
        }
    }

    func songs(in item: HomeItem) async throws -> [Song] {
        switch item {
        case let .song(song): [song]
        case let .playlist(playlist): try await self.record(playlist, isAlbum: false).songs
        case let .album(album): try await self.record(Playlist(id: album.id, title: album.title), isAlbum: true).songs
        case let .artist(artist): try await self.artist(artist).topSongs
        }
    }

    /// Songs from Apple Music name their artist without saying which page is theirs.
    func artist(of song: Song) async -> Artist? {
        guard let ref = song.artists.first else { return nil }
        if let id = ref.id, id.hasPrefix("UC") { return Artist(id: id, name: ref.name) }
        switch song.source {
        case .appleMusic:
            // “The Weeknd & Playboi Carti” is one credit, so the page is the first artist's.
            await ArtistCredits.shared.look(up: [song])
            return await self.apple.find(artist: ArtistCredits.shared.name(for: song))
        case .files: return self.files.artist(named: ref.name)
        case .youtubeMusic:
            let found = try? await self.client.search(query: ref.name, params: SearchView.Filter.artists.searchParam).artists
            return found?.first { $0.name.localizedCaseInsensitiveCompare(ref.name) == .orderedSame }
        case .radio: return nil
        }
    }
}

// MARK: - Albums and artists in your files

extension LocalLibraryStore {
    static func albumID(_ track: LocalTrack) -> String { "local://album/\(track.album.lowercased())" }

    private static func hasAlbum(_ track: LocalTrack) -> Bool { !track.album.isEmpty && track.album != "Local Files" }

    var albums: [Album] {
        Dictionary(grouping: self.tracks.filter(Self.hasAlbum), by: Self.albumID).map { id, tracks in
            let artists = Set(tracks.map(\.artist))
            return Album(id: id, title: tracks[0].album, artists: [ArtistRef(id: nil, name: artists.count == 1 ? tracks[0].artist : "Various Artists")])
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var artists: [Artist] {
        Set(self.tracks.map(\.artist)).filter { !$0.isEmpty && $0 != "Unknown Artist" }
            .map { Artist(id: "local://artist/\($0.lowercased())", name: $0, subtitle: "Artist") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func album(id: String) -> Playlist? {
        let tracks = self.tracks.filter { Self.hasAlbum($0) && Self.albumID($0) == id }
        guard let first = tracks.first else { return nil }
        return Playlist(id: id, title: first.album, subtitle: Set(tracks.map(\.artist)).count == 1 ? first.artist : "Various Artists", songs: tracks.map { $0.toSong() })
    }

    func artist(named name: String) -> Artist? {
        let tracks = self.tracks.filter { $0.artist.localizedCaseInsensitiveCompare(name) == .orderedSame }
        guard !tracks.isEmpty else { return nil }
        let ids = Set(tracks.map(Self.albumID))
        return Artist(id: "local://artist/\(name.lowercased())", name: tracks[0].artist, topSongs: tracks.map { $0.toSong() },
                      albums: self.albums.filter { ids.contains($0.id) })
    }

    /// Artwork for a file, or for the first song of an album made of files.
    func artwork(for id: String) -> Data? {
        let track = id.hasPrefix("local://album/") ? self.tracks.first { Self.hasAlbum($0) && Self.albumID($0) == id } : self.tracks.first { $0.stableVideoId == id }
        return track.flatMap { self.artworkData(for: $0) }
    }

    func search(_ term: String) -> SearchResponse {
        func has(_ text: String) -> Bool { text.localizedStandardContains(term) }
        return SearchResponse(songs: self.tracks.filter { has($0.title) || has($0.artist) || has($0.album) }.prefix(50).map { $0.toSong() },
                              albums: self.albums.filter { has($0.title) || has($0.artistsDisplay) },
                              artists: self.artists.filter { has($0.name) }, playlists: [])
    }
}

extension PlayerService {
    func addToAppleLibrary(_ song: Song) {
        Task {
            do {
                try await AppleMusicService.shared.addToLibrary(song)
                NotificationCenter.default.post(name: .glassMusicLibraryDidChange, object: nil)
            } catch { self.localPlaybackError = "Couldn't add “\(song.title)” to your library. \(error.localizedDescription)" }
        }
    }
}
