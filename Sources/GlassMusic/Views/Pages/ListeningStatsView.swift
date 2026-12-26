import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ListeningPeriod: String, CaseIterable {
    case week = "7 Days", month = "30 Days", year = "This Year", all = "All Time"

    func start(_ now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .week, .month:
            calendar.date(byAdding: .day, value: self == .week ? -6 : -29, to: calendar.startOfDay(for: now))
        case .year: calendar.dateInterval(of: .year, for: now)?.start
        case .all: nil
        }
    }
}

struct ListeningSummary {
    struct Entry: Identifiable {
        let id: String
        let song: Song
        let count: Int
        let rank: Int
        var plays: String { count == 1 ? "1 play" : "\(count.formatted()) plays" }
    }

    let plays: Int
    let seconds: Double
    let knownDurations: Int
    let days: Int
    let songs: [Entry]
    let artists: [Entry]
    let peak: Date?
    let peakCount: Int
    let hours: [Int]
    /// Plays through the period, by day, or by month once there are many days.
    let timeline: [Span]
    let isMonthly: Bool
    /// Plays by service, most first.
    let sources: [(source: MusicSource, count: Int)]

    struct Span: Identifiable, Equatable { let start: Date; let count: Int; var id: Date { self.start } }

    init(_ log: [PlayEvent], period: ListeningPeriod, now: Date = Date(), calendar: Calendar = .current,
         credit: (Song) -> String = ArtistCredits.written) {
        let start = period.start(now, calendar: calendar) ?? .distantPast
        let events = log.filter { $0.date >= start && $0.date <= now && !$0.song.videoId.hasPrefix("radio://") }
        plays = events.count
        var counts = Array(repeating: 0, count: 24)
        for event in events { counts[calendar.component(.hour, from: event.date)] += 1 }
        hours = counts
        let durations = events.compactMap(\.song.duration).filter { $0.isFinite && $0 > 0 }
        seconds = durations.reduce(0, +)
        knownDurations = durations.count
        let daily = Dictionary(grouping: events) { calendar.startOfDay(for: $0.date) }
        days = daily.count
        let best = daily.max { a, b in
            a.value.count == b.value.count ? a.key < b.key : a.value.count < b.value.count
        }
        peak = best?.key
        peakCount = best?.value.count ?? 0
        songs = Self.rank(events) { $0.videoId }
        artists = Self.rank(events, key: credit)
        sources = Dictionary(grouping: events, by: \.song.source).map { ($0.key, $0.value.count) }
            .sorted { $0.1 == $1.1 ? $0.0.title < $1.0.title : $0.1 > $1.1 }

        let today = calendar.startOfDay(for: now)
        let first = events.map(\.date).min() ?? now
        let span = calendar.dateComponents([.day], from: calendar.startOfDay(for: first), to: today).day ?? 0
        isMonthly = (period == .year || period == .all) && span > 60
        let unit: Calendar.Component = isMonthly ? .month : .day
        // Two weeks at least, so a new listener's chart isn't a single bar.
        let from = switch period {
        case .week, .month: start
        default: isMonthly ? first : min(first, calendar.date(byAdding: .day, value: -13, to: today) ?? first)
        }
        let perSpan = Dictionary(grouping: events) { calendar.dateInterval(of: unit, for: $0.date)?.start ?? $0.date }.mapValues(\.count)
        var spans: [Span] = []
        var cursor = calendar.dateInterval(of: unit, for: from)?.start
        while let day = cursor, day <= now, spans.count < 400 {
            spans.append(Span(start: day, count: perSpan[day] ?? 0))
            cursor = calendar.date(byAdding: unit, value: 1, to: day)
        }
        timeline = spans
    }

    // Share ranks on ties, with the most recent play displayed first.
    private static func rank(_ events: [PlayEvent], key: (Song) -> String) -> [Entry] {
        var groups: [String: (latest: PlayEvent, count: Int)] = [:]
        for event in events {
            let id = key(event.song)
            guard !id.isEmpty else { continue }
            var group = groups[id] ?? (event, 0)
            group.count += 1
            if event.date >= group.latest.date { group.latest = event }
            groups[id] = group
        }
        let sorted = groups.sorted { a, b in
            if a.value.count != b.value.count { return a.value.count > b.value.count }
            if a.value.latest.date != b.value.latest.date { return a.value.latest.date > b.value.latest.date }
            return a.key < b.key
        }
        var rank = 0
        return sorted.enumerated().map { index, pair in
            if index == 0 || sorted[index - 1].value.count != pair.value.count { rank = index + 1 }
            return Entry(id: pair.key, song: pair.value.latest.song, count: pair.value.count, rank: rank)
        }
    }

    /// “38 hr 12 min”, or nil when no song lengths are known.
    var listeningTime: String? {
        guard self.knownDurations > 0 else { return nil }
        let minutes = Int(self.seconds / 60)
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(self.minutes) min"
    }

    var minutes: String {
        guard knownDurations > 0 else { return "—" }
        return seconds < 60 ? "<1" : Int(seconds / 60).formatted()
    }
}

struct ListeningStatsView: View {
    let client: YTMusicClient
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Environment(\.ink) private var ink
    @Environment(\.pageWidth) private var pageWidth
    @AppStorage("glassmusic.statsPeriod") private var period: ListeningPeriod = .month
    @State private var showingRecap = false
    @State private var isSaving = false
    @State private var note: String?
    private let credits = ArtistCredits.shared

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let stats = ListeningSummary(self.player.playEvents, period: self.period, credit: self.credits.name)
            Page("Stats") {
                TextTabs(items: ListeningPeriod.allCases.map { ($0, $0.rawValue) }, selection: self.$period, size: 13)
            } content: {
                if stats.plays == 0 {
                    Notice("Nothing played in this period", "Pick a longer one, or put something on.")
                } else {
                    StatsTotal(stats: stats, isSaving: self.isSaving, recap: { self.showingRecap = true }) { self.save(stats) }
                    if !stats.artists.isEmpty {
                        Shelf(title: "Your artists") {
                            ArtistWall(artists: Array(stats.artists.prefix(12)), client: self.client) { self.play($0, stats) }
                        }
                    }
                    StatsRhythm(stats: stats)
                    Shelf(title: "Songs you came back to") {
                        SongShelf(songs: Array(stats.songs.prefix(10))) { entry in self.replay(entry.song, stats.songs.prefix(10).map(\.song)) }
                    }
                    Text("Counted from up to 5,000 songs started on this Mac. Time uses full song lengths, including songs you skipped. A song counts for its first artist.")
                        .font(.system(size: 12)).foregroundStyle(self.surface.dim).frame(maxWidth: 560, alignment: .leading)
                }
            }
            .sheet(isPresented: self.$showingRecap) { ListeningRecap(stats: stats, period: self.period, client: self.client) }
        }
        .task(id: self.player.playEventsVersion) { await self.credits.look(up: self.player.playEvents.map(\.song)) }
        .alert("Stats", isPresented: Binding(get: { self.note != nil }, set: { if !$0 { self.note = nil } })) {
            Button("OK") { self.note = nil }
        } message: { Text(self.note ?? "") }
    }

    private func play(_ artist: ListeningSummary.Entry, _ stats: ListeningSummary) {
        let songs = stats.songs.map(\.song).filter { self.credits.name(for: $0) == artist.id }
        if let first = songs.first { self.replay(first, songs) }
    }

    private func replay(_ song: Song, _ songs: [Song]) {
        Task { self.note = await self.player.replayHistory(song, from: songs) }
    }

    private func save(_ stats: ListeningSummary) {
        self.isSaving = true
        let period = self.period, ink = self.ink
        Task {
            self.note = await StatsCard.export(stats, period: period, ink: ink, client: self.client)
            self.isSaving = false
        }
    }
}

private func count(_ value: Int, _ noun: String) -> String { "\(value.formatted()) \(noun)\(value == 1 ? "" : "s")" }

extension ListeningPeriod {
    var sentence: String {
        switch self {
        case .week: "the last 7 days"
        case .month: "the last 30 days"
        case .year: Date().formatted(.dateTime.year())
        case .all: "all time"
        }
    }
}

/// Four posters, each printed in the ink of one of your top songs.
struct ListeningRecap: View {
    let stats: ListeningSummary
    let period: ListeningPeriod
    let client: YTMusicClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ink) private var fallback
    @State private var page = 0
    @State private var inks: [Int: Ink] = [:]
    private let motion = MotionPreference()
    private let pages = ["Overview", "Songs", "Artists", "Timing"]
    private let size = CGSize(width: 840, height: 560)

    var body: some View {
        let ink = self.inks[self.page] ?? self.fallback
        ZStack(alignment: .top) {
            Group {
                switch self.page {
                case 0: self.overview
                case 1: self.songs
                case 2: self.artists
                default: self.timing
                }
            }
            .frame(width: self.size.width, height: self.size.height)
            .id(self.page).transition(.opacity)
            self.chrome(ink)
        }
        .frame(width: self.size.width, height: self.size.height)
        .background(ink.field)
        .field(ink)
        .environment(\.isOnGlass, true)
        .animation(self.motion.animation(.easeInOut(duration: 0.28)), value: self.page)
        .task {
            for index in self.pages.indices {
                guard !self.stats.songs.isEmpty else { return }
                let song = self.stats.songs[min(index == 0 ? 0 : index - 1, self.stats.songs.count - 1)].song
                self.inks[index] = await InkStore.shared.ink(for: song.highResThumbnailURL ?? song.thumbnailURL)?.scheme(.dark)
            }
        }
    }

    private func chrome(_ ink: Ink) -> some View {
        VStack {
            HStack(spacing: 5) {
                ForEach(self.pages.indices, id: \.self) { index in
                    Button { self.page = index } label: {
                        Capsule().fill(ink.onField.opacity(index == self.page ? 1 : 0.3)).frame(height: 4).frame(height: 20).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel(self.pages[index]).accessibilityAddTraits(index == self.page ? .isSelected : [])
                }
                Button("Close recap", systemImage: "xmark") { self.dismiss() }
                    .buttonStyle(.icon(size: 30, symbol: 12)).keyboardShortcut(.cancelAction).padding(.leading, 8)
            }
            Spacer()
            HStack(spacing: 8) {
                Spacer()
                Button("Back", systemImage: "chevron.left") { self.page -= 1 }
                    .buttonStyle(.icon(size: 38, symbol: 15)).keyboardShortcut(.leftArrow, modifiers: []).disabled(self.page == 0)
                Button(self.page == 3 ? "Done" : "Next") { if self.page == 3 { self.dismiss() } else { self.page += 1 } }
                    .buttonStyle(.primary).keyboardShortcut(.rightArrow, modifiers: [])
            }
        }
        .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 24)
    }

    private var overview: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 0) {
                Text(self.stats.knownDurations > 0 ? self.stats.minutes : self.stats.plays.formatted())
                    .font(.display(230)).lineLimit(1).minimumScaleFactor(0.3)
                Text(self.stats.knownDurations > 0 ? "minutes of music in \(self.period.sentence)" : "songs started in \(self.period.sentence)")
                    .font(.display(36)).lineLimit(2).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SleeveFan(songs: self.stats.songs.prefix(5).map(\.song), side: 208)
        }
        .padding(.leading, 36).padding(.trailing, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var songs: some View {
        HStack(alignment: .top, spacing: 0) {
            if let first = self.stats.songs.first {
                Sleeve(song: first.song, large: true, radius: 0).frame(width: 400, height: self.size.height)
                VStack(alignment: .leading, spacing: 6) {
                    Text("You played this most").font(.system(size: 14, weight: .semibold)).opacity(0.8)
                    Text(first.song.title).font(.display(62)).lineLimit(3).minimumScaleFactor(0.5)
                    Text("\(first.song.artistsDisplay), \(first.plays)").font(.system(size: 14)).opacity(0.8).lineLimit(2)
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(self.stats.songs.dropFirst().prefix(4)) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(entry.rank.formatted()).font(.display(20)).frame(width: 18, alignment: .leading).opacity(0.7)
                                Text(entry.song.title).font(.display(23)).lineLimit(1)
                            }
                        }
                    }
                    .padding(.top, 18)
                }
                .padding(.leading, 32).padding(.trailing, 30).padding(.top, 72)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var artists: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The people you played most").font(.display(38)).lineLimit(1)
            ArtistWall(artists: Array(self.stats.artists.prefix(5)), client: self.client, height: 366)
        }
        .padding(.horizontal, 36).padding(.top, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var timing: some View {
        HStack(alignment: .center, spacing: 36) {
            VStack(alignment: .leading, spacing: 0) {
                if let peak = self.stats.peak {
                    Text("Your busiest day").font(.system(size: 14, weight: .semibold)).opacity(0.8)
                    Text(peak.formatted(.dateTime.weekday(.wide))).font(.display(112)).lineLimit(1).minimumScaleFactor(0.4)
                    Text("\(peak.formatted(.dateTime.month(.wide).day())), with \(count(self.stats.peakCount, "play"))").font(.display(30)).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RecordClock(hours: self.stats.hours, song: self.stats.songs.first?.song).frame(width: 380)
        }
        .padding(.horizontal, 36).padding(.top, 48).padding(.bottom, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor @Observable
final class ArtistPhotos {
    static let shared = ArtistPhotos()
    private static let saved = "glassmusic.artistPhotos.v1"
    private var urls = (UserDefaults.standard.dictionary(forKey: ArtistPhotos.saved) as? [String: String] ?? [:]).compactMapValues { URL(string: $0) }
    @ObservationIgnored private var loading = Set<String>()

    static func key(_ entry: ListeningSummary.Entry) -> String? {
        guard AppEdition.includesYouTube, !entry.song.videoId.contains("://") else { return nil }
        if let id = entry.song.artists.first?.id, id.hasPrefix("UC") { return id }
        return "name:" + entry.id.lowercased()
    }

    static func match(_ artists: [Artist], name: String, channel: String?) -> URL? {
        artists.first {
            if let channel { return $0.id == channel }
            return $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(name) == .orderedSame
        }?.thumbnailURL
    }

    func cached(_ entry: ListeningSummary.Entry) -> URL? {
        Self.key(entry).flatMap { urls[$0] }
    }

    func load(_ entry: ListeningSummary.Entry, client: YTMusicClient) async {
        guard let key = Self.key(entry), urls[key] == nil, loading.insert(key).inserted else { return }
        defer { loading.remove(key) }
        let channel = key.hasPrefix("UC") ? key : nil
        let results = try? await client.search(query: entry.id, params: SearchView.Filter.artists.searchParam)
        var photo = Self.match(results?.artists ?? [], name: entry.id, channel: channel)
        if photo == nil, let channel {
            photo = try? await client.getArtist(id: channel, name: entry.id).thumbnailURL
        }
        if let photo, photo.scheme == "https" {
            urls[key] = ThumbnailURLHelper.upscale(photo, size: 800)
            UserDefaults.standard.set(urls.mapValues(\.absoluteString), forKey: Self.saved)
        }
    }
}
