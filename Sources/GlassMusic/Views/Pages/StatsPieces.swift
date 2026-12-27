import AppKit
import SwiftUI
import UniformTypeIdentifiers

private func plays(_ value: Int) -> String { "\(value.formatted()) play\(value == 1 ? "" : "s")" }

// MARK: - Total

/// The figure, with the records behind it fanned out beside it.
struct StatsTotal: View {
    let stats: ListeningSummary
    let isSaving: Bool
    let recap: () -> Void
    let save: () -> Void
    @Environment(\.surface) private var surface
    @Environment(\.pageWidth) private var pageWidth

    var body: some View {
        let sleeves = Array(self.stats.songs.prefix(5))
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 0) {
                Text(self.stats.listeningTime ?? plays(self.stats.plays))
                    .font(.display(self.pageWidth > 560 ? 104 : 88)).lineLimit(1).minimumScaleFactor(0.4)
                Text("\(plays(self.stats.plays)) of \(self.stats.songs.count.formatted()) song\(self.stats.songs.count == 1 ? "" : "s") by \(self.stats.artists.count.formatted()) artist\(self.stats.artists.count == 1 ? "" : "s"), on \(self.stats.days.formatted()) day\(self.stats.days == 1 ? "" : "s").")
                    .font(.system(size: 15)).foregroundStyle(self.surface.dim).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Play Recap", systemImage: "play.fill", action: self.recap).buttonStyle(.primary)
                    Button(self.isSaving ? "Drawing…" : "Save as Image", systemImage: "square.and.arrow.up", action: self.save)
                        .buttonStyle(.quiet).disabled(self.isSaving)
                }
                .padding(.top, 18)
            }
            .layoutPriority(1)
            if self.pageWidth > 560, sleeves.count > 1 {
                Spacer(minLength: 0)
                SleeveFan(songs: sleeves.map(\.song), side: min(170, self.pageWidth * 0.2))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sleeves leaning on each other, the most played in front.
struct SleeveFan: View {
    let songs: [Song]
    let side: CGFloat

    var body: some View {
        ZStack {
            ForEach(Array(self.songs.enumerated().reversed()), id: \.element.videoId) { index, song in
                Sleeve(song: song, large: true, radius: 12).frame(width: self.side, height: self.side)
                    .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
                    .rotationEffect(.degrees(Double(index) * 7 - 6), anchor: .bottomLeading)
                    .offset(x: CGFloat(index) * self.side * 0.13)
                    .scaleEffect(1 - CGFloat(index) * 0.04, anchor: .bottom)
            }
        }
        .frame(width: self.side * 2.05, height: self.side * 1.4, alignment: .leading)
        .accessibilityHidden(true)
    }
}

// MARK: - Artists

/// Your artists as photographs. Size follows rank: the first fills half the wall.
struct ArtistWall: View {
    let artists: [ListeningSummary.Entry]
    let client: YTMusicClient
    /// nil follows the width of the page.
    var height: CGFloat?
    var play: ((ListeningSummary.Entry) -> Void)?
    @Environment(\.pageWidth) private var pageWidth

    var body: some View {
        let shown = self.artists.count >= 5 ? 5 : self.artists.count >= 3 ? 3 : self.artists.count
        let height = self.height ?? (shown < 3 ? 260 : min(460, max(300, self.pageWidth * 0.5)))
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                self.tile(0, big: true)
                if shown == 2 { self.tile(1, big: true) }
                if shown >= 3 {
                    VStack(spacing: 10) {
                        self.pair(1, 2, wide: shown == 5)
                        if shown == 5 { self.pair(3, 4, wide: true) }
                    }
                }
            }
            .frame(height: height)
            if self.artists.count > shown {
                EdgeScroll {
                    HStack(alignment: .top, spacing: 20) {
                        ForEach(self.artists.dropFirst(shown)) { entry in
                            ArtistChip(entry: entry, client: self.client, play: self.play)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pair(_ a: Int, _ b: Int, wide: Bool) -> some View {
        if wide {
            HStack(spacing: 10) { self.tile(a); self.tile(b) }
        } else {
            self.tile(a)
            self.tile(b)
        }
    }

    private func tile(_ index: Int, big: Bool = false) -> some View {
        ArtistTile(entry: self.artists[index], big: big, client: self.client, play: self.play)
    }
}

/// Photo of an artist, or the sleeve you played if nobody has one.
private struct ArtistPhoto: View {
    let entry: ListeningSummary.Entry
    let client: YTMusicClient
    var radius: CGFloat = 0
    private let credits = ArtistCredits.shared
    private let photos = ArtistPhotos.shared

    var body: some View {
        let url = self.credits.photo(for: self.entry.id) ?? self.photos.cached(self.entry)
        Group {
            if let url { Sleeve(url: url, radius: self.radius) } else { Sleeve(song: self.entry.song, large: true, radius: self.radius) }
        }
        .id(url)
        .task(id: self.entry.id) { if url == nil { await self.photos.load(self.entry, client: self.client) } }
    }
}

private struct ArtistTile: View {
    let entry: ListeningSummary.Entry
    let big: Bool
    let client: YTMusicClient
    let play: ((ListeningSummary.Entry) -> Void)?
    @State private var hovering = false
    private let motion = MotionPreference()

    var body: some View {
        Button { self.play?(self.entry) } label: {
            ArtistPhoto(entry: self.entry, client: self.client)
                .scaleEffect(self.hovering && !self.motion.isReduced ? 1.04 : 1)
                .overlay {
                    // Only the foot of the photo darkens, enough for white type on any picture.
                    LinearGradient(stops: [.init(color: .clear, location: self.big ? 0.4 : 0.15), .init(color: .black.opacity(0.62), location: 0.68), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    GeometryReader { geo in VStack(alignment: .leading, spacing: 4) {
                        Text(self.entry.id).font(.display(self.entry.id.displaySize(self.big ? 54 : 25, fitting: geo.size.width - (self.big ? 40 : 26)))).lineHeight(.multiple(factor: 1)).lineLimit(2).minimumScaleFactor(0.5)
                        Text(self.entry.plays).font(.system(size: self.big ? 14 : 12, weight: .semibold)).opacity(0.85)
                    }
                    .foregroundStyle(.white).multilineTextAlignment(.leading)
                    .padding(self.big ? 20 : 13)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .bottomLeading) }
                }
                .overlay(alignment: .topTrailing) {
                    if self.hovering, self.play != nil {
                        Image(systemName: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).floatingGlass(in: .circle, interactive: false).padding(10)
                    }
                }
                .clipShape(.rect(cornerRadius: self.big ? 22 : 16))
                .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .allowsHitTesting(self.play != nil)
        .onHover { self.hovering = $0 }
        .animation(self.motion.animation(.easeOut(duration: 0.25)), value: self.hovering)
        .accessibilityLabel("\(self.entry.id), number \(self.entry.rank), \(self.entry.plays)")
    }
}

struct ArtistChip: View {
    let entry: ListeningSummary.Entry
    let client: YTMusicClient
    var side: CGFloat = 84
    var help = "Play"
    /// Plays sit under the name unless the page isn't about counting.
    var showsPlays = true
    let play: ((ListeningSummary.Entry) -> Void)?
    @Environment(\.surface) private var surface

    var body: some View {
        Button { self.play?(self.entry) } label: {
            VStack(spacing: 7) {
                ArtistPhoto(entry: self.entry, client: self.client).frame(width: self.side, height: self.side).clipShape(.circle)
                VStack(spacing: 1) {
                    Text(self.entry.id).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if self.showsPlays { Text(self.entry.plays).font(.system(size: 11)).foregroundStyle(self.surface.dim) }
                }
            }
            .frame(width: self.side + 12).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(self.help) \(self.entry.id)")
    }
}

// MARK: - When and where

/// Two panels: the day as a record, and the period day by day with the services under it.
struct StatsRhythm: View {
    let stats: ListeningSummary
    @Environment(\.pageWidth) private var pageWidth

    var body: some View {
        let clock = RecordClock(hours: self.stats.hours, song: self.stats.songs.first?.song)
        let days = VStack(alignment: .leading, spacing: 26) {
            PlaysChart(stats: self.stats)
            ServiceSplit(sources: self.stats.sources)
        }
        if self.pageWidth > 640 {
            HStack(spacing: 14) {
                clock.padding(22).frame(width: self.pageWidth * 0.42).frame(maxHeight: .infinity, alignment: .top).panelGlass(in: .rect(cornerRadius: 22))
                days.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).panelGlass(in: .rect(cornerRadius: 22))
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(spacing: 14) {
                clock.frame(maxWidth: 380).padding(22).frame(maxWidth: .infinity).panelGlass(in: .rect(cornerRadius: 22))
                days.padding(22).panelGlass(in: .rect(cornerRadius: 22))
            }
        }
    }
}

/// Your day pressed into a record: midnight at the top, one groove per hour, longer where you
/// played more. The song you played most is on the label.
struct RecordClock: View {
    let hours: [Int]
    let song: Song?
    @Environment(\.surface) private var surface
    @State private var hovered: Int?

    static func name(_ hour: Int) -> String { "\(hour % 12 == 0 ? 12 : hour % 12) \(hour < 12 ? "am" : "pm")" }

    /// Hour under a point, or nil on the label and outside the disc.
    static func hour(at point: CGPoint, in size: CGFloat) -> Int? {
        let x = point.x - size / 2, y = point.y - size / 2, r = (x * x + y * y).squareRoot()
        guard r > size * 0.17, r < size * 0.5 else { return nil }
        let turn = atan2(x, -y) / (2 * .pi)
        return Int(((turn < 0 ? turn + 1 : turn) * 24).rounded()) % 24
    }

    var body: some View {
        let most = max(self.hours.max() ?? 1, 1)
        let peak = self.hours.firstIndex(of: most) ?? 0
        let shown = self.hovered ?? peak
        VStack(alignment: .leading, spacing: 14) {
            Text(self.hovered == nil ? "Mostly around \(Self.name(peak))" : "\(plays(self.hours[shown])) around \(Self.name(shown))")
                .font(.display(27)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                ZStack {
                    Circle().fill(.black.opacity(0.8))
                    Canvas { context, size in
                        let centre = CGPoint(x: size.width / 2, y: size.height / 2), full = size.width / 2
                        let inner = full * 0.42, outer = full * 0.93
                        for ring in stride(from: inner, through: outer, by: 7) {
                            context.stroke(Path(ellipseIn: CGRect(x: centre.x - ring, y: centre.y - ring, width: ring * 2, height: ring * 2)), with: .color(.white.opacity(0.07)), lineWidth: 1)
                        }
                        for (hour, value) in self.hours.enumerated() where value > 0 {
                            let angle = Angle.degrees(Double(hour) * 15 - 90)
                            let reach = inner + (outer - inner) * CGFloat(value) / CGFloat(most)
                            var wedge = Path()
                            wedge.addArc(center: centre, radius: max(reach, inner + 5), startAngle: angle - .degrees(6.4), endAngle: angle + .degrees(6.4), clockwise: false)
                            wedge.addArc(center: centre, radius: inner, startAngle: angle + .degrees(5.6), endAngle: angle - .degrees(5.6), clockwise: true)
                            wedge.closeSubpath()
                            context.fill(wedge, with: .color(hour == shown ? .white : self.barColor.opacity(0.85)))
                        }
                    }
                    if let song { Sleeve(song: song, large: true, radius: 0).frame(width: side * 0.34, height: side * 0.34).clipShape(.circle) }
                    Circle().fill(.black).frame(width: side * 0.03)
                }
                .frame(width: side, height: side)
                .contentShape(.circle)
                .onContinuousHover { phase in
                    if case let .active(point) = phase { self.hovered = Self.hour(at: point, in: side) } else { self.hovered = nil }
                }
                .padding(.horizontal, (geo.size.width - side) / 2)
            }
            .aspectRatio(1, contentMode: .fit)
            .padding(22)
            .overlay { self.dial }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Plays by hour. " + self.hours.enumerated().filter { $0.element > 0 }.map { "\(Self.name($0.offset)), \(plays($0.element))" }.joined(separator: ". "))
    }

    /// The disc is dark in both appearances, so its bars are always the bright ink.
    private var barColor: Color { InkStore.shared.current(.dark).spot }

    private var dial: some View {
        ZStack {
            Text("Midnight").frame(maxHeight: .infinity, alignment: .top)
            Text("Noon").frame(maxHeight: .infinity, alignment: .bottom)
            Text("6 pm").fixedSize().rotationEffect(.degrees(-90)).frame(width: 16).frame(maxWidth: .infinity, alignment: .leading)
            Text("6 am").fixedSize().rotationEffect(.degrees(90)).frame(width: 16).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(self.surface.dim).allowsHitTesting(false)
    }
}

/// Plays per day, or per month over long stretches.
struct PlaysChart: View {
    let stats: ListeningSummary
    @Environment(\.surface) private var surface
    @State private var hovered: Int?

    private func name(_ span: ListeningSummary.Span) -> String {
        self.stats.isMonthly ? span.start.formatted(.dateTime.month(.wide).year()) : span.start.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    var body: some View {
        let spans = self.stats.timeline
        let most = max(spans.map(\.count).max() ?? 1, 1)
        let best = spans.lastIndex { $0.count == most } ?? 0
        let shown = self.hovered ?? best
        VStack(alignment: .leading, spacing: 14) {
            if spans.indices.contains(shown) {
                Text("\(plays(spans[shown].count)) \(self.stats.isMonthly ? "in" : "on") \(self.name(spans[shown]))")
                    .font(.display(27)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            }
            HStack(alignment: .bottom, spacing: spans.count > 20 ? 2 : 4) {
                ForEach(Array(spans.enumerated()), id: \.element.id) { index, span in
                    UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                        .fill(index == shown ? self.surface.spot : span.count == 0 ? self.surface.faint : self.surface.dim)
                        .frame(maxWidth: 34).frame(height: span.count == 0 ? 2 : max(6, 190 * CGFloat(span.count) / CGFloat(most)))
                        .frame(maxWidth: .infinity, minHeight: 190, alignment: .bottom)
                        .contentShape(.rect)
                        .onHover { inside in if inside { self.hovered = index } else if self.hovered == index { self.hovered = nil } }
                        .accessibilityElement().accessibilityLabel("\(self.name(span)), \(plays(span.count))")
                }
            }
            HStack {
                if let first = spans.first { Text(first.start.formatted(self.stats.isMonthly ? .dateTime.month().year() : .dateTime.day().month())) }
                Spacer()
                Text(self.stats.isMonthly ? "This month" : "Today")
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(self.surface.dim).accessibilityHidden(true)
        }
    }
}

/// Where the music came from. One bar, each part named beneath it.
struct ServiceSplit: View {
    let sources: [(source: MusicSource, count: Int)]
    @Environment(\.surface) private var surface

    var body: some View {
        let total = max(self.sources.map(\.count).reduce(0, +), 1)
        VStack(alignment: .leading, spacing: 11) {
            GeometryReader { geo in
                let gaps = CGFloat(self.sources.count - 1) * 2
                HStack(spacing: 2) {
                    ForEach(Array(self.sources.enumerated()), id: \.element.source) { index, item in
                        RoundedRectangle(cornerRadius: 4).fill(self.shade(index))
                            .frame(width: max(4, (geo.size.width - gaps) * CGFloat(item.count) / CGFloat(total)))
                    }
                }
            }
            .frame(height: 12)
            HStack(spacing: 18) {
                ForEach(Array(self.sources.enumerated()), id: \.element.source) { index, item in
                    HStack(spacing: 6) {
                        Image(systemName: item.source.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(self.shade(index))
                        Text(item.source.title).fontWeight(.semibold)
                        Text((Double(item.count) / Double(total)).formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(self.surface.dim)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func shade(_ index: Int) -> Color { [self.surface.spot, self.surface.dim, self.surface.text][min(index, 2)] }
}

// MARK: - Songs

/// The three you played most as records, the rest as a list. Bars compare plays.
struct SongShelf: View {
    let songs: [ListeningSummary.Entry]
    let play: (ListeningSummary.Entry) -> Void
    @Environment(\.surface) private var surface
    @Environment(\.pageWidth) private var pageWidth

    var body: some View {
        let most = max(self.songs.first?.count ?? 1, 1)
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(self.songs.prefix(3)) { entry in
                    CoverTile(title: entry.song.title, subtitle: "\(ArtistCredits.shared.name(for: entry.song)), \(entry.plays)",
                              url: entry.song.highResThumbnailURL ?? entry.song.thumbnailURL,
                              localID: entry.song.source == .files ? entry.song.videoId : nil, open: { self.play(entry) })
                        .frame(maxWidth: 260)
                }
            }
            VStack(spacing: 0) {
                ForEach(self.songs.dropFirst(3)) { entry in
                    PlayedRow(entry: entry, share: CGFloat(entry.count) / CGFloat(most), barWidth: min(220, self.pageWidth * 0.24)) { self.play(entry) }
                }
            }
            .padding(.horizontal, -8)
        }
    }
}

private struct PlayedRow: View {
    let entry: ListeningSummary.Entry
    let share: CGFloat
    let barWidth: CGFloat
    let action: () -> Void
    @Environment(\.surface) private var surface
    @State private var hovering = false

    var body: some View {
        Button(action: self.action) {
            HStack(spacing: 14) {
                Sleeve(song: self.entry.song, radius: 6).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(self.entry.song.title).font(.system(size: 14, weight: .semibold))
                    Text(ArtistCredits.shared.name(for: self.entry.song)).font(.system(size: 12)).foregroundStyle(self.surface.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Capsule().fill(self.hovering ? self.surface.spot : self.surface.dim).frame(width: max(6, self.barWidth * self.share), height: 6)
                    .frame(width: self.barWidth, alignment: .leading)
                Text(self.entry.plays).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(self.surface.dim)
                    .frame(width: 58, alignment: .trailing)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(self.hovering ? self.surface.hover : .clear, in: .rect(cornerRadius: 12)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { self.hovering = $0 }
        .accessibilityLabel("\(self.entry.song.title), \(self.entry.plays)")
    }
}

// MARK: - Image to share

/// 4:5 picture: your first artist's photo, the total, and the names and records under it.
struct StatsCard: View {
    let stats: ListeningSummary
    let caption: String
    let photo: CGImage?
    let sleeves: [CGImage]
    let ink: Ink

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            self.ink.field
            if let photo {
                Image(decorative: photo, scale: 1).resizable().scaledToFill().frame(width: 1080, height: 1350).clipped()
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .black.opacity(0.1), location: 0.25), .init(color: .black.opacity(0.92), location: 0.72)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("My \(self.caption) in music").font(.system(size: 32, weight: .semibold)).opacity(0.85)
                    Text(self.stats.listeningTime ?? plays(self.stats.plays)).font(.display(190)).lineLimit(1).minimumScaleFactor(0.4)
                }
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(self.stats.artists.prefix(5)) { Text($0.id).font(.display(52)).lineLimit(1).minimumScaleFactor(0.5) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(150), spacing: 12), count: 2), spacing: 12) {
                        ForEach(Array(self.sleeves.prefix(4).enumerated()), id: \.offset) { _, sleeve in
                            Image(decorative: sleeve, scale: 1).resizable().scaledToFill().frame(width: 150, height: 150).clipShape(.rect(cornerRadius: 14))
                        }
                    }
                    .frame(width: 312)
                }
                Text("GlassMusic").font(.system(size: 26, weight: .semibold)).opacity(0.7)
            }
            .foregroundStyle(.white).padding(64)
        }
        .frame(width: 1080, height: 1350)
    }

    @MainActor
    static func export(_ stats: ListeningSummary, period: ListeningPeriod, ink: Ink, client: YTMusicClient) async -> String? {
        var photo: CGImage?
        if let first = stats.artists.first {
            await ArtistPhotos.shared.load(first, client: client)
            let url = ArtistCredits.shared.photo(for: first.id) ?? ArtistPhotos.shared.cached(first)
            photo = await Self.picture(url, song: first.song)
        }
        var sleeves: [CGImage] = []
        for entry in stats.songs.prefix(4) {
            if let image = await Self.picture(nil, song: entry.song) { sleeves.append(image) }
        }
        let card = StatsCard(stats: stats, caption: period == .all ? "life" : period.sentence.replacingOccurrences(of: "the ", with: ""), photo: photo, sleeves: sleeves, ink: ink)
        guard let image = ImageRenderer(content: card).cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return "The image couldn't be drawn." }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "My listening.png"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do { try png.write(to: url) } catch { return "The image couldn't be saved. \(error.localizedDescription)" }
        return nil
    }

    @MainActor
    private static func picture(_ url: URL?, song: Song) async -> CGImage? {
        if let url, let image = await ImageStore.shared.image(for: url) { return image }
        if song.source == .files { return LocalLibraryStore.shared.artwork(for: song.videoId).flatMap { ImageStore.downsample($0) } }
        guard let art = song.highResThumbnailURL ?? song.thumbnailURL else { return nil }
        return await ImageStore.shared.image(for: art)
    }
}
