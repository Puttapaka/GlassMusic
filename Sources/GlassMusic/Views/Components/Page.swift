import SwiftUI

/// Opens and plays anything a shelf can hold, so screens don't each repeat it.
struct MediaActions: Sendable {
    var open: @MainActor @Sendable (RouteDestination) -> Void = { _ in }
    var play: @MainActor @Sendable (HomeItem) -> Void = { _ in }
    /// Opens the artist of a song, looking them up when the song only has a name.
    var openArtist: @MainActor @Sendable (Song) -> Void = { _ in }

    @MainActor func select(_ item: HomeItem) {
        switch item {
        case .song: self.play(item)
        case let .playlist(playlist): self.open(.playlist(playlist))
        case let .album(album): self.open(.album(album))
        case let .artist(artist): self.open(.artist(artist))
        }
    }
}

extension EnvironmentValues {
    @Entry var media = MediaActions()
    @Entry var pageWidth: CGFloat = 800
}

/// The frame every screen shares: artwork behind, and margins that clear the floating glass.
struct Page<Accessory: View, Content: View>: View {
    let title: String
    /// Pages opened from another page get a back button that stays put.
    var showsBack = false
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    @Environment(\.shell) private var shell

    init(_ title: String, showsBack: Bool = false, @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.showsBack = showsBack
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        // Measured from the outside. A page that measured its own content would be stretched by it,
        // and push the player out of a small window.
        GeometryReader { geo in self.page(width: geo.size.width) }
            .overlay(alignment: .topLeading) {
                if self.showsBack { BackButton().padding(.leading, self.shell.leading + Metrics.pageInset - 4).padding(.top, 18) }
            }
            .background { Backdrop() }
            .ignoresSafeArea()
            .toolbar(removing: .title)
            .navigationBarBackButtonHidden()
    }

    private func page(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !self.title.isEmpty {
                    let heading = Text(self.title).font(.display(52)).lineLimit(1).accessibilityAddTraits(.isHeader)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            heading.fixedSize()
                            Spacer(minLength: 12)
                            self.accessory
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            heading.minimumScaleFactor(0.6)
                            HStack(spacing: 10) { self.accessory }
                        }
                    }
                    .padding(.bottom, 20)
                }
                VStack(alignment: .leading, spacing: 40) { self.content }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, self.shell.leading + Metrics.pageInset)
            .padding(.trailing, self.shell.trailing + Metrics.pageInset)
            .padding(.top, self.showsBack ? 66 : 24)
            .padding(.bottom, 56)
            .frame(width: width)
        }
        .scrollIndicators(.never)
        .environment(\.pageWidth, Metrics.pageWidth(in: width, self.shell))
    }
}

struct BackButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button("Back", systemImage: "chevron.left") { self.dismiss() }
            .buttonStyle(TransportStyle(size: 34, symbol: 14))
            .floatingGlass(in: .circle)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back (⌘[)")
    }
}

/// Heading and contents. The heading's optional note is a plain sentence, not a label.
struct Shelf<Content: View>: View {
    let title: String
    var note: String?
    var source: MusicSource?
    @ViewBuilder var content: Content
    @Environment(\.surface) private var surface

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .center, spacing: 8) {
                    Text(self.title).font(.display(27)).accessibilityAddTraits(.isHeader)
                    if let source { SourceMark(source: source) }
                }
                if let note { Text(note).font(.system(size: 13)).foregroundStyle(self.surface.dim) }
            }
            self.content
        }
    }
}

/// A row of covers that runs off the edge of the page.
struct CoverRow: View {
    let items: [HomeItem]
    var size: CGFloat = 156

    var body: some View {
        EdgeScroll {
            LazyHStack(alignment: .top, spacing: 18) {
                ForEach(self.items) { Cover(item: $0, size: self.size) }
            }
        }
    }
}

struct CoverGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    var minimum: CGFloat = 156
    @ViewBuilder let cell: (Item) -> Cell

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: self.minimum, maximum: self.minimum * 1.5), spacing: 18, alignment: .top)], alignment: .leading, spacing: 26) {
            ForEach(self.items) { self.cell($0) }
        }
    }
}

struct Cover: View {
    let item: HomeItem
    /// nil lets the cover fill its grid cell.
    var size: CGFloat? = 156
    @Environment(\.media) private var media

    var body: some View {
        CoverTile(title: self.item.title, subtitle: self.item.subtitle,
                  url: ThumbnailURLHelper.upscale(self.item.thumbnailURL, size: 544), localID: self.localID, isArtist: self.isArtist, size: self.size,
                  open: { self.media.select(self.item) }, play: self.isSong ? nil : { self.media.play(self.item) })
    }

    private var localID: String? { if case let .album(album) = self.item, self.item.source == .files { album.id } else { nil } }
    private var isArtist: Bool { if case .artist = self.item { true } else { false } }
    private var isSong: Bool { if case .song = self.item { true } else { false } }
}

struct CoverTile: View {
    let title: String
    let subtitle: String
    let url: URL?
    /// Files keep their artwork in the library instead of behind a URL.
    var localID: String?
    var isArtist = false
    var size: CGFloat?
    let open: () -> Void
    var play: (() -> Void)?
    @Environment(\.surface) private var surface
    @State private var hovering = false

    var body: some View {
        VStack(alignment: self.isArtist ? .center : .leading, spacing: 9) {
            Button(action: self.open) {
                Group {
                    if self.isArtist { Portrait(name: self.title, url: self.url) } else { Sleeve(url: self.url, data: self.localID.flatMap { LocalLibraryStore.shared.artwork(for: $0) }) }
                }
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if self.hovering, !self.isArtist {
                        RoundedRectangle(cornerRadius: Metrics.sleeveRadius).strokeBorder(.white.opacity(0.35), lineWidth: 1)
                    }
                }
            }
            .buttonStyle(.plain)
            .overlay(alignment: self.isArtist ? .bottom : .bottomTrailing) {
                if self.hovering {
                    Button("Play \(self.title)", systemImage: "play.fill", action: self.play ?? self.open)
                        .buttonStyle(TransportStyle(size: 40, symbol: 15))
                        .floatingGlass(in: .circle)
                        .padding(9)
                }
            }
            VStack(alignment: self.isArtist ? .center : .leading, spacing: 2) {
                Text(self.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(self.subtitle).font(.system(size: 12)).foregroundStyle(self.surface.dim).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: self.isArtist ? .center : .leading)
        }
        .frame(width: self.size)
        .contentShape(.rect)
        .onHover { self.hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .help(self.title)
    }
}

/// One line of a track listing.
struct SongRow: View {
    let song: Song
    var number: Int?
    var showsArt = true
    var isCurrent: Bool?
    var compact = false
    var trailing: String?
    /// The same song on other services, best first. Empty when there is only this one.
    var versions: [Song] = []
    var remove: (() -> Void)?
    let action: () -> Void

    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Environment(\.pageWidth) private var pageWidth
    @State private var hovering = false

    var body: some View {
        let current = self.isCurrent ?? (self.player.currentTrack?.videoId == self.song.videoId)
        Button(action: self.action) {
            HStack(spacing: self.compact ? 10 : 14) {
                if let number {
                    ZStack {
                        if current { PlayingMark(isPlaying: self.player.isPlaying) }
                        else if self.hovering { Image(systemName: "play.fill").font(.system(size: 11)) }
                        else { Text(number.formatted()).font(.display(17, weight: .bold)).monospacedDigit().foregroundStyle(self.surface.dim) }
                    }
                    .frame(width: 26, alignment: .leading)
                }
                if self.showsArt {
                    Sleeve(song: self.song, radius: 6).frame(width: self.compact ? 34 : 40, height: self.compact ? 34 : 40)
                        .overlay {
                            if self.number == nil, current || self.hovering {
                                ZStack {
                                    Color.black.opacity(0.5)
                                    if current { PlayingMark(isPlaying: self.player.isPlaying).foregroundStyle(.white) }
                                    else { Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(.white) }
                                }
                                .clipShape(.rect(cornerRadius: 6))
                            }
                        }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(self.song.title).font(.system(size: self.compact ? 13 : 14, weight: .semibold))
                        .foregroundStyle(current ? self.surface.spot : self.surface.text)
                    if !self.song.artists.isEmpty { Text(self.song.artistsDisplay).font(.system(size: 12)).foregroundStyle(self.surface.dim) }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                // Without art this is an album's own page, where its name would repeat on every line.
                if !self.compact, self.showsArt, self.pageWidth > 620, let album = self.song.album?.title, !album.isEmpty {
                    Text(album).font(.system(size: 12)).foregroundStyle(self.surface.dim).lineLimit(1)
                        .frame(width: self.pageWidth * 0.26, alignment: .leading)
                }
                HStack(spacing: 6) {
                    ForEach(self.versions.isEmpty ? [self.song] : self.versions, id: \.videoId) { SourceMark(source: $0.source) }
                }
                if self.hovering, let remove {
                    Button("Remove from queue", systemImage: "xmark", action: remove).buttonStyle(.icon(size: 22, symbol: 9))
                } else if let label = self.trailing ?? (self.song.formattedDuration.isEmpty ? nil : self.song.formattedDuration) {
                    Text(label).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(self.surface.dim).fixedSize()
                }
            }
            .padding(.horizontal, 8).padding(.vertical, self.compact ? 5 : 7)
            .background(self.hovering || (current && self.compact) ? self.surface.hover : .clear, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { self.hovering = $0 }
        .accessibilityLabel("\(self.song.title), \(self.song.artistsDisplay)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .contextMenu {
            Button("Play", systemImage: "play.fill", action: self.action)
            ForEach(self.versions.dropFirst(), id: \.videoId) { version in
                Button("Play from \(version.source.title)", systemImage: version.source.symbol) { self.player.play(song: version, inQueue: [version]) }
            }
            if !self.song.isLive {
                Button("Play Next", systemImage: "text.insert") { self.player.playNext(self.song) }
                Button("Add to Queue", systemImage: "text.append") { self.player.addToQueue(self.song) }
                Divider()
                if self.song.source != .files {
                    Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { self.player.startRadio(from: self.song) }
                }
                if self.song.source == .appleMusic, !self.song.videoId.hasPrefix("applemusic://i.") {
                    Button("Add to Apple Music Library", systemImage: "plus") { self.player.addToAppleLibrary(self.song) }
                }
            }
        }
    }
}

struct PlayingMark: View {
    let isPlaying: Bool
    private let motion = MotionPreference()
    @Environment(\.surface) private var surface
    var body: some View {
        Image(systemName: self.isPlaying ? "waveform" : "pause.fill")
            .font(.system(size: 13, weight: .bold))
            .symbolEffect(.variableColor.iterative, isActive: self.isPlaying && !self.motion.isReduced)
            .accessibilityLabel(self.isPlaying ? "Playing" : "Paused")
    }
}

/// Track listing. Rows sit flush with the page's left edge.
struct TrackList: View {
    let songs: [Song]
    var showsArt = true
    @Environment(PlayerService.self) private var player

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(self.songs.enumerated()), id: \.offset) { index, song in
                SongRow(song: song, number: index + 1, showsArt: self.showsArt) { self.player.play(song: song, inQueue: self.songs) }
            }
        }
        .padding(.horizontal, -8)
    }
}

/// Songs in columns of three that scroll sideways: dense, for lists you skim.
struct SongColumns: View {
    let songs: [Song]
    @Environment(PlayerService.self) private var player
    @Environment(\.pageWidth) private var pageWidth

    var body: some View {
        let columns = max(1, (self.pageWidth / 330).rounded(.down))
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(54), spacing: 0), count: min(4, max(1, self.songs.count))), spacing: 14) {
                ForEach(self.songs) { song in
                    SongRow(song: song, compact: false) { self.player.play(song: song, inQueue: self.songs) }
                        .environment(\.pageWidth, 0)
                        .frame(width: (self.pageWidth - 14 * (columns - 1)) / columns - (self.songs.count > Int(columns) * 4 ? 26 : 0))
                }
            }
            .padding(.trailing, 28)
        }
        .padding(.leading, -8)
        // Text fades at the page's edge. Only covers run on under the glass.
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0.94), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
        }
    }
}
