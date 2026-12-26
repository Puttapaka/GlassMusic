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

    init(_ log: [PlayEvent], period: ListeningPeriod, now: Date = Date(), calendar: Calendar = .current) {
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
        artists = Self.rank(events) { $0.artists.first?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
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
    @AppStorage("glassmusic.statsPeriod") private var period: ListeningPeriod = .month
    @State private var showingRecap = false
    @State private var note: String?

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let stats = ListeningSummary(self.player.playEvents, period: self.period)
            Page("Stats") {
                TextTabs(items: ListeningPeriod.allCases.map { ($0, $0.rawValue) }, selection: self.$period, size: 13)
            } content: {
                if stats.plays == 0 {
                    Notice("Nothing played in this period", "Pick a longer one, or put something on.")
                } else {
                    self.total(stats)
                    if !stats.artists.isEmpty { self.lineUp(stats) }
                    Shelf(title: "Songs you came back to") { self.songs(stats) }
                    ListeningHours(hours: stats.hours)
                    Text("Counted from up to 5,000 songs started on this Mac. Time uses full song lengths, including songs you skipped. Artists are counted by first credit.")
                        .font(.system(size: 12)).foregroundStyle(self.surface.dim).frame(maxWidth: 560, alignment: .leading)
                }
            }
            .sheet(isPresented: self.$showingRecap) { ListeningRecap(stats: stats, period: self.period, client: self.client) }
        }
        .alert("Stats", isPresented: Binding(get: { self.note != nil }, set: { if !$0 { self.note = nil } })) {
            Button("OK") { self.note = nil }
        } message: { Text(self.note ?? "") }
    }

    private func total(_ stats: ListeningSummary) -> some View {
        VStack(alignment: .leading, spacing: -8) {
            Text(stats.listeningTime ?? "\(stats.plays.formatted()) plays")
                .font(.display(128)).foregroundStyle(self.surface.spot).lineLimit(1).minimumScaleFactor(0.4)
            HStack(alignment: .firstTextBaseline) {
                Text("\(count(stats.plays, "play")) of \(count(stats.songs.count, "song")) by \(count(stats.artists.count, "artist")), on \(count(stats.days, "day")).")
                    .font(.system(size: 15)).foregroundStyle(self.surface.dim)
                Spacer()
                Button("Play Recap", systemImage: "play.fill") { self.showingRecap = true }.buttonStyle(.primary)
            }
        }
        .padding(.top, -24)
    }

    private func lineUp(_ stats: ListeningSummary) -> some View {
        LineUpPoster(artists: Array(stats.artists.prefix(22)), caption: self.period.sentence) { entry in
            let songs = stats.songs.map(\.song).filter { $0.artists.first?.name.trimmingCharacters(in: .whitespacesAndNewlines) == entry.id }
            if let first = songs.first { self.replay(first, songs) }
        }
        .overlay(alignment: .topTrailing) {
            Button("Save poster as image", systemImage: "square.and.arrow.up") { self.note = LineUpPoster.export(stats, period: self.period, ink: self.ink) }
                .buttonStyle(.icon(size: 32, symbol: 14)).environment(\.isOnGlass, true).help("Save poster as image").padding(12)
                .environment(\.surface, .field(self.ink))
        }
    }

    private func songs(_ stats: ListeningSummary) -> some View {
        let top = Array(stats.songs.prefix(10))
        return VStack(spacing: 0) {
            ForEach(top) { entry in
                SongRow(song: entry.song, number: entry.rank, trailing: entry.plays) { self.replay(entry.song, top.map(\.song)) }
            }
        }
        .padding(.horizontal, -8)
    }

    private func replay(_ song: Song, _ songs: [Song]) {
        Task { self.note = await self.player.replayHistory(song, from: songs) }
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

/// Top artists set like a festival bill. The more you played them, the bigger the name.
struct LineUpPoster: View {
    let artists: [ListeningSummary.Entry]
    let caption: String
    var scale: CGFloat = 1
    var play: ((ListeningSummary.Entry) -> Void)?
    @Environment(\.ink) private var ink

    var body: some View {
        let most = Double(self.artists.first?.count ?? 1)
        VStack(spacing: 18 * self.scale) {
            Text("Your line-up, \(self.caption)").font(.system(size: 14 * self.scale, weight: .semibold)).foregroundStyle(self.ink.onFieldDim)
            CenteredFlow(spacing: 20 * self.scale, lineSpacing: 2 * self.scale) {
                ForEach(self.artists) { entry in
                    // Square root, so the area of the type tracks the plays.
                    let size = (20 + 68 * (Double(entry.count) / most).squareRoot() * (entry.count == 1 && most > 1 ? 0.55 : 1)) * self.scale
                    PosterName(entry: entry, size: size, play: self.play)
                }
            }
        }
        .padding(.vertical, 30 * self.scale).padding(.horizontal, 26 * self.scale)
        .frame(maxWidth: .infinity)
        .background(self.ink.field, in: .rect(cornerRadius: 22))
        .field(self.ink)
    }

    private struct PosterName: View {
        let entry: ListeningSummary.Entry
        let size: CGFloat
        let play: ((ListeningSummary.Entry) -> Void)?
        @State private var hovering = false

        var body: some View {
            let name = Text(self.entry.id).font(.display(self.size)).lineLimit(1).minimumScaleFactor(0.3)
            if let play {
                Button { play(self.entry) } label: { name.opacity(self.hovering ? 0.65 : 1).contentShape(.rect) }
                    .buttonStyle(.plain).onHover { self.hovering = $0 }
                    .help("\(self.entry.plays). Click to play.")
                    .accessibilityLabel("\(self.entry.id), \(self.entry.plays)")
            } else {
                name
            }
        }
    }

    @MainActor
    static func export(_ stats: ListeningSummary, period: ListeningPeriod, ink: Ink) -> String? {
        let poster = VStack(spacing: 0) {
            Spacer(minLength: 0)
            LineUpPoster(artists: Array(stats.artists.prefix(22)), caption: period.sentence, scale: 2)
            Spacer(minLength: 0)
            Text([stats.listeningTime.map { "\($0) of music" }, "GlassMusic"].compactMap { $0 }.joined(separator: ", "))
                .font(.system(size: 26, weight: .semibold)).foregroundStyle(ink.onFieldDim).padding(.bottom, 64)
        }
        .frame(width: 1080, height: 1350).background(ink.field).environment(\.ink, ink)
        guard let image = ImageRenderer(content: poster).nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return "The poster couldn't be drawn." }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "My line-up.png"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do { try png.write(to: url) } catch { return "The poster couldn't be saved. \(error.localizedDescription)" }
        return nil
    }
}

/// Wraps its children onto centred lines.
struct CenteredFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [[(index: Int, size: CGSize)]] {
        var lines: [[(Int, CGSize)]] = [[]]
        var used: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            if !lines[lines.count - 1].isEmpty, used + self.spacing + size.width > width {
                lines.append([])
                used = 0
            }
            used += (lines[lines.count - 1].isEmpty ? 0 : self.spacing) + size.width
            lines[lines.count - 1].append((index, size))
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let heights = self.lines(width, subviews).map { $0.map(\.size.height).max() ?? 0 }
        return CGSize(width: width, height: heights.reduce(0, +) + self.lineSpacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in self.lines(bounds.width, subviews) {
            let height = line.map(\.size.height).max() ?? 0
            let width = line.map(\.size.width).reduce(0, +) + self.spacing * CGFloat(max(0, line.count - 1))
            var x = bounds.minX + (bounds.width - width) / 2
            for item in line {
                subviews[item.index].place(at: CGPoint(x: x, y: y + height / 2), anchor: .leading, proposal: ProposedViewSize(item.size))
                x += item.size.width + self.spacing
            }
            y += height + self.lineSpacing
        }
    }
}

/// The day, hour by hour.
struct ListeningHours: View {
    let hours: [Int]
    var height: CGFloat = 96
    @Environment(\.surface) private var surface
    @State private var hovered: Int?

    private func time(_ hour: Int) -> String {
        "\(hour % 12 == 0 ? 12 : hour % 12) \(hour < 12 ? "am" : "pm")"
    }

    var body: some View {
        let most = max(self.hours.max() ?? 1, 1)
        let peak = self.hours.firstIndex(of: most) ?? 0
        let shown = self.hovered ?? peak
        VStack(alignment: .leading, spacing: 14) {
            Text(self.hovered == nil ? "Mostly around \(self.time(peak))" : "\(count(self.hours[shown], "play")) around \(self.time(shown))")
                .font(.display(27)).monospacedDigit()
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(self.hours.indices, id: \.self) { hour in
                    Rectangle()
                        .fill(hour == shown ? self.surface.spot : self.hours[hour] == 0 ? self.surface.faint.opacity(0.6) : self.surface.dim)
                        .frame(height: max(2, CGFloat(self.hours[hour]) / CGFloat(most) * self.height))
                        .frame(maxWidth: .infinity, minHeight: self.height, alignment: .bottom)
                        .contentShape(.rect)
                        .onHover { inside in if inside { self.hovered = hour } else if self.hovered == hour { self.hovered = nil } }
                        .accessibilityElement().accessibilityLabel("\(self.time(hour)), \(count(self.hours[hour], "play"))")
                }
            }
            HStack {
                ForEach(["Midnight", "6 am", "Noon", "6 pm"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(self.surface.dim).accessibilityHidden(true)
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
                case 2: self.artists(ink)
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
        VStack(alignment: .leading, spacing: 0) {
            Text(self.stats.knownDurations > 0 ? self.stats.minutes : self.stats.plays.formatted())
                .font(.display(250)).lineLimit(1).minimumScaleFactor(0.3).frame(height: 218)
            Text(self.stats.knownDurations > 0 ? "minutes of music in \(self.period.sentence)" : "songs started in \(self.period.sentence)")
                .font(.display(38)).lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 20)
            HStack(spacing: 10) {
                ForEach(self.stats.songs.prefix(5)) { Sleeve(song: $0.song, large: true).frame(width: 118, height: 118) }
            }
        }
        .padding(.horizontal, 36).padding(.top, 58).padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

    private func artists(_ ink: Ink) -> some View {
        LineUpPoster(artists: Array(self.stats.artists.prefix(14)), caption: self.period.sentence, scale: 1.05)
            .environment(\.ink, ink)
            .padding(.top, 34).padding(.bottom, 64)
            .frame(maxHeight: .infinity)
    }

    private var timing: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let peak = self.stats.peak {
                Text("Your busiest day").font(.system(size: 14, weight: .semibold)).opacity(0.8)
                Text(peak.formatted(.dateTime.weekday(.wide))).font(.display(150)).lineLimit(1).minimumScaleFactor(0.4).frame(height: 138)
                Text("\(peak.formatted(.dateTime.month(.wide).day())), with \(count(self.stats.peakCount, "play"))").font(.display(32))
            }
            Spacer()
            ListeningHours(hours: self.stats.hours, height: 88)
        }
        .padding(.horizontal, 36).padding(.top, 60).padding(.bottom, 82)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor @Observable
final class ArtistPhotos {
    static let shared = ArtistPhotos()
    private var urls: [String: URL] = [:]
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
            urls[key] = ThumbnailURLHelper.upscale(photo, size: 544)
        }
    }
}
