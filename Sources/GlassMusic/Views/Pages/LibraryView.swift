import SwiftUI

/// Everything you keep, whichever service it came from. Files has its own view but shares the same header.
struct LibraryView: View {
    @Binding var tab: NavigationItem
    let client: YTMusicClient
    let signIn: () -> Void

    @Environment(AuthService.self) private var auth
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface

    /// Playlists, albums or artists, depending on the tab.
    @State private var items: [HomeItem] = []
    /// What each tab showed last, so it is there at once next time while it refreshes.
    private struct Shelf { var items: [HomeItem]; var songs: [Song] }
    @MainActor private static var kept: [String: Shelf] = [:]
    @State private var request = 0
    @State private var songs: [Song] = []
    @State private var source: MusicSource?
    @State private var find = ""
    private let apple = AppleMusicService.shared
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var pendingDelete: Playlist?
    @State private var note: String?

    var body: some View {
        Page("Library") {
            if !self.items.isEmpty || !self.songs.isEmpty { InkField(prompt: "Find in library", text: self.$find).frame(width: 190) }
        } content: {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    TabScroll { TextTabs(items: NavigationItem.libraryTabs, selection: self.$tab) }
                    if self.present.count > 1 {
                        TabScroll {
                            TextTabs(items: [(nil, "All")] + self.present.map { ($0, $0.title) }, selection: self.$source, size: 12,
                                     symbols: Dictionary(uniqueKeysWithValues: self.present.map { ($0, $0.symbol) }))
                        }
                    }
                }
                if let note { Text(note).font(.system(size: 13)).foregroundStyle(self.surface.dim) }
                self.content
            }
        }
        .confirmationDialog("Delete “\(self.pendingDelete?.title ?? "")”?",
                            isPresented: Binding(get: { self.pendingDelete != nil }, set: { if !$0 { self.pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                guard let playlist = self.pendingDelete else { return }
                self.pendingDelete = nil
                Task { await self.deletePlaylist(playlist) }
            }
        } message: {
            Text("This permanently deletes the playlist from your YouTube Music account.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .glassMusicLibraryDidChange)) { _ in
            guard [.library, .songs, .albums].contains(self.tab) else { return }
            Task {
                // YouTube takes a moment before a new playlist shows up in the library feed.
                try? await Task.sleep(for: .seconds(1.5))
                await self.load()
            }
        }
        .onChange(of: self.tab) { _, _ in self.isLoading = true; self.songs = []; self.items = []; self.source = nil; self.find = ""; self.note = nil }
        .task(id: "\(self.apple.isAuthorized)-\(self.auth.isLoggedIn)-\(self.tab)-\(self.player.likedSongsVersion)-\(self.player.historyVersion)") { await self.load() }
    }

    /// Sources that have something on this tab, in a fixed order.
    private var present: [MusicSource] {
        let found = Set(self.items.map(\.source) + self.songs.map(\.source))
        return MusicSource.allCases.filter(found.contains)
    }

    private func matches(_ title: String, _ detail: String) -> Bool {
        let term = self.find.trimmingCharacters(in: .whitespaces)
        return term.isEmpty || title.localizedStandardContains(term) || detail.localizedStandardContains(term)
    }

    @ViewBuilder
    private var content: some View {
        let songs = self.songs.filter { (self.source == nil || $0.source == self.source) && self.matches($0.title, $0.artistsDisplay) }
        let items = self.items.filter { (self.source == nil || $0.source == self.source) && self.matches($0.title, $0.subtitle) }
        if !items.isEmpty {
            CoverGrid(items: items, minimum: self.tab == .artists ? 128 : 156) { item in
                Cover(item: item, size: nil).contextMenu {
                    if case let .playlist(playlist) = item, item.source == .youtubeMusic, YTMusicClient.isDeletablePlaylistId(playlist.id) {
                        Button("Delete Playlist…", systemImage: "trash", role: .destructive) { self.pendingDelete = playlist }
                    }
                }
            }
        } else if !songs.isEmpty {
            HStack(spacing: 10) {
                Button("Play", systemImage: "play.fill") { self.play(songs) }.buttonStyle(.primary)
                Button("Shuffle", systemImage: "shuffle") { self.play(songs.shuffled()) }.buttonStyle(.quiet)
            }
            LazyVStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                    SongRow(song: song, number: index + 1) { self.play(songs, from: song) }
                }
            }
            .padding(.horizontal, -8)
        } else if !self.items.isEmpty || !self.songs.isEmpty {
            Notice("No matches", "Nothing here matches “\(self.find)”.")
        } else if self.isLoading {
            LoadingShelf()
        } else if let errorMessage {
            Notice("Couldn't load your library", errorMessage) {
                Button("Try Again") { Task { await self.load() } }.buttonStyle(.primary)
            }
        } else {
            self.empty
        }
        if !self.isLoading, self.tab != .history { self.connect }
    }

    @ViewBuilder
    private var empty: some View {
        switch self.tab {
        case .history: Notice("Nothing played yet", "Songs show up here as you play them.")
        case .likedMusic: Notice("No liked songs yet", "Press ⌘L while a song plays to keep it here.")
        case .library: Notice("No playlists yet", "Save the queue as a playlist from the Up Next menu, or make one in Apple Music or YouTube Music.")
        default: Notice("No \(self.tab.rawValue) yet", "They come from your Apple Music library and the files on this Mac.")
        }
    }

    /// Accounts that would add to this tab.
    @ViewBuilder
    private var connect: some View {
        HStack(spacing: 10) {
            if !self.apple.isAuthorized, !self.apple.isRefused {
                Button("Connect Apple Music") { Task { await self.apple.requestAccess() } }.buttonStyle(.quiet)
            }
            if AppEdition.includesYouTube, !self.auth.isLoggedIn, self.tab == .library || self.tab == .likedMusic {
                Button("Sign In to YouTube Music", action: self.signIn).buttonStyle(.quiet)
            }
        }
    }

    /// History and likes can mix YouTube, local and Apple Music songs; replayHistory picks the right player.
    private func play(_ songs: [Song], from song: Song? = nil) {
        guard let first = song ?? songs.first else { return }
        Task { self.note = await self.player.replayHistory(first, from: songs) }
    }

    private func deletePlaylist(_ playlist: Playlist) async {
        do {
            try await self.client.deletePlaylist(playlistId: playlist.id)
            withAnimation { self.items.removeAll { $0.id == HomeItem.playlist(playlist).id } }
            self.note = "Deleted \"\(playlist.title)\"."
        } catch {
            self.note = "Couldn't delete \"\(playlist.title)\": \(error.localizedDescription)"
        }
    }

    private func load() async {
        let tab = self.tab, signedIn = self.auth.isLoggedIn, hasApple = self.apple.isAuthorized
        let key = "\(tab.rawValue)-\(signedIn)-\(hasApple)"
        self.request += 1
        let request = self.request
        /// Only the newest load may touch the page: a tab you left can finish after the one you opened.
        func isCurrent() -> Bool { request == self.request && tab == self.tab && !Task.isCancelled }
        if self.items.isEmpty, self.songs.isEmpty, let kept = Self.kept[key] { (self.items, self.songs) = (kept.items, kept.songs) }
        if self.songs.isEmpty {
            // This Mac's own list is there already; the account's part joins it.
            if tab == .history { self.songs = self.player.recentHistory }
            if tab == .likedMusic { self.songs = self.player.mergeLikedSongs(remote: []) }
        }
        self.isLoading = self.items.isEmpty && self.songs.isEmpty
        self.errorMessage = nil
        var failure: Error?
        /// One service failing shouldn't empty the shelf for the others.
        func attempt<T>(_ wanted: Bool, _ work: () async throws -> [T]) async -> [T] {
            guard wanted else { return [] }
            do { return try await work() } catch { failure = error; return [] }
        }
        let library = LocalLibraryStore.shared
        var items: [HomeItem] = [], songs: [Song] = []
        switch tab {
        case .library:
            items = await attempt(hasApple) { try await self.apple.libraryPlaylists() }.map { .playlist($0) }
            items += await attempt(signedIn) { try await self.client.getLibraryPlaylists() }.map { .playlist($0) }
        case .albums:
            items = await attempt(hasApple) { try await self.apple.libraryAlbums() }.map { .album($0) } + library.albums.map { .album($0) }
        case .artists:
            items = await attempt(hasApple) { try await self.apple.libraryArtists() }.map { .artist($0) } + library.artists.map { .artist($0) }
        case .songs:
            songs = await attempt(hasApple) { try await self.apple.librarySongs() } + library.tracks.map { $0.toSong() }
        case .likedMusic:
            songs = self.player.mergeLikedSongs(remote: await attempt(signedIn) { try await self.client.getLikedMusic().songs })
        default:
            songs = self.mergeHistorySongs(remote: await attempt(signedIn) { try await self.client.getHistory() })
        }
        guard isCurrent() else { return }
        self.isLoading = false
        if let failure, items.isEmpty, songs.isEmpty {
            // Something from last time beats an error page.
            if self.items.isEmpty, self.songs.isEmpty { self.errorMessage = AppleMusicService.describe(failure) }
            return
        }
        if tab == .albums || tab == .artists { items.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
        self.items = items
        self.songs = songs
        Self.kept[key] = Shelf(items: items, songs: songs)
    }

    private func mergeHistorySongs(remote: [Song]) -> [Song] {
        var merged: [Song] = []
        var seen = Set<String>()
        for song in self.player.recentHistory + remote {
            if seen.insert(song.videoId).inserted {
                merged.append(song)
            }
        }
        return merged
    }
}
