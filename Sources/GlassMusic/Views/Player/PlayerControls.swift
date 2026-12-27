import AVKit
import SwiftUI

extension PlayerService {
    var isAdPlaying: Bool { self.youtubeAdVisible && self.activeSource == .youtubeMusic }
    var canSeek: Bool { self.duration > 0 && self.currentTrack?.isLive != true && !self.isAdPlaying }
}

/// Where you are in the song. With synced lyrics the line is thick where the song is sung,
/// so you can see the breaks and jump to the next verse.
struct PlayerTimeline: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    var sung: [ClosedRange<TimeInterval>] = []
    var height: CGFloat = 14

    @State private var hover: Double?
    @State private var drag: Double?
    private let motion = MotionPreference()

    /// The sung parts as they can be drawn at this width: hairline gaps close up, and specks too
    /// short to read as a bar are left to the thin line.
    nonisolated static func legible(_ sung: [ClosedRange<TimeInterval>], duration: TimeInterval, width: CGFloat) -> [ClosedRange<TimeInterval>] {
        guard duration > 0, width > 0 else { return [] }
        let second = width / duration
        var result: [ClosedRange<TimeInterval>] = []
        for range in sung {
            if let last = result.last, (range.lowerBound - last.upperBound) * second < 7 {
                result[result.count - 1] = last.lowerBound ... max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result.filter { ($0.upperBound - $0.lowerBound) * second >= 24 }
    }

    var body: some View {
        let duration = max(self.player.duration, 1)
        let played = self.drag ?? min(1, max(0, self.player.progress / duration))
        VStack(spacing: 3) {
            GeometryReader { geo in
                Canvas { context, size in
                    let sung = Self.legible(self.sung, duration: duration, width: size.width)
                    let thin = sung.isEmpty ? 5.0 : 3.0
                    func bar(_ from: Double, _ to: Double, _ h: Double, _ color: Color) {
                        guard to > from else { return }
                        let rect = CGRect(x: from * size.width, y: (size.height - h) / 2, width: (to - from) * size.width, height: h)
                        context.fill(Path(roundedRect: rect, cornerRadius: min(h, rect.width) / 2), with: .color(color))
                    }
                    func track(_ limit: Double, _ color: Color) {
                        bar(0, limit, thin, color)
                        for range in sung {
                            let from = range.lowerBound / duration, to = min(1, range.upperBound / duration)
                            bar(from, min(to, limit), size.height, color)
                        }
                    }
                    track(1, self.surface.faint)
                    if let hover = self.hover, self.drag == nil, hover > played { track(hover, self.surface.dim.opacity(0.45)) }
                    if played > 0 { track(played, self.surface.text) }
                }
                .contentShape(.rect)
                .onContinuousHover { phase in
                    if case let .active(point) = phase, self.player.canSeek {
                        self.hover = min(1, max(0, point.x / geo.size.width))
                    } else {
                        self.hover = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged {
                        guard self.player.canSeek else { return }
                        self.drag = min(1, max(0, $0.location.x / geo.size.width))
                    }
                    .onEnded { _ in
                        if let drag { self.player.seek(to: drag * duration) }
                        self.drag = nil
                    })
            }
            .frame(height: self.height)
            HStack {
                if self.player.currentTrack?.isLive == true {
                    Text(self.player.isPlaying ? "Live" : self.player.isLoading ? "Connecting…" : "Paused")
                } else if self.player.isAdPlaying {
                    Text("Ad playing")
                } else {
                    Text(((self.drag ?? self.hover).map { $0 * duration } ?? self.player.progress).clock)
                        .foregroundStyle(self.drag ?? self.hover == nil ? self.surface.dim : self.surface.text)
                    Spacer()
                    Text(self.player.duration.clock)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.system(size: 11, weight: .medium)).monospacedDigit()
            .foregroundStyle(self.surface.dim)
        }
        .opacity(self.player.currentTrack == nil ? 0.4 : 1)
        .help(self.sung.isEmpty ? "Drag to move through the song" : "Thicker parts are sung. Drag to move through the song.")
        .accessibilityRepresentation {
            Slider(value: Binding(get: { self.player.progress }, set: { self.player.seek(to: $0) }), in: 0 ... duration) { Text("Position") }
                .disabled(!self.player.canSeek)
        }
    }
}

/// Previous, play, next.
struct TransportButtons: View {
    @Environment(PlayerService.self) private var player
    var size: CGFloat = 44

    var body: some View {
        HStack(spacing: self.size * 0.18) {
            Button("Previous", systemImage: "backward.fill") { self.player.previous() }
                .buttonStyle(TransportStyle(size: self.size * 0.84, symbol: self.size * 0.34))
            Button { self.player.togglePlayPause() } label: {
                if self.player.isLoading, !self.player.isAdPlaying {
                    ProgressView().controlSize(.small)
                } else {
                    Label(self.player.isPlaying ? "Pause" : "Play", systemImage: self.player.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .buttonStyle(TransportStyle(size: self.size, symbol: self.size * 0.44))
            Button("Next", systemImage: "forward.fill") { self.player.next() }
                .buttonStyle(TransportStyle(size: self.size * 0.84, symbol: self.size * 0.34))
        }
        .disabled(self.player.currentTrack == nil)
    }
}

struct TransportStyle: ButtonStyle {
    let size: CGFloat
    let symbol: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: self.symbol, weight: .bold))
            .frame(width: self.size, height: self.size)
            .background(.primary.opacity(configuration.isPressed ? 0.22 : self.hovering ? 0.12 : 0), in: .circle)
            .contentShape(.circle)
            .opacity(self.isEnabled ? 1 : 0.4)
            .onHover { self.hovering = $0 }
    }
}

/// Shuffle, repeat, like, volume and everything that used to crowd the bottom bar.
struct PlayerTools: View {
    let client: YTMusicClient
    var volumeWidth: CGFloat? = 84
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Environment(\.openWindow) private var openWindow
    @Environment(\.media) private var media
    @State private var showEQ = false
    @State private var showSave = false
    private let fx = AudioEffectsController.shared

    var body: some View {
        HStack(spacing: 3) {
            Button("Shuffle", systemImage: "shuffle") { self.player.toggleShuffle() }
                .buttonStyle(.icon(size: 28, symbol: 12, isOn: self.player.isShuffleEnabled)).help("Shuffle")
            Button("Repeat", systemImage: self.player.repeatMode.systemImage) { self.player.cycleRepeatMode() }
                .buttonStyle(.icon(size: 28, symbol: 12, isOn: self.player.repeatMode != .off)).help("Repeat")
            if let track = self.player.currentTrack, !track.isLive {
                Button("Like", systemImage: track.likeStatus == .like ? "heart.fill" : "heart") {
                    Task { await self.player.toggleLike() }
                }
                .buttonStyle(.icon(size: 28, symbol: 13, isOn: track.likeStatus == .like))
                .help(track.likeStatus == .like ? "Remove from liked songs" : "Like")
            }
            Spacer(minLength: 6)
            Image(systemName: self.player.volume <= 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(self.surface.dim).accessibilityHidden(true)
            LineSlider(label: "Volume", value: Binding(get: { self.player.volume }, set: { self.player.setVolume($0) }))
                .frame(maxWidth: self.volumeWidth ?? .infinity)
                .padding(.trailing, 4)
                // MusicKit plays at the Mac's own volume and offers no other.
                .disabled(self.player.activeSource == .appleMusic).opacity(self.player.activeSource == .appleMusic ? 0.35 : 1)
                .help(self.player.activeSource == .appleMusic ? "Apple Music follows your Mac's volume" : "Volume")
            AirPlayRoutePicker(color: NSColor(self.surface.dim)).frame(width: 26, height: 26).help("Choose where sound plays")
            Button("Equalizer and sleep timer", systemImage: self.fx.isSleepTimerActive ? "moon.zzz.fill" : "slider.vertical.3") { self.showEQ.toggle() }
                .buttonStyle(.icon(size: 28, symbol: 12, isOn: self.fx.isEQEnabled || self.fx.isSleepTimerActive))
                .help("Equalizer and sleep timer")
                .popover(isPresented: self.$showEQ, arrowEdge: .bottom) { EqualizerPopoverView() }
            self.more
        }
        .sheet(isPresented: self.$showSave) {
            if let song = self.player.currentTrack { SaveToPlaylistSheet(song: song, client: self.client) }
        }
    }

    private var more: some View {
        Menu {
            if let song = self.player.currentTrack, !song.isLive {
                switch song.source {
                case .youtubeMusic: Button("Save to Playlist…", systemImage: "text.badge.plus") { self.showSave = true }
                case .appleMusic: Button("Add to Apple Music Library", systemImage: "plus") { self.player.addToAppleLibrary(song) }
                case .files, .radio: EmptyView()
                }
                if song.source != .files {
                    Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { self.player.startRadio(from: song) }
                }
                if let name = song.artistName {
                    Button("Go to \(name)", systemImage: "person") {
                        self.player.isExpandedPlayerPresented = false
                        self.media.openArtist(song)
                    }
                }
                if let album = song.album, let id = album.id {
                    Button("Go to Album", systemImage: "square.stack") {
                        self.player.isExpandedPlayerPresented = false
                        self.media.open(.album(Album(id: id, title: album.title, artists: song.artists, thumbnailURL: song.thumbnailURL)))
                    }
                }
                if song.source == .youtubeMusic {
                    Button("Dislike and Skip", systemImage: "hand.thumbsdown") { Task { await self.player.dislikeCurrentAndSkip() } }
                }
                Divider()
            }
            Button("Mini Player", systemImage: "pip.enter") { self.openWindow(id: "mini-player") }
            Button("Shrink to Notch", systemImage: "rectangle.topthird.inset.filled") { NotchIslandController.shared.minimizeMainWindowAndShow() }
        } label: {
            Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).font(.system(size: 13, weight: .bold))
                .foregroundStyle(self.surface.dim)
                .frame(width: 28, height: 28).contentShape(.circle)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("More")
    }
}

/// System output picker, drawn in the surface's colour.
struct AirPlayRoutePicker: NSViewRepresentable {
    var color: NSColor = .labelColor

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        for state in [AVRoutePickerView.ButtonState.normal, .normalHighlighted, .active, .activeHighlighted] {
            view.setRoutePickerButtonColor(self.color, for: state)
        }
    }
}
