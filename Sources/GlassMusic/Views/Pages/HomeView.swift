import SwiftUI

struct HomeView: View {
    enum Mode {
        case home
        case explore
    }

    let mode: Mode
    let client: YTMusicClient

    /// Pages already loaded this session, so coming back to Home doesn't start over.
    private struct Snapshot { var sections: [HomeSection]; var suggestions: [Song]; var token: String? }
    @MainActor private static var loaded: [Mode: Snapshot] = [:]
    @MainActor private static var loadedApple: [Mode: [HomeSection]] = [:]

    @Environment(PlayerService.self) private var playerService
    @Environment(\.media) private var media
    @Environment(\.surface) private var surface

    @State private var sections: [HomeSection] = []
    @State private var personalizedSuggestions: [Song] = []
    @State private var continuationToken: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var appleSections: [HomeSection] = []
    @State private var appleError: String?
    @State private var source: MusicSource?
    @State private var genres: [AppleMusicService.Genre] = []
    @State private var genre: AppleMusicService.Genre?
    @AppStorage("glassmusic.hideAppleInvite") private var hidesInvite = false
    private let apple = AppleMusicService.shared

    /// YouTube sometimes writes subtitles in capitals.
    static func calm(_ text: String) -> String {
        guard text.count > 4, text == text.uppercased(), text != text.lowercased() else { return text }
        return text.prefix(1) + text.dropFirst().lowercased()
    }

    private var allHomeSongs: [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        for section in self.shown {
            for item in section.items {
                if case let .song(song) = item, !song.isLive, seen.insert(song.videoId).inserted {
                    result.append(song)
                }
            }
        }
        return result
    }

    var body: some View {
        Page(self.mode == .home ? "Home" : "New") {
            if !self.sections.isEmpty, !self.appleSections.isEmpty {
                TextTabs(items: [(nil, "All"), (.appleMusic, "Apple Music"), (.youtubeMusic, "YouTube Music")], selection: self.$source, size: 12)
            }
            if self.mode == .home, !self.shown.isEmpty {
                Button("Surprise Me", systemImage: "shuffle", action: self.playSurprise).buttonStyle(.quietSmall)
                    .help("Play something from this page")
            }
        } content: {
            // The current song is already on the right, so this starts with the one before it.
            let recent = self.playerService.recentHistory.filter { $0.videoId != self.playerService.currentTrack?.videoId }.prefix(6)
            if self.mode == .home, !recent.isEmpty { RecentCrate(songs: Array(recent)) }
            if self.mode == .home, !self.apple.isAuthorized || self.apple.needsPrivacyNotice, !self.hidesInvite { AppleInvite(retry: { await self.loadApple() }) { self.hidesInvite = true } }
            if self.shown.isEmpty, self.isLoading {
                LoadingShelf(size: 204)
                LoadingShelf()
            } else if self.shown.isEmpty, let message = self.errorMessage ?? self.appleError {
                Notice("Couldn't load this page", message) {
                    Button("Try Again") { Task { await self.reload() } }.buttonStyle(.primary)
                }
            } else {
                ForEach(Array(self.shown.enumerated()), id: \.element.id) { index, section in
                    Shelf(title: section.title, note: section.subtitle.map(Self.calm), source: self.source == nil ? section.source : nil) {
                        self.shelf(section, isFirst: index == 0)
                    }
                    if index == 0, self.mode == .explore, !self.genres.isEmpty, self.source != .youtubeMusic { self.genrePicker }
                }
                if let token = self.continuationToken, self.source != .appleMusic {
                    Button(self.isLoadingMore ? "Loading…" : "Show More") { Task { await self.loadMore(token: token) } }
                        .buttonStyle(.quiet).disabled(self.isLoadingMore)
                }
            }
        }
        .task {
            if let saved = Self.loaded[self.mode], self.sections.isEmpty {
                (self.sections, self.personalizedSuggestions, self.continuationToken) = (saved.sections, saved.suggestions, saved.token)
            } else if self.sections.isEmpty, AppEdition.includesYouTube {
                await self.load(force: false)
            }
        }
        .task(id: self.apple.isAuthorized) {
            if self.appleSections.isEmpty { self.appleSections = Self.loadedApple[self.mode] ?? [] }
            if self.appleSections.isEmpty { await self.loadApple() }
            if self.mode == .explore, self.genres.isEmpty { self.genres = await self.apple.genres() }
        }
        .onChange(of: self.genre) { _, _ in Task { await self.loadApple() } }
        .onDisappear {
            if !self.sections.isEmpty {
                Self.loaded[self.mode] = Snapshot(sections: self.sections, suggestions: self.personalizedSuggestions, token: self.continuationToken)
            }
            if !self.appleSections.isEmpty, self.genre == nil { Self.loadedApple[self.mode] = self.appleSections }
        }
    }

    private var genrePicker: some View {
        TabScroll {
            TextTabs(items: [(nil, "Everything")] + self.genres.map { ($0, $0.name) }, selection: self.$genre, size: 12)
        }
    }

    /// Shelves from both services, taking turns, so neither is buried under the other.
    private var shown: [HomeSection] {
        let youtube = self.source == .appleMusic ? [] : self.displaySections
        let apple = self.source == .youtubeMusic ? [] : self.appleSections
        return (0 ..< max(youtube.count, apple.count)).flatMap { index in
            [index < apple.count ? apple[index] : nil, index < youtube.count ? youtube[index] : nil].compactMap { $0 }
        }
    }

    private func reload() async {
        async let youtube: Void = AppEdition.includesYouTube ? self.load(force: true) : ()
        async let apple: Void = self.loadApple()
        _ = await (youtube, apple)
    }

    private func loadApple() async {
        guard self.apple.isAuthorized else { self.appleSections = []; return }
        self.appleError = nil
        do {
            self.appleSections = self.mode == .home ? try await self.apple.home() : try await self.apple.charts(genre: self.genre?.id)
        } catch { self.appleError = AppleMusicService.describe(error) }
    }

    /// Lists of songs are for skimming, so they set as columns. Everything else shows its cover,
    /// larger on the first shelf.
    @ViewBuilder
    private func shelf(_ section: HomeSection, isFirst: Bool) -> some View {
        let songs = section.items.compactMap { item -> Song? in if case let .song(song) = item { song } else { nil } }
        if songs.count == section.items.count, songs.count > 3, !isFirst || section.isQuickPicks {
            SongColumns(songs: songs)
        } else {
            CoverRow(items: section.items, size: isFirst ? 204 : 156)
        }
    }

    private var displaySections: [HomeSection] {
        guard self.mode == .home, !self.personalizedSuggestions.isEmpty else {
            return self.sections
        }

        let suggestionsSection = HomeSection(
            id: "personalized-suggestions",
            title: "For you",
            subtitle: "From what you play and like",
            items: self.personalizedSuggestions.map { .song($0) },
            isQuickPicks: false
        )

        var result = self.sections
        if let trendingIndex = result.firstIndex(where: {
            $0.title.localizedCaseInsensitiveContains("trending community")
        }) {
            result.insert(suggestionsSection, at: trendingIndex + 1)
        } else if let easyIndex = result.firstIndex(where: {
            $0.title.localizedCaseInsensitiveContains("easy evenings")
        }) {
            result.insert(suggestionsSection, at: easyIndex)
        } else if !result.isEmpty {
            result.insert(suggestionsSection, at: 1)
        } else {
            result.append(suggestionsSection)
        }
        return result
    }

    private func playSurprise() {
        let queue = self.allHomeSongs.shuffled()
        if let first = queue.first {
            self.playerService.play(song: first, inQueue: queue)
            return
        }

        var seen = Set<String>()
        let picks = self.shown.flatMap(\.items).filter { seen.insert($0.id).inserted }
        if let item = picks.prefix(12).randomElement() {
            self.media.play(item)
        }
    }

    private func load(force: Bool) async {
        if self.isLoading || self.isLoadingMore { return }
        self.isLoading = true
        self.errorMessage = nil
        defer { self.isLoading = false }

        do {
            let response = switch self.mode {
            case .home:
                try await self.client.getHome()
            case .explore:
                try await self.client.getExplore()
            }
            self.sections = response.sections
            self.continuationToken = response.continuationToken

            if self.mode == .home, self.sections.count <= 3, let token = self.continuationToken {
                await self.loadMore(token: token)
            }

            if self.mode == .home {
                await self.loadPersonalizedSuggestions()
            }
        } catch {
            if force || self.sections.isEmpty {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func loadPersonalizedSuggestions() async {
        var seedPool: [Song] = self.playerService.recentHistory + self.playerService.locallyLikedSongs

        if seedPool.count < 3 {
            async let likedTask = try? self.client.getLikedMusic().songs
            async let historyTask = try? self.client.getHistory()
            let (liked, history) = await (likedTask, historyTask)
            seedPool.append(contentsOf: liked ?? [])
            seedPool.append(contentsOf: history ?? [])
        }

        var uniqueSeeds: [Song] = []
        var seenSeedIds = Set<String>()
        for song in seedPool where seenSeedIds.insert(song.videoId).inserted {
            uniqueSeeds.append(song)
        }

        let chosenSeeds = Array(uniqueSeeds.shuffled().prefix(3))
        guard !chosenSeeds.isEmpty else { return }

        let client = self.client
        let fetchedTracks = await withTaskGroup(of: [Song].self) { group in
            for seed in chosenSeeds {
                group.addTask {
                    (try? await client.getRadioQueue(videoId: seed.videoId)) ?? []
                }
            }
            var combined: [Song] = []
            for await batch in group {
                combined.append(contentsOf: batch)
            }
            return combined
        }

        var deduped: [Song] = []
        var seenIds = seenSeedIds
        for track in fetchedTracks where seenIds.insert(track.videoId).inserted {
            deduped.append(track)
            if deduped.count >= 16 { break }
        }

        if deduped.isEmpty {
            deduped = Array(fetchedTracks.prefix(16))
        }

        self.personalizedSuggestions = deduped
    }

    static func mergePage(_ page: [HomeSection], into sections: inout [HomeSection]) {
        for section in page {
            if let index = sections.firstIndex(where: { $0.title == section.title && $0.subtitle == section.subtitle }) {
                let existing = sections[index]
                var ids = Set(existing.items.map(\.id))
                let additions = section.items.filter { ids.insert($0.id).inserted }
                sections[index] = HomeSection(id: existing.id, title: existing.title, subtitle: existing.subtitle,
                                              items: existing.items + additions, isQuickPicks: existing.isQuickPicks)
            } else {
                sections.append(HomeSection(title: section.title, subtitle: section.subtitle,
                                            items: section.items, isQuickPicks: section.isQuickPicks))
            }
        }
    }

    private func loadMore(token: String) async {
        guard !self.isLoadingMore else { return }
        errorMessage = nil
        self.isLoadingMore = true
        defer { self.isLoadingMore = false }

        do {
            let next = try await self.client.getHomeContinuation(token: token)
            Self.mergePage(next.sections, into: &sections)
            continuationToken = next.continuationToken == token ? nil : next.continuationToken
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }
}

/// Your last few songs. Point at a title and its sleeve comes to the front.
private struct RecentCrate: View {
    let songs: [Song]
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Environment(\.pageWidth) private var pageWidth
    @State private var front = 0
    @State private var error: String?
    private let motion = MotionPreference()

    var body: some View {
        let side = min(348, max(200, self.pageWidth * 0.42))
        let index = min(self.front, self.songs.count - 1)
        HStack(alignment: .top, spacing: 28) {
            Button { self.play(self.songs[index]) } label: {
                Sleeve(song: self.songs[index], large: true).id(self.songs[index].videoId).transition(.opacity)
                    .frame(width: side, height: side)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(self.songs.enumerated()), id: \.element.videoId) { offset, song in
                    self.row(song, offset, height: side / CGFloat(max(self.songs.count, 3)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(self.motion.animation(.easeOut(duration: 0.16)), value: self.front)
        .alert("Can't play this song", isPresented: Binding(get: { self.error != nil }, set: { if !$0 { self.error = nil } })) {
            Button("OK") { self.error = nil }
        } message: { Text(self.error ?? "") }
    }

    private func row(_ song: Song, _ offset: Int, height: CGFloat) -> some View {
        let isFront = offset == self.front
        return Button { self.play(song) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(song.title).font(.display(min(46, height * 0.5))).minimumScaleFactor(0.6)
                    .foregroundStyle(isFront ? self.surface.spot : self.surface.text)
                Text(song.artistsDisplay).font(.system(size: 12)).foregroundStyle(self.surface.dim)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { if $0 { self.front = offset } }
        .help("Play \(song.title)")
    }

    private func play(_ song: Song) {
        Task { self.error = await self.player.replayHistory(song, from: self.player.recentHistory) }
    }
}

/// Shown on Home until Apple Music is connected or waved away.
private struct AppleInvite: View {
    let retry: () async -> Void
    let hide: () -> Void
    @Environment(\.surface) private var surface
    private let apple = AppleMusicService.shared

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { self.words.frame(minWidth: 320, alignment: .leading); Spacer(minLength: 12); self.buttons }
            VStack(alignment: .leading, spacing: 14) { self.words; HStack(spacing: 10) { self.buttons } }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .panelGlass(in: .rect(cornerRadius: 20))
    }

    private var words: some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(self.apple.needsPrivacyNotice ? "One step left for Apple Music" : "Add your Apple Music").font(.display(26))
                Text(self.apple.needsPrivacyNotice ? "Open the Music app and accept Apple's privacy notice. Your library and picks appear here after that." : self.apple.isRefused ? "It's switched off for GlassMusic in System Settings, under Privacy & Security."
                    : "Its songs, albums and playlists join this page, Search and your Library.")
                    .font(.system(size: 13)).foregroundStyle(self.surface.dim).fixedSize(horizontal: false, vertical: true)
            }
    }

    @ViewBuilder
    private var buttons: some View {
            if !self.apple.needsPrivacyNotice { Button("Not Now", action: self.hide).buttonStyle(.quiet) }
            if self.apple.needsPrivacyNotice {
                Button("Check Again") { Task { await self.retry() } }.buttonStyle(.quiet)
                Button("Open Music") { if let url = URL(string: "music://") { NSWorkspace.shared.open(url) } }.buttonStyle(.primary)
            } else if self.apple.isRefused {
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Media") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.primary)
            } else {
                Button("Connect") { Task { await self.apple.requestAccess() } }.buttonStyle(.primary)
            }
    }
}
