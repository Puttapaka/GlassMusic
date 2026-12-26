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
    @State private var artists: [ListeningSummary.Entry] = []
    @State private var genres: [AppleMusicService.Genre] = []
    /// The crate you are looking through, and what is in it.
    @State private var crate: AppleMusicService.Genre?
    @State private var shelves: [HomeSection] = []
    @State private var crateError: String?
    @FocusState private var focused: Bool
    @Environment(\.media) private var media
    private let history = SearchHistory.shared
    private let credits = ArtistCredits.shared
    private let radio = WorldRadioService.shared
    private let apple = AppleMusicService.shared
    private let theme = ThemeManager.shared

    private var term: String { self.query.trimmingCharacters(in: .whitespacesAndNewlines) }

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
        .onAppear {
            self.focused = true
            self.countArtists()
        }
        .task {
            await self.credits.look(up: self.player.playEvents.suffix(300).map(\.song))
            self.countArtists()
        }
        .task(id: self.apple.isAuthorized) {
            if self.apple.isAuthorized, self.genres.isEmpty { self.genres = await self.apple.genres() }
        }
        .task(id: self.crate) { await self.openCrate() }
        .onDisappear { self.searchTask?.cancel() }
        .onChange(of: self.query, initial: true) { _, text in
            if !text.isEmpty { self.crate = nil }
            self.schedule()
        }
        .onChange(of: self.filter) { _, _ in self.schedule(immediate: true) }
        .onChange(of: self.apple.isAuthorized) { _, _ in self.schedule(immediate: true) }
    }

    private var field: some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .semibold)).foregroundStyle(self.surface.dim)
            TextField("Search", text: self.$query, prompt: Text("Songs, artists, stations").foregroundStyle(self.surface.dim))
                .textFieldStyle(.plain).font(.display(34)).focused(self.$focused)
                .onSubmit {
                    self.history.remember(self.term)
                    self.schedule(immediate: true)
                }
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
        if !self.term.isEmpty {
            Group {
                self.results
                self.quietSources
            }
            .environment(\.media, self.remembering)
        } else if let crate {
            self.contents(of: crate)
        } else {
            self.shop
        }
    }

    // MARK: Before you type

    /// Used until Apple Music answers, and without it. These search by name instead.
    private static let styles = ["Pop", "Hip-Hop", "Rock", "Electronic", "Bollywood", "Telugu", "Jazz", "Classical", "R&B", "Country", "K-Pop", "Metal"]
        .map { AppleMusicService.Genre(id: "style:\($0)", name: $0) }

    @ViewBuilder
    private var shop: some View {
        if !self.history.terms.isEmpty {
            HStack(spacing: 10) {
                TabScroll {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 13, weight: .semibold)).foregroundStyle(self.surface.dim).accessibilityLabel("Recent searches")
                        ForEach(self.history.terms, id: \.self) { term in Button(term) { self.query = term }.buttonStyle(.quietSmall) }
                    }
                }
                Spacer(minLength: 0)
                Button("Clear recent searches", systemImage: "xmark") { self.history.clear() }.buttonStyle(.icon(size: 24, symbol: 10)).help("Clear recent searches")
            }
            .padding(.top, -20)
        }
        if !self.artists.isEmpty {
            Shelf(title: "Start with someone you play") {
                TabScroll {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(self.artists) { entry in
                            ArtistChip(entry: entry, client: self.client, side: 104, help: "Search for", showsPlays: false) { self.query = $0.id }
                        }
                    }
                }
            }
        }
        Shelf(title: "Dig through the crates") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 12)], spacing: 12) {
                ForEach(self.genres.isEmpty ? Self.styles : self.genres) { genre in
                    GenreCrate(genre: genre) {
                        if genre.id.hasPrefix("style:") { self.query = genre.name } else { self.crate = genre }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func contents(of crate: AppleMusicService.Genre) -> some View {
        HStack(spacing: 12) {
            Button("Back to all genres", systemImage: "chevron.left") { self.crate = nil }
                .buttonStyle(TransportStyle(size: 34, symbol: 14)).floatingGlass(in: .circle).help("All genres")
            Text(crate.name).font(.display(46)).lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
        }
        .padding(.bottom, -14)
        if let crateError {
            Notice("Couldn't open this crate", crateError) { Button("Try Again") { Task { await self.openCrate() } }.buttonStyle(.primary) }
        } else if self.shelves.isEmpty {
            LoadingShelf()
        }
        ForEach(self.shelves) { section in
            Shelf(title: section.title) {
                let songs = section.items.compactMap { item -> Song? in if case let .song(song) = item { song } else { nil } }
                if songs.count == section.items.count { SongColumns(songs: songs) } else { CoverRow(items: section.items) }
            }
        }
    }

    private func openCrate() async {
        self.shelves = []
        self.crateError = nil
        guard let crate else { return }
        do {
            let found = try await CrateCovers.shared.sections(of: crate)
            guard !Task.isCancelled else { return }
            self.shelves = found
            if found.isEmpty { self.crateError = "Apple Music has no chart for \(crate.name) right now." }
        } catch {
            if !Task.isCancelled { self.crateError = AppleMusicService.describe(error) }
        }
    }

    private func countArtists() {
        self.artists = Array(ListeningSummary(self.player.playEvents, period: .all, credit: self.credits.name).artists.prefix(12))
    }

    // MARK: Results

    /// Opening or playing a result is what makes a search worth remembering.
    private var remembering: MediaActions {
        let media = self.media, term = self.term
        return MediaActions(open: { SearchHistory.shared.remember(term); media.open($0) },
                            play: { SearchHistory.shared.remember(term); media.play($0) },
                            openArtist: { SearchHistory.shared.remember(term); media.openArtist($0) })
    }

    private func play(_ song: Song, in queue: [Song]) {
        self.history.remember(self.term)
        self.player.play(song: song, inQueue: queue)
    }

    @ViewBuilder
    private func top(_ match: BestMatch, songs: [SongMatch]) -> some View {
        let others = songs.filter { if case let .song(song) = match { $0.song != song } else { true } }
        TopResult(match: match) {
            switch match {
            case let .artist(artist): self.remembering.open(.artist(artist))
            case let .album(album): self.remembering.open(.album(album))
            case let .song(song): self.play(song, in: songs.map(\.song))
            }
        } songs: {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(others.prefix(5)) { item in
                    SongRow(song: item.song, compact: true, versions: item.versions) { self.play(item.song, in: songs.map(\.song)) }
                }
                if others.count > 5 {
                    Button("See All Songs") { self.filter = .songs }.buttonStyle(.quietSmall).padding(.leading, 8).padding(.top, 10)
                }
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        let all = self.filter == .all, onlyRadio = self.source == .radio
        let wants = { (kind: Filter) in !onlyRadio && (all || self.filter == kind) }
        let songs = wants(.songs) ? SongMatch.merge(self.gather(\.songs), preferred: self.theme.sourceOrder) : []
        let artists = wants(.artists) ? BestMatch.once(self.deal(self.gather(\.artists))) : []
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
            if let match = BestMatch.find(self.term, artists: artists, songs: songs.map(\.song), albums: albums) { self.top(match, songs: songs) }
            if !artists.isEmpty { Shelf(title: "Artists") { CoverRow(items: artists.map { .artist($0) }, size: 128) } }
            if !albums.isEmpty { Shelf(title: "Albums") { CoverRow(items: albums.map { .album($0) }) } }
            if !playlists.isEmpty { Shelf(title: "Playlists") { CoverRow(items: playlists.map { .playlist($0) }) } }
            if !stations.isEmpty {
                Shelf(title: "Radio stations") {
                    if onlyRadio {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 210), spacing: 16, alignment: .top)], alignment: .leading, spacing: 22) {
                            ForEach(stations) { self.tile($0) }
                        }
                    } else {
                        EdgeScroll { LazyHStack(alignment: .top, spacing: 16) { ForEach(stations) { self.tile($0).frame(width: 140) } } }
                    }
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

    @ViewBuilder
    private func tile(_ song: Song) -> some View {
        if let station = self.radio.station(for: song) {
            StationTile(station: station, isCurrent: self.player.activeSource == .radio && self.player.currentRadioStation?.id == station.id,
                        isFavorite: self.radio.isFavorite(station),
                        play: { self.history.remember(self.term); self.player.playRadio(station) }, favorite: { self.radio.toggleFavorite(station) })
        }
    }

    private func list(_ matches: [SongMatch], queue: [SongMatch]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                SongRow(song: match.song, number: index + 1, versions: match.versions) { self.play(match.song, in: queue.map(\.song)) }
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
