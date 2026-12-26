import Foundation
@preconcurrency import MusicKit
import Observation
import OSLog

/// Apple Music through Apple's official MusicKit and Apple Music API. Everything is mapped to
/// GlassMusic's own models, so pages and the queue don't care which service an item came from.
///
/// Outside the code this needs the **MusicKit** app service on the App ID, signing with that team
/// (ad-hoc builds can't get a developer token) and `NSAppleMusicUsageDescription`. Playback needs
/// a subscription. The audio is protected, so the equalizer and speed don't apply to it.
@MainActor
@Observable
final class AppleMusicService {
    static let shared = AppleMusicService()
    nonisolated static let prefix = "applemusic://"
    nonisolated static let log = Logger(subsystem: "com.glassmusic.app", category: "AppleMusic")

    private(set) var authorization: MusicAuthorization.Status = MusicAuthorization.currentStatus
    private(set) var canPlayCatalog = false
    /// False until the first check finishes, so subscribers never see a "subscription needed" note.
    private(set) var subscriptionKnown = false
    private(set) var lastError: String?
    /// Apple holds back your library until its privacy notice is accepted in the Music app.
    private(set) var needsPrivacyNotice = false
    @ObservationIgnored private var subscriptionTask: Task<Void, Never>?
    @ObservationIgnored private var storefrontCode: String?
    @ObservationIgnored private var renewal: Task<Bool, Never>?
    /// MusicKit's own songs, needed for playback, kept from whatever page listed them.
    @ObservationIgnored private var playable: [String: MusicKit.Song] = [:]

    var isAuthorized: Bool { self.authorization == .authorized }
    var isRefused: Bool { self.authorization == .denied || self.authorization == .restricted }

    private init() {}

    func requestAccess() async {
        self.authorization = await MusicAuthorization.request()
        await self.refreshSubscription()
    }

    func refreshSubscription() async {
        guard self.isAuthorized else { return }
        do {
            self.canPlayCatalog = try await MusicSubscription.current.canPlayCatalogContent
            self.subscriptionKnown = true
            self.lastError = nil
        } catch {
            self.lastError = Self.describe(error)
        }
        guard self.subscriptionTask == nil else { return }
        self.subscriptionTask = Task { [weak self] in
            for await subscription in MusicSubscription.subscriptionUpdates {
                self?.canPlayCatalog = subscription.canPlayCatalogContent
                self?.subscriptionKnown = true
            }
        }
    }

    private static func isPrivacyNotice(_ error: Error) -> Bool {
        String(reflecting: error).localizedCaseInsensitiveContains("privacyAcknowledgementRequired")
    }

    static func describe(_ error: Error) -> String {
        if Self.isPrivacyNotice(error) { return "Open the Music app once and accept Apple's privacy notice, then try again." }
        let text = error.localizedDescription
        if text.localizedCaseInsensitiveContains("developer token") {
            return "Apple Music isn't available in this build. It must be signed with a team that has MusicKit enabled."
        }
        return text
    }

    // MARK: - Requests

    enum ServiceError: LocalizedError {
        case notConnected, empty, server(Int)
        var errorDescription: String? {
            switch self {
            case .notConnected: "Connect Apple Music first."
            case .empty: "There are no Apple Music songs to save."
            case let .server(code): "Apple Music returned an error (\(code))."
            }
        }
    }

    private func data(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        guard self.isAuthorized else { throw ServiceError.notConnected }
        guard let url = URL(string: "https://api.music.apple.com" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            var response = try await MusicDataRequest(urlRequest: request).response()
            if response.urlResponse.statusCode == 401, await self.renewToken() {
                response = try await MusicDataRequest(urlRequest: request).response()
            }
            guard (200 ..< 300).contains(response.urlResponse.statusCode) else { throw ServiceError.server(response.urlResponse.statusCode) }
            if self.needsPrivacyNotice, path.contains("/me/") { self.needsPrivacyNotice = false }
            return response.data
        } catch {
            if Self.isPrivacyNotice(error) { self.needsPrivacyNotice = true }
            if !Task.isCancelled { Self.log.error("\(method, privacy: .public) \(url.path, privacy: .public) failed: \(String(reflecting: error), privacy: .public)") }
            throw error
        }
    }

    /// macOS caches the developer token and can hand out one Apple no longer accepts, for example
    /// after the app is signed again. Asked for once per launch.
    private func renewToken() async -> Bool {
        if let renewal { return await renewal.value }
        let task = Task { () -> Bool in
            do {
                let token = try await MusicDataRequest.tokenProvider.developerToken(options: .ignoreCache)
                _ = try? await MusicDataRequest.tokenProvider.userToken(for: token, options: .ignoreCache)
                Self.log.notice("Renewed the Apple Music token")
                return true
            } catch {
                Self.log.error("Token renewal failed: \(String(reflecting: error), privacy: .public)")
                return false
            }
        }
        self.renewal = task
        return await task.value
    }

    private func page(_ path: String) async throws -> AMPage {
        let data = try await self.data(path)
        self.remember(data)
        return try JSONDecoder().decode(AMPage.self, from: data)
    }

    /// Follows `next` links until `max` items have arrived.
    private func all(_ path: String, max: Int) async throws -> [AMResource] {
        var items: [AMResource] = []
        var next: String? = path
        while let current = next, items.count < max, !Task.isCancelled {
            let page: AMPage
            do { page = try await self.page(current) } catch where !items.isEmpty { break }
            items += page.data
            // Apple's next links drop the original limit and include.
            next = page.next.map { link in
                let extra = path.split(separator: "?").dropFirst().first.map(String.init) ?? ""
                return extra.isEmpty ? link : link + (link.contains("?") ? "&" : "?") + extra
            }
        }
        return items
    }

    /// Song lists double as MusicKit songs, which saves a lookup when one is played.
    private func remember(_ data: Data) {
        struct Songs: Decodable {
            struct Item: Decodable {
                let song: MusicKit.Song?
                init(from decoder: Decoder) throws { self.song = try? MusicKit.Song(from: decoder) }
            }
            let data: [Item]
        }
        guard let list = try? JSONDecoder().decode(Songs.self, from: data) else { return }
        for song in list.data.compactMap(\.song) { self.playable[song.id.rawValue] = song }
    }

    private func catalog() async -> String {
        if let storefrontCode { return "/v1/catalog/\(storefrontCode)" }
        let code = try? await MusicDataRequest.currentCountryCode
        self.storefrontCode = code
        return "/v1/catalog/\(code ?? "us")"
    }

    nonisolated static func rawID(_ id: String) -> String {
        id.hasPrefix(Self.prefix) ? String(id.dropFirst(Self.prefix.count)) : id
    }

    /// Library items are `i.` songs, `l.` albums, `p.` playlists and `r.` artists.
    private nonisolated static func isLibrary(_ id: String) -> Bool {
        ["i.", "l.", "p.", "r."].contains { id.hasPrefix($0) }
    }

    // MARK: - Playback lookups

    func playableSong(for song: Song) async throws -> MusicKit.Song {
        let id = Self.rawID(song.videoId)
        if let hit = self.playable[id] { return hit }
        _ = try await self.page(Self.isLibrary(id) ? "/v1/me/library/songs/\(id)" : "\(await self.catalog())/songs/\(id)")
        if let hit = self.playable[id] { return hit }
        throw ServiceError.server(404)
    }

    func station(id: String) async throws -> MusicKit.Station {
        struct Stations: Decodable { let data: [MusicKit.Station] }
        let data = try await self.data("\(await self.catalog())/stations/\(Self.rawID(id))")
        guard let station = try JSONDecoder().decode(Stations.self, from: data).data.first else { throw ServiceError.server(404) }
        return station
    }

    /// The endless station Apple builds around a song.
    func station(from song: Song) async -> Song? {
        var id = Self.rawID(song.videoId)
        if Self.isLibrary(id) {
            guard let match = try? await self.page("/v1/me/library/songs/\(id)/catalog").data.first else { return nil }
            id = match.id
        }
        let songs = try? await self.page("\(await self.catalog())/songs/\(id)?include=station").data
        return songs?.first?.relationships?["station"]?.data?.first?.song
    }

    /// First artist and photo for each song, by the song's full ID.
    func credits(for ids: [String]) async -> [String: ArtistCredits.Credit] {
        // Library songs borrow the credit of the catalog song behind them.
        var catalogID: [String: String] = [:]
        for id in ids where !Self.isLibrary(Self.rawID(id)) { catalogID[id] = Self.rawID(id) }
        let library = ids.map(Self.rawID).filter(Self.isLibrary)
        for start in stride(from: 0, to: library.count, by: 100) {
            let batch = library[start ..< min(start + 100, library.count)].joined(separator: ",")
            for song in (try? await self.page("/v1/me/library/songs?ids=\(batch)&include=catalog").data) ?? [] {
                catalogID[Self.prefix + song.id] = song.relationships?["catalog"]?.data?.first?.id
            }
        }
        var credits: [String: ArtistCredits.Credit] = [:]
        let wanted = Array(Set(catalogID.values)), catalog = await self.catalog()
        for start in stride(from: 0, to: wanted.count, by: 100) {
            let batch = wanted[start ..< min(start + 100, wanted.count)].joined(separator: ",")
            for song in (try? await self.page("\(catalog)/songs?ids=\(batch)&include=artists").data) ?? [] {
                guard let artist = song.relationships?["artists"]?.data?.first?.attributes, let name = artist.name else { continue }
                credits[song.id] = .init(name: name, photo: artist.artwork?.url(800))
            }
        }
        return catalogID.compactMapValues { credits[$0] }
    }

    /// What to play after a song started on its own: more by the same artist.
    func more(like song: Song) async -> [Song] {
        var id = Self.rawID(song.videoId)
        if Self.isLibrary(id) {
            guard let match = try? await self.page("/v1/me/library/songs/\(id)/catalog").data.first else { return [] }
            id = match.id
        }
        guard let artist = try? await self.page("\(await self.catalog())/songs/\(id)?include=artists").data.first?.relationships?["artists"]?.data?.first,
              let songs = try? await self.page("\(await self.catalog())/artists/\(artist.id)/view/top-songs?limit=30").data.compactMap(\.song)
        else { return [] }
        var seen = Set([song.videoId, Self.prefix + id])
        return songs.filter { seen.insert($0.videoId).inserted && $0.title != song.title }
    }

    // MARK: - Search

    func search(_ term: String) async throws -> SearchResponse {
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "term", value: term), URLQueryItem(name: "limit", value: "25"),
                            URLQueryItem(name: "types", value: "songs,albums,artists,playlists")]
        let data = try await self.data("\(await self.catalog())/search?\(query.percentEncodedQuery ?? "")")
        let results = try JSONDecoder().decode(AMSearch.self, from: data).results
        return SearchResponse(songs: results["songs"]?.data.compactMap(\.song) ?? [], albums: results["albums"]?.data.compactMap(\.album) ?? [],
                              artists: results["artists"]?.data.compactMap(\.artist) ?? [], playlists: results["playlists"]?.data.compactMap(\.playlist) ?? [])
    }

    // MARK: - Home and new music

    /// Apple's picks for you, what you played lately, then the charts. Each part may fail alone.
    func home() async throws -> [HomeSection] {
        async let picks = self.page("/v1/me/recommendations?limit=10")
        async let recent = try? self.page("/v1/me/recent/played?limit=10")
        async let charts = try? self.charts()
        var sections: [HomeSection] = []
        var failure: Error?
        do {
            sections = try await picks.data.compactMap { pick in
                let items = pick.relationships?["contents"]?.data?.compactMap(\.item) ?? []
                return items.isEmpty ? nil : HomeSection(id: "am-\(pick.id)", title: pick.attributes?.title?.stringForDisplay ?? "Made for you", items: items)
            }
        } catch { failure = error }
        if let items = await recent?.data.compactMap(\.item), !items.isEmpty {
            sections.removeAll { $0.title.caseInsensitiveCompare("Recently Played") == .orderedSame }
            sections.insert(HomeSection(id: "am-recent", title: "Jump back in", items: items), at: min(1, sections.count))
        }
        sections += await charts ?? []
        if sections.isEmpty, let failure { throw failure }
        return sections
    }

    func charts(genre: String? = nil) async throws -> [HomeSection] {
        let data = try await self.data("\(await self.catalog())/charts?types=songs,albums,playlists&limit=24" + (genre.map { "&genre=\($0)" } ?? ""))
        let results = try JSONDecoder().decode(AMCharts.self, from: data).results
        return ["songs", "albums", "playlists"].compactMap { kind in
            guard let chart = results[kind]?.first else { return nil }
            let items = chart.data.compactMap(\.item)
            return items.isEmpty ? nil : HomeSection(id: "am-chart-\(genre ?? "")-\(kind)", title: chart.name, items: items, isQuickPicks: kind == "songs")
        }
    }

    struct Genre: Identifiable, Hashable, Sendable { let id: String; let name: String }

    func genres() async -> [Genre] {
        ((try? await self.page("\(await self.catalog())/genres?limit=100"))?.data ?? []).compactMap { item in
            guard let name = item.attributes?.name, name.caseInsensitiveCompare("Music") != .orderedSame else { return nil }
            return Genre(id: item.id, name: name)
        }
    }

    // MARK: - Radio

    func liveStations() async -> [Song] {
        let catalog = await self.catalog()
        async let mine = try? self.page("\(catalog)/stations?filter[identity]=personal")
        async let live = try? self.page("\(catalog)/stations?filter[featured]=apple-music-live-radio")
        return (await mine?.data ?? []).compactMap(\.song) + (await live?.data ?? []).compactMap(\.song)
    }

    func stationGenres() async -> [Genre] {
        ((try? await self.page("\(await self.catalog())/station-genres?limit=100"))?.data ?? []).compactMap { item in
            item.attributes?.name.map { Genre(id: item.id, name: $0) }
        }
    }

    func stations(in genre: Genre) async -> [Song] {
        ((try? await self.page("\(await self.catalog())/station-genres/\(genre.id)/stations?limit=25"))?.data ?? []).compactMap(\.song)
    }

    // MARK: - Library

    func libraryPlaylists() async throws -> [Playlist] { try await self.all("/v1/me/library/playlists?limit=100", max: 500).compactMap(\.playlist) }
    func libraryAlbums() async throws -> [Album] { try await self.all("/v1/me/library/albums?limit=100", max: 1000).compactMap(\.album) }
    func librarySongs() async throws -> [Song] { try await self.all("/v1/me/library/songs?limit=100", max: 2000).compactMap(\.song) }
    /// Library artists have no photo of their own, so the matching catalog artist comes along.
    func libraryArtists() async throws -> [Artist] {
        try await self.all("/v1/me/library/artists?limit=100&include=catalog", max: 1000).compactMap(\.artist)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func recentlyAdded() async -> [HomeItem] {
        ((try? await self.all("/v1/me/library/recently-added?limit=25", max: 50)) ?? []).compactMap(\.item)
    }

    // MARK: - Records and artists

    func album(id: String, title: String) async throws -> Playlist {
        let raw = Self.rawID(id)
        let path = Self.isLibrary(raw) ? "/v1/me/library/albums/\(raw)" : "\(await self.catalog())/albums/\(raw)"
        async let details = try? self.page(path).data.first
        let songs = try await self.all("\(path)/tracks?limit=100", max: 300).compactMap(\.song)
        let info = await details?.attributes
        return Playlist(id: id, title: info?.name ?? title,
                        subtitle: [info?.artistName, info?.releaseDate.map { String($0.prefix(4)) }].compactMap { $0 }.joined(separator: ", "),
                        thumbnailURL: info?.artwork?.url(), songs: songs)
    }

    func playlist(id: String, title: String) async throws -> Playlist {
        let raw = Self.rawID(id)
        let path = Self.isLibrary(raw) ? "/v1/me/library/playlists/\(raw)" : "\(await self.catalog())/playlists/\(raw)"
        async let details = try? self.page(path).data.first
        let songs = try await self.all("\(path)/tracks?limit=100", max: 2000).compactMap(\.song)
        let info = await details?.attributes
        return Playlist(id: id, title: info?.name ?? title, subtitle: info?.curatorName ?? "Apple Music playlist",
                        thumbnailURL: info?.artwork?.url(), songs: songs)
    }

    func artist(id: String, name: String) async throws -> Artist {
        var raw = Self.rawID(id)
        var owned: [Album] = []
        if Self.isLibrary(raw) {
            owned = ((try? await self.page("/v1/me/library/artists/\(raw)/albums?limit=100"))?.data ?? []).compactMap(\.album)
            guard let match = try? await self.page("/v1/me/library/artists/\(raw)/catalog").data.first else {
                return Artist(id: id, name: name, albums: owned)
            }
            raw = match.id
        }
        let page = try await self.page("\(await self.catalog())/artists/\(raw)?views=top-songs,full-albums,featured-playlists")
        guard let artist = page.data.first else { throw ServiceError.server(404) }
        func view(_ key: String) -> [AMResource] { artist.views?[key]?.data ?? [] }
        var seen = Set(owned.map { $0.title.lowercased() })
        return Artist(id: id, name: artist.attributes?.name ?? name, thumbnailURL: artist.attributes?.artwork?.url(),
                      topSongs: view("top-songs").compactMap(\.song),
                      albums: owned + view("full-albums").compactMap(\.album).filter { seen.insert($0.title.lowercased()).inserted },
                      playlists: view("featured-playlists").compactMap(\.playlist))
    }

    /// Finds the catalog page of an artist or album that a song only names.
    func find(artist name: String) async -> Artist? {
        (try? await self.search(name))?.artists.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    // MARK: - Changes to the account

    func addToLibrary(_ song: Song) async throws {
        let id = Self.rawID(song.videoId)
        guard !Self.isLibrary(id) else { return }
        _ = try await self.data("/v1/me/library?ids%5Bsongs%5D=\(id)", method: "POST")
    }

    func createPlaylist(title: String, songs: [Song]) async throws -> Int {
        let tracks = songs.filter { $0.source == .appleMusic && !$0.isAppleStation }.map { song -> [String: String] in
            let id = Self.rawID(song.videoId)
            return ["id": id, "type": Self.isLibrary(id) ? "library-songs" : "songs"]
        }
        guard !tracks.isEmpty else { throw ServiceError.empty }
        let body: [String: Any] = ["attributes": ["name": title], "relationships": ["tracks": ["data": tracks]]]
        _ = try await self.data("/v1/me/library/playlists", method: "POST", body: JSONSerialization.data(withJSONObject: body))
        return tracks.count
    }

    func setLoved(_ song: Song, _ loved: Bool) async throws {
        let id = Self.rawID(song.videoId)
        let path = "/v1/me/ratings/\(Self.isLibrary(id) ? "library-songs" : "songs")/\(id)"
        if loved {
            let body = try JSONSerialization.data(withJSONObject: ["type": "rating", "attributes": ["value": 1]] as [String: Any])
            _ = try await self.data(path, method: "PUT", body: body)
        } else {
            _ = try await self.data(path, method: "DELETE")
        }
    }
}

// MARK: - Apple Music API shapes

struct AMPage: Decodable, Sendable { let data: [AMResource]; let next: String? }
struct AMSearch: Decodable, Sendable { let results: [String: AMPage] }
struct AMCharts: Decodable, Sendable {
    struct Chart: Decodable, Sendable { let name: String; let data: [AMResource] }
    let results: [String: [Chart]]
}

struct AMResource: Decodable, Sendable {
    struct Artwork: Decodable, Sendable {
        let url: String?
        func url(_ size: Int = 600) -> URL? {
            guard let url else { return nil }
            return URL(string: url.replacingOccurrences(of: "{w}", with: "\(size)").replacingOccurrences(of: "{h}", with: "\(size)")
                .replacingOccurrences(of: "{f}", with: "jpg").replacingOccurrences(of: "{c}", with: "bb"))
        }
    }
    struct Title: Decodable, Sendable { let stringForDisplay: String? }
    struct Attributes: Decodable, Sendable {
        let name: String?
        let title: Title?
        let artistName: String?
        let albumName: String?
        let curatorName: String?
        let releaseDate: String?
        let durationInMillis: Double?
        let artwork: Artwork?
    }
    struct Related: Decodable, Sendable { let data: [AMResource]? }

    let id: String
    let type: String
    let attributes: Attributes?
    let relationships: [String: Related]?
    let views: [String: Related]?

    private var key: String { AppleMusicService.prefix + self.id }

    var song: Song? {
        guard let info = self.attributes, let name = info.name else { return nil }
        switch self.type {
        case "songs", "library-songs":
            return Song(videoId: self.key, title: name, artists: info.artistName.map { [ArtistRef(id: nil, name: $0)] } ?? [],
                        album: info.albumName.map { AlbumRef(id: nil, title: $0) }, duration: info.durationInMillis.map { $0 / 1000 },
                        thumbnailURL: info.artwork?.url())
        case "stations":
            return Song(videoId: self.key, title: name, artists: [ArtistRef(id: nil, name: "Apple Music station")], thumbnailURL: info.artwork?.url())
        default: return nil
        }
    }

    var album: Album? {
        guard self.type == "albums" || self.type == "library-albums", let info = self.attributes, let name = info.name else { return nil }
        return Album(id: self.key, title: name, artists: info.artistName.map { [ArtistRef(id: nil, name: $0)] } ?? [],
                     year: info.releaseDate.map { String($0.prefix(4)) }, thumbnailURL: info.artwork?.url())
    }

    var playlist: Playlist? {
        guard self.type == "playlists" || self.type == "library-playlists", let info = self.attributes, let name = info.name else { return nil }
        return Playlist(id: self.key, title: name, subtitle: info.curatorName ?? "Playlist", thumbnailURL: info.artwork?.url())
    }

    var artist: Artist? {
        guard self.type == "artists" || self.type == "library-artists", let info = self.attributes, let name = info.name else { return nil }
        let photo = info.artwork ?? self.relationships?["catalog"]?.data?.first?.attributes?.artwork
        return Artist(id: self.key, name: name, subtitle: "Artist", thumbnailURL: photo?.url())
    }

    var item: HomeItem? {
        if let song { return .song(song) }
        if let album { return .album(album) }
        if let playlist { return .playlist(playlist) }
        return self.artist.map { .artist($0) }
    }
}
