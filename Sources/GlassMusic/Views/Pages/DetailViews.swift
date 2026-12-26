import SwiftUI

/// An album or playlist. The page is printed in that record's own ink.
struct RecordPage: View {
    let playlist: Playlist
    let isAlbum: Bool
    let client: YTMusicClient
    @Environment(PlayerService.self) private var player
    @Environment(\.ink) private var recordInk
    @Environment(\.colorScheme) private var scheme

    @State private var loaded: Playlist?
    @State private var ownInk: Ink?
    @State private var ownScene: ArtScene?
    @Environment(\.scene) private var playingScene
    @State private var isLoading = true
    @State private var error: String?
    private let theme = ThemeManager.shared

    var body: some View {
        let record = self.loaded ?? self.playlist
        let ink = self.ownInk?.scheme(self.scheme) ?? self.recordInk
        Page("", showsBack: true) {
            RecordHeader(title: record.title, facts: self.facts(record), url: record.thumbnailURL ?? self.playlist.thumbnailURL,
                         localID: self.playlist.id.hasPrefix("local://") ? self.playlist.id : nil) {
                Group {
                    Button("Play", systemImage: "play.fill") { self.player.playQueue(record.songs) }.buttonStyle(.primary)
                    Button("Shuffle", systemImage: "shuffle") { self.player.playQueue(record.songs.shuffled()) }.buttonStyle(.quiet)
                }
                .disabled(record.songs.isEmpty)
            }
            if !record.songs.isEmpty {
                // Every song on an album has the same sleeve, so the list doesn't repeat it.
                TrackList(songs: record.songs, showsArt: !self.isAlbum)
            } else if self.isLoading {
                Text("Loading songs…").foregroundStyle(ink.dim)
            } else {
                Notice("Couldn't load the songs", self.error ?? "The list came back empty.") {
                    Button("Try Again") { Task { await self.load() } }.buttonStyle(.primary)
                }
            }
        }
        .environment(\.scene, self.ownScene ?? self.playingScene)
        .page(ink)
        .task(id: self.playlist.id) { await self.load() }
        .task(id: (self.loaded ?? self.playlist).thumbnailURL) {
            guard self.theme.colourFromArtwork, let url = (self.loaded ?? self.playlist).thumbnailURL else { return }
            await self.wear(url)
        }
    }

    private func wear(_ url: URL) async {
        let art = ThumbnailURLHelper.upscale(url)
        let mixed = await InkStore.shared.ink(for: art), scene = await InkStore.shared.scene(for: art)
        withAnimation(.easeOut(duration: 0.3)) { self.ownInk = mixed; self.ownScene = scene }
    }

    private func facts(_ record: Playlist) -> [String] {
        let seconds = record.songs.compactMap(\.duration).reduce(0, +)
        let minutes = Int(seconds / 60)
        let length = minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
        let count = record.songs.count
        let source = MusicSource(id: self.playlist.id)
        let credit = record.subtitle ?? self.playlist.subtitle ?? ""
        var facts = [credit.localizedCaseInsensitiveContains(source.title) ? credit : [credit, "from \(source.title)"].filter { !$0.isEmpty }.joined(separator: ", "), count == 0 ? "" : "\(count) \(count == 1 ? "song" : "songs")\(minutes > 0 ? ", \(length)" : "")"]
        facts.removeAll(where: \.isEmpty)
        return facts
    }

    private func load() async {
        self.isLoading = true
        self.error = nil
        defer { self.isLoading = false }
        do {
            self.loaded = try await MusicCatalog(client: self.client).record(self.playlist, isAlbum: self.isAlbum)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

/// Sleeve and title, side by side, with the title as large as it will go.
struct RecordHeader<Actions: View>: View {
    let title: String
    let facts: [String]
    let url: URL?
    var localID: String?
    var isArtist = false
    @ViewBuilder var actions: Actions
    @Environment(\.surface) private var surface
    @Environment(\.pageWidth) private var pageWidth

    var body: some View {
        let side = min(300, max(172, self.pageWidth * 0.37))
        HStack(alignment: .bottom, spacing: 24) {
            Group {
                let large = ThumbnailURLHelper.upscale(self.url, size: 1000)
                if self.isArtist {
                    Portrait(name: self.title, url: large)
                } else {
                    Sleeve(url: large, data: self.localID.flatMap { LocalLibraryStore.shared.artwork(for: $0) }, radius: 16)
                }
            }
            .frame(width: side, height: side)
            VStack(alignment: .leading, spacing: 14) {
                Text(self.title).font(.display(min(84, self.pageWidth * 0.12))).lineHeight(.multiple(factor: 1.0)).lineLimit(3).minimumScaleFactor(0.4)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(self.facts, id: \.self) { Text($0).lineLimit(3) }
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(self.surface.dim)
                HStack(spacing: 10) { self.actions }.padding(.top, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: side, alignment: .bottomLeading)
        }
    }
}

struct ArtistPage: View {
    let artist: Artist
    let client: YTMusicClient
    @Environment(PlayerService.self) private var player
    @Environment(\.ink) private var recordInk
    @Environment(\.colorScheme) private var scheme

    @State private var loaded: Artist?
    @State private var ownInk: Ink?
    @State private var ownScene: ArtScene?
    @Environment(\.scene) private var playingScene
    @State private var isLoading = true
    @State private var error: String?
    private let theme = ThemeManager.shared

    var body: some View {
        let artist = self.loaded ?? self.artist
        let ink = self.ownInk?.scheme(self.scheme) ?? self.recordInk
        Page("", showsBack: true) {
            RecordHeader(title: artist.name, facts: [artist.description ?? ""].filter { !$0.isEmpty },
                         url: artist.thumbnailURL ?? self.artist.thumbnailURL, isArtist: true) {
                Group {
                    Button("Play", systemImage: "play.fill") { self.player.playQueue(artist.topSongs) }.buttonStyle(.primary)
                    Button("Shuffle", systemImage: "shuffle") { self.player.playQueue(artist.topSongs.shuffled()) }.buttonStyle(.quiet)
                }
                .disabled(artist.topSongs.isEmpty)
            }
            if !artist.topSongs.isEmpty { Shelf(title: "Top songs") { TrackList(songs: artist.topSongs) } }
            if !artist.albums.isEmpty { Shelf(title: "Albums") { CoverRow(items: artist.albums.map { .album($0) }) } }
            if !artist.playlists.isEmpty { Shelf(title: "Playlists") { CoverRow(items: artist.playlists.map { .playlist($0) }) } }
            if artist.topSongs.isEmpty, artist.albums.isEmpty {
                if self.isLoading {
                    Text("Loading…").foregroundStyle(ink.dim)
                } else {
                    Notice("Nothing to show for this artist", self.error ?? "No songs or albums are listed.") {
                        Button("Try Again") { Task { await self.load() } }.buttonStyle(.primary)
                    }
                }
            }
        }
        .environment(\.scene, self.ownScene ?? self.playingScene)
        .page(ink)
        .task(id: self.artist.id) { await self.load() }
        .task(id: (self.loaded ?? self.artist).thumbnailURL) {
            guard self.theme.colourFromArtwork, let url = (self.loaded ?? self.artist).thumbnailURL else { return }
            let art = ThumbnailURLHelper.upscale(url)
            let mixed = await InkStore.shared.ink(for: art), scene = await InkStore.shared.scene(for: art)
            withAnimation(.easeOut(duration: 0.3)) { self.ownInk = mixed; self.ownScene = scene }
        }
    }

    private func load() async {
        self.isLoading = true
        self.error = nil
        defer { self.isLoading = false }
        do {
            self.loaded = try await MusicCatalog(client: self.client).artist(self.artist)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
