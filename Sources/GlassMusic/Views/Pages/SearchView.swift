import SwiftUI

struct SearchView: View {
    enum Filter: String, CaseIterable {
        case all = "All"
        case songs = "Songs"
        case albums = "Albums"
        case artists = "Artists"
        case playlists = "Playlists"

        var searchParam: String? {
            switch self {
            case .all: nil
            case .songs: "EgWKAQIIAWoMEA4QChADEAQQCRAF"
            case .albums: "EgWKAQIYAWoMEA4QChADEAQQCRAF"
            case .artists: "EgWKAQIgAWoMEA4QChADEAQQCRAF"
            case .playlists: "EgWKAQIoAWoMEA4QChADEAQQCRAF"
            }
        }
    }

    /// What one service answered.
    private struct Answer { var results: SearchResponse?; var stations: [Song] = []; var error: String? }

    let client: YTMusicClient
    @Binding var query: String
    @Binding var filter: Filter
    /// nil searches everywhere.
    @Binding var source: MusicSource?
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface

    @State private var answers: [MusicSource: Answer] = [:]
    @State private var suggestions: [String] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var focused: Bool
    private let apple = AppleMusicService.shared
    private let theme = ThemeManager.shared

    private var term: String { self.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// People you have been playing, as somewhere to start.
    private var recentArtists: [String] {
        var seen = Set<String>()
        return self.player.recentHistory.compactMap(\.artistName).filter { seen.insert($0).inserted }.prefix(8).map { $0 }
    }

    private var sources: [MusicSource] { self.source.map { [$0] } ?? MusicSource.available }

    private func gather<Item>(_ key: (SearchResponse) -> [Item]) -> [[Item]] {
        self.sources.sorted { self.rank($0) < self.rank($1) }.compactMap { self.answers[$0]?.results.map(key) }.filter { !$0.isEmpty }
    }

    private func rank(_ source: MusicSource) -> Int { self.theme.sourceOrder.firstIndex(of: source) ?? 9 }

    /// Takes turns between services.
    private func deal<Item>(_ lists: [[Item]]) -> [Item] {
        (0 ..< (lists.map(\.count).max() ?? 0)).flatMap { index in lists.compactMap { index < $0.count ? $0[index] : nil } }
    }

    var body: some View {
        Page("") {
            VStack(alignment: .leading, spacing: 14) {
                self.field
                if !self.term.isEmpty {
                    let places = TextTabs(items: [(nil, "Everywhere")] + MusicSource.available.map { ($0, $0.title) }, selection: self.$source, size: 12,
                                          symbols: Dictionary(uniqueKeysWithValues: MusicSource.available.map { ($0, $0.symbol) }))
                    let kinds = TextTabs(items: Filter.allCases.map { ($0, $0.rawValue) }, selection: self.$filter, size: 12)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { places; if self.source != .radio { kinds } }
                        VStack(alignment: .leading, spacing: 10) { TabScroll { places }; if self.source != .radio { TabScroll { kinds } } }
                    }
                }
            }
            self.content
        }
        .onAppear { self.focused = true }
        .onDisappear { self.searchTask?.cancel() }
        .onChange(of: self.query, initial: true) { _, _ in self.schedule() }
        .onChange(of: self.filter) { _, _ in self.schedule(immediate: true) }
        .onChange(of: self.apple.isAuthorized) { _, _ in self.schedule(immediate: true) }
    }

    private var field: some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .semibold)).foregroundStyle(self.surface.dim)
            TextField("Search", text: self.$query, prompt: Text("Search all your music").foregroundStyle(self.surface.dim))
                .textFieldStyle(.plain).font(.display(34)).focused(self.$focused)
                .onSubmit { self.schedule(immediate: true) }
            if self.isSearching { ProgressView().controlSize(.small) }
            if !self.query.isEmpty {
                Button("Clear search", systemImage: "xmark") { self.query = ""; self.focused = true }.buttonStyle(.icon)
            }
        }
        .padding(.horizontal, 22).frame(height: 64)
        .panelGlass(in: .capsule)
        .contentShape(.capsule)
        .onTapGesture { self.focused = true }
    }

    @ViewBuilder
    private var content: some View {
        if self.term.isEmpty {
            if !self.recentArtists.isEmpty {
                Shelf(title: "Start with someone you play") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(self.recentArtists, id: \.self) { name in
                            Button { self.query = name } label: {
                                Text(name).font(.display(30)).foregroundStyle(self.surface.dim).lineLimit(1).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        } else {
            self.results
            self.quietSources
        }
    }

    @ViewBuilder
    private var results: some View {
        let all = self.filter == .all, onlyRadio = self.source == .radio
        let wants = { (kind: Filter) in !onlyRadio && (all || self.filter == kind) }
        let songs = wants(.songs) ? SongMatch.merge(self.gather(\.songs), preferred: self.theme.sourceOrder) : []
        let artists = wants(.artists) ? self.deal(self.gather(\.artists)) : []
        let albums = wants(.albums) ? self.deal(self.gather(\.albums)) : []
        let playlists = wants(.playlists) ? self.deal(self.gather(\.playlists)) : []
        let stations = (all || onlyRadio) && self.sources.contains(.radio) ? self.answers[.radio]?.stations ?? [] : []
        if songs.isEmpty, artists.isEmpty, albums.isEmpty, playlists.isEmpty, stations.isEmpty {
            if self.isSearching {
                LoadingShelf()
            } else if self.sources.allSatisfy({ self.answers[$0]?.error == nil }), self.source != .appleMusic || self.apple.isAuthorized {
                Notice(all ? "Nothing found" : "No \(self.filter.rawValue.lowercased()) found",
                       self.source == nil ? "Check the spelling, or try fewer words." : "Try Everywhere, or a different search.")
            }
        } else if all || onlyRadio {
            if !songs.isEmpty { Shelf(title: "Songs") { self.list(Array(songs.prefix(8)), queue: songs) } }
            if !artists.isEmpty { Shelf(title: "Artists") { CoverRow(items: artists.map { .artist($0) }, size: 128) } }
            if !albums.isEmpty { Shelf(title: "Albums") { CoverRow(items: albums.map { .album($0) }) } }
            if !playlists.isEmpty { Shelf(title: "Playlists") { CoverRow(items: playlists.map { .playlist($0) }) } }
            if !stations.isEmpty {
                Shelf(title: "Radio stations") {
                    LazyVStack(spacing: 0) { ForEach(onlyRadio ? stations : Array(stations.prefix(5))) { station in SongRow(song: station) { self.player.play(song: station, inQueue: [station]) } } }
                        .padding(.horizontal, -8)
                }
            }
        } else if !songs.isEmpty {
            self.list(songs, queue: songs)
        } else {
            let items: [HomeItem] = artists.map { .artist($0) } + albums.map { .album($0) } + playlists.map { .playlist($0) }
            CoverGrid(items: items) { Cover(item: $0, size: nil) }
        }
        if !self.suggestions.isEmpty, self.source == nil || self.source == .youtubeMusic {
            Shelf(title: "Related searches") {
                EdgeScroll {
                    HStack(spacing: 8) { ForEach(self.suggestions, id: \.self) { word in Button(word) { self.query = word }.buttonStyle(.quietSmall) } }
                }
            }
        }
    }

    private func list(_ matches: [SongMatch], queue: [SongMatch]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                SongRow(song: match.song, number: index + 1, versions: match.versions) { self.player.play(song: match.song, inQueue: queue.map(\.song)) }
            }
        }
        .padding(.horizontal, -8)
    }

    /// Services that didn't answer, so missing results are never a mystery.
    @ViewBuilder
    private var quietSources: some View {
        if !self.isSearching {
            VStack(alignment: .leading, spacing: 8) {
                if self.sources.contains(.appleMusic), !self.apple.isAuthorized {
                    HStack(spacing: 10) {
                        Text("Apple Music isn't connected.").foregroundStyle(self.surface.dim)
                        if !self.apple.isRefused { Button("Connect") { Task { await self.apple.requestAccess() } }.buttonStyle(.quietSmall) }
                    }
                }
                ForEach(self.sources) { source in
                    if let error = self.answers[source]?.error {
                        HStack(spacing: 10) {
                            Text("\(source.title) didn't answer. \(error)").foregroundStyle(self.surface.dim).lineLimit(2)
                            Button("Try Again") { self.schedule(immediate: true) }.buttonStyle(.quietSmall)
                        }
                    }
                }
            }
            .font(.system(size: 13))
        }
    }

    /// Asks every service at once and shows each answer as it arrives.
    private func schedule(immediate: Bool = false) {
        self.searchTask?.cancel()
        let term = self.term
        guard !term.isEmpty else {
            self.answers = [:]
            self.suggestions = []
            self.isSearching = false
            return
        }
        self.isSearching = true
        self.searchTask = Task {
            if !immediate { try? await Task.sleep(for: .milliseconds(280)) }
            guard !Task.isCancelled else { return }
            var fresh: [MusicSource: Answer] = [.files: Answer(results: LocalLibraryStore.shared.search(term))]
            let client = self.client, params = self.filter.searchParam, asksApple = self.apple.isAuthorized
            await withTaskGroup(of: (MusicSource, Answer).self) { group in
                if AppEdition.includesYouTube {
                    group.addTask {
                        do { return (.youtubeMusic, Answer(results: try await client.search(query: term, params: params))) }
                        catch { return (.youtubeMusic, Answer(error: error.localizedDescription)) }
                    }
                }
                if asksApple {
                    group.addTask {
                        do { return (.appleMusic, Answer(results: try await AppleMusicService.shared.search(term))) }
                        catch { return (.appleMusic, await Answer(error: AppleMusicService.describe(error))) }
                    }
                }
                group.addTask {
                    do { return (.radio, Answer(stations: try await WorldRadioService.shared.search(term).map { $0.toSong() })) }
                    catch { return (.radio, Answer(error: error.localizedDescription)) }
                }
                for await (source, answer) in group {
                    guard !Task.isCancelled else { return }
                    fresh[source] = answer
                    self.answers = fresh
                }
            }
            guard !Task.isCancelled else { return }
            self.isSearching = false
            guard AppEdition.includesYouTube else { return }
            let words = (try? await client.getSearchSuggestions(query: term)) ?? []
            if !Task.isCancelled { self.suggestions = words.filter { $0.caseInsensitiveCompare(term) != .orderedSame } }
        }
    }
}
