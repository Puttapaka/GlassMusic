import SwiftUI

enum PlayerPanel: String, CaseIterable {
    case queue = "Up Next"
    case lyrics = "Lyrics"
}

/// The player: a sheet of glass down the right of the window with the sleeve set into it.
struct PlayerColumn: View {
    let client: YTMusicClient
    let lyrics: LyricsModel
    @Binding var panel: PlayerPanel
    let namespace: Namespace.ID
    @Environment(PlayerService.self) private var player
    @State private var overArtwork = false

    var body: some View {
        GeometryReader { geo in
            let art = min(geo.size.width - Metrics.gap * 2, geo.size.height * 0.42)
            VStack(alignment: .leading, spacing: 0) {
                self.artwork.frame(width: geo.size.width - Metrics.gap * 2, height: art)
                VStack(alignment: .leading, spacing: 0) {
                    self.title.padding(.top, 14)
                    PlayerTimeline(sung: self.lyrics.sung, height: 12).padding(.top, 10)
                    TransportButtons(size: 48).frame(maxWidth: .infinity).padding(.top, 2)
                    PlayerTools(client: self.client).padding(.horizontal, -6).padding(.top, 4)
                    HStack(spacing: 4) {
                        TextTabs(items: PlayerPanel.allCases.map { ($0, $0.rawValue) }, selection: self.$panel, size: 12)
                        Spacer()
                        if self.panel == .lyrics { LyricsMenu(lyrics: self.lyrics) } else { QueueMenu() }
                    }
                    .padding(.top, 10).padding(.horizontal, -4)
                    Group {
                        switch self.panel {
                        case .queue: QueueList()
                        case .lyrics: LyricsPane(lyrics: self.lyrics, size: 19)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 6)
                }
                .padding(.horizontal, 10)
            }
            .padding([.horizontal, .top], Metrics.gap)
        }
        .clipShape(.rect(cornerRadius: Metrics.panelRadius))
        .panelGlass(in: .rect(cornerRadius: Metrics.panelRadius))
    }

    private var artwork: some View {
        Button { self.player.isExpandedPlayerPresented = true } label: {
            Group {
                if self.player.isExpandedPlayerPresented {
                    Color.clear
                } else {
                    // The corner follows the panel's: same centre, one gap smaller.
                    CurrentSleeve(radius: Metrics.panelRadius - Metrics.gap).matchedGeometryEffect(id: "sleeve", in: self.namespace)
                        // Gone at once, or it shows as a second picture inside the growing one.
                        .transition(.identity)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(self.player.currentTrack == nil)
        .accessibilityLabel("Open full player")
        .onHover { self.overArtwork = $0 }
        .overlay(alignment: .topTrailing) {
            if self.overArtwork, self.player.currentTrack != nil {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .bold))
                    .frame(width: 30, height: 30).floatingGlass(in: .circle, interactive: false).padding(10)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(self.player.currentTrack?.title ?? "Nothing playing")
                .font(.display(28)).lineHeight(.multiple(factor: 1.04)).lineLimit(2).minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)
            ArtistLine(song: self.player.currentTrack, detail: self.player.currentStreamInfo?.displayBadge)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Artist names, linked where the source knows who they are.
struct ArtistLine: View {
    let song: Song?
    var detail: String?
    var size: CGFloat = 13
    @Environment(\.surface) private var surface
    @Environment(\.media) private var media
    @Environment(PlayerService.self) private var player
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let song {
                HStack(spacing: 6) {
                    if song.artistName != nil, !song.isLive {
                        Button {
                            self.player.isExpandedPlayerPresented = false
                            self.media.openArtist(song)
                        } label: { Text(song.artistsDisplay).underline(self.hovering) }
                            .buttonStyle(.plain).onHover { self.hovering = $0 }
                            .help("Go to \(song.artists[0].name)")
                    } else {
                        Text(song.artistsDisplay)
                    }
                    SourceMark(source: song.source)
                }
            } else {
                Text("Pick a song and its sleeve goes here.")
            }
            if let detail { Text(detail).font(.system(size: self.size * 0.85)).monospacedDigit() }
        }
        .font(.system(size: self.size, weight: .medium)).foregroundStyle(self.surface.dim).lineLimit(1)
    }
}

/// Artwork of the current song, wherever it comes from.
struct CurrentSleeve: View {
    @Environment(PlayerService.self) private var player
    var radius: CGFloat = 0
    /// For the full window, where the usual size would look soft.
    var large = false
    var body: some View {
        let song = self.player.currentTrack
        Sleeve(url: self.large ? song?.windowArtworkURL : song?.highResThumbnailURL ?? song?.thumbnailURL, data: self.player.currentArtworkData, radius: self.radius,
               name: song?.source == .radio ? song?.title : nil,
               preview: self.large ? song?.highResThumbnailURL ?? song?.thumbnailURL : nil)
            .id(song?.videoId)
    }
}

private extension Song {
    var windowArtworkURL: URL? {
        guard self.source == .appleMusic, let raw = self.thumbnailURL?.absoluteString else { return ThumbnailURLHelper.upscale(self.thumbnailURL, size: 1600) }
        return URL(string: raw.replacingOccurrences(of: "600x600", with: "1600x1600"))
    }
}
