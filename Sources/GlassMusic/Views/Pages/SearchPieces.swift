import SwiftUI

/// What you searched for lately, newest first. Kept on this Mac only.
@MainActor
@Observable
final class SearchHistory {
    static let shared = SearchHistory()
    private static let key = "glassmusic.recentSearches"
    private(set) var terms: [String] = UserDefaults.standard.stringArray(forKey: SearchHistory.key) ?? []

    /// Moves a repeated search to the front, and drops one that was only the start of this one.
    nonisolated static func adding(_ term: String, to terms: [String]) -> [String] {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count > 1 else { return terms }
        let latest = terms.first.map { term.lowercased().hasPrefix($0.lowercased()) } == true ? Array(terms.dropFirst()) : terms
        return Array(([term] + latest.filter { $0.caseInsensitiveCompare(term) != .orderedSame }).prefix(8))
    }

    func remember(_ term: String) { self.save(Self.adding(term, to: self.terms)) }
    func clear() { self.save([]) }

    private func save(_ terms: [String]) {
        guard terms != self.terms else { return }
        self.terms = terms
        UserDefaults.standard.set(terms, forKey: Self.key)
    }
}

/// The best single answer to a search.
enum BestMatch: Hashable {
    case artist(Artist)
    case song(Song)
    case album(Album)

    /// For comparing names: no case, accents or leading “The”.
    static func plain(_ text: String) -> String {
        let text = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("the ") && text.count > 4 ? String(text.dropFirst(4)) : text
    }

    /// One face per artist. Services each list their own, so the first one is kept.
    static func once(_ artists: [Artist]) -> [Artist] {
        var seen: [String: MusicSource] = [:]
        return artists.filter { artist in
            let source = HomeItem.artist(artist).source
            // Two people on one service can share a name, so only other services are folded in.
            if let first = seen[Self.plain(artist.name)] { return first == source }
            seen[Self.plain(artist.name)] = source
            return true
        }
    }

    /// A name typed in full wins, artists first. After that an artist whose name starts with what
    /// was typed, and then the first song.
    static func find(_ term: String, artists: [Artist], songs: [Song], albums: [Album]) -> BestMatch? {
        let term = Self.plain(term)
        // Someone always has an artist name like “Starboy”, but the song everyone means comes first.
        if let song = songs.first, Self.plain(song.title.prefix { $0 != "(" }.description) == term { return .song(song) }
        if let artist = artists.first(where: { Self.plain($0.name) == term }) { return .artist(artist) }
        if let song = songs.prefix(5).first(where: { Self.plain($0.title) == term }) { return .song(song) }
        if let album = albums.prefix(5).first(where: { Self.plain($0.title) == term }) { return .album(album) }
        if term.count > 2, let artist = artists.first, Self.plain(artist.name).hasPrefix(term) { return .artist(artist) }
        return songs.first.map { .song($0) } ?? artists.first.map { .artist($0) } ?? albums.first.map { .album($0) }
    }
}

/// The best match as a picture, with songs beside it.
struct TopResult<Songs: View>: View {
    let match: BestMatch
    let open: () -> Void
    @ViewBuilder var songs: Songs
    @Environment(\.pageWidth) private var pageWidth
    @State private var hovering = false
    private let motion = MotionPreference()

    private var words: (title: String, detail: String, url: URL?) {
        switch self.match {
        case let .artist(artist): (artist.name, "Artist", artist.thumbnailURL)
        case let .song(song): (song.title, song.artistsDisplay, song.highResThumbnailURL ?? song.thumbnailURL)
        case let .album(album): (album.title, "Album by \(album.artistsDisplay)", album.thumbnailURL)
        }
    }

    private var plays: Bool { if case .song = self.match { true } else { false } }

    var body: some View {
        if self.pageWidth > 460 {
            HStack(alignment: .top, spacing: 18) {
                self.picture.frame(width: min(300, self.pageWidth * 0.4), height: 272)
                self.songs.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 18) { self.picture.frame(height: 220); self.songs }
        }
    }

    private var picture: some View {
        let words = self.words
        return Button(action: self.open) {
            Sleeve(url: ThumbnailURLHelper.upscale(words.url, size: 800), radius: 0).id(words.url)
                .scaleEffect(self.hovering && !self.motion.isReduced ? 1.04 : 1)
                .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.62), location: 0.68), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(words.title).font(.display(44)).lineHeight(.multiple(factor: 1)).lineLimit(3).minimumScaleFactor(0.5)
                        Text(words.detail).font(.system(size: 13, weight: .semibold)).lineLimit(1).opacity(0.85)
                    }
                    .foregroundStyle(.white).multilineTextAlignment(.leading).padding(18)
                }
                .overlay(alignment: .topTrailing) {
                    if self.hovering {
                        Image(systemName: self.plays ? "play.fill" : "arrow.up.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).floatingGlass(in: .circle, interactive: false).padding(12)
                    }
                }
                .clipShape(.rect(cornerRadius: 22)).contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .onHover { self.hovering = $0 }
        .animation(self.motion.animation(.easeOut(duration: 0.25)), value: self.hovering)
        .accessibilityLabel("\(self.plays ? "Play" : "Open") \(words.title), \(words.detail)")
    }
}

// MARK: - Genres

/// The album at the top of each genre's chart. Asked for once a day, and only for crates you see.
@MainActor
@Observable
final class CrateCovers {
    static let shared = CrateCovers()
    private struct Saved: Codable { var day: Date; var covers: [String: URL] }
    private static let key = "glassmusic.crateCovers.v1"
    private(set) var covers: [String: URL] = [:]
    @ObservationIgnored private var asked = Set<String>()
    /// Shelves already loaded, so opening a crate twice is instant.
    @ObservationIgnored private var shelves: [String: [HomeSection]] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Saved.self, from: data),
           Calendar.current.isDateInToday(saved.day) { self.covers = saved.covers }
    }

    func load(_ genre: AppleMusicService.Genre) async {
        guard self.covers[genre.id] == nil, self.asked.insert(genre.id).inserted else { return }
        // Apart from the view, so scrolling away or a redraw doesn't cancel a cover halfway.
        await Task {
            for attempt in 0 ..< 3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt) * 2)) }
                if let sections = try? await self.sections(of: genre) { self.pick(from: sections, for: genre); return }
            }
            self.asked.remove(genre.id)
        }.value
    }

    /// The same record can lead several charts, so each crate shows a different one when it can.
    private func pick(from sections: [HomeSection], for genre: AppleMusicService.Genre) {
        var albums: [URL] = [], songs: [URL] = []
        for item in sections.flatMap(\.items) {
            if case let .album(album) = item, let url = album.thumbnailURL { albums.append(url) }
            if case let .song(song) = item, let url = song.thumbnailURL { songs.append(url) }
        }
        let choices = albums + songs
        guard let cover = choices.first(where: { !self.covers.values.contains($0) }) ?? choices.first else { return }
        self.covers[genre.id] = cover
        if let data = try? JSONEncoder().encode(Saved(day: Date(), covers: self.covers)) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func sections(of genre: AppleMusicService.Genre) async throws -> [HomeSection] {
        if let hit = self.shelves[genre.id] { return hit }
        let sections = try await AppleMusicService.shared.charts(genre: genre.id)
        self.shelves[genre.id] = sections
        return sections
    }
}

/// A crate in a record shop: the genre on the front, its number one sticking out.
struct GenreCrate: View {
    let genre: AppleMusicService.Genre
    let open: () -> Void
    @State private var hovering = false
    private let covers = CrateCovers.shared
    private let motion = MotionPreference()

    var body: some View {
        let lifted = self.hovering && !self.motion.isReduced
        Button(action: self.open) {
            Print.paper(self.genre.name)
                .overlay {
                    GeometryReader { geo in
                        if let cover = self.covers.covers[self.genre.id] {
                            let side = geo.size.height * 0.78
                            Sleeve(url: ThumbnailURLHelper.upscale(cover, size: 400), radius: 6)
                                .frame(width: side, height: side)
                                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                                .rotationEffect(.degrees(lifted ? 8 : 16))
                                .position(x: geo.size.width - side * 0.40, y: geo.size.height - side * (lifted ? 0.44 : 0.32))
                                .transition(.opacity)
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    Text(self.genre.name).font(.display(25)).lineHeight(.multiple(factor: 0.98)).lineLimit(2).minimumScaleFactor(0.6)
                        .multilineTextAlignment(.leading).foregroundStyle(Print.ink(self.genre.name)).padding(13)
                }
                .frame(height: 108)
                .clipShape(.rect(cornerRadius: 14)).contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { self.hovering = $0 }
        .animation(self.motion.animation(.spring(response: 0.35, dampingFraction: 0.75)), value: self.hovering)
        .task { if AppleMusicService.shared.isAuthorized { await self.covers.load(self.genre) } }
        .accessibilityLabel("Browse \(self.genre.name)")
    }
}
