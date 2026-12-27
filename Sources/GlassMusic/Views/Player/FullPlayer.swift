import SwiftUI

/// The sleeve fills the window. Lyrics and controls float over it on glass.
struct FullPlayer: View {
    let client: YTMusicClient
    let lyrics: LyricsModel
    @Binding var panel: PlayerPanel
    let namespace: Namespace.ID
    let close: () -> Void
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface

    var body: some View {
        GeometryReader { geo in
            let side = min(520, geo.size.width * 0.42)
            ZStack {
                Backdrop()
                CurrentSleeve(large: true).matchedGeometryEffect(id: "sleeve", in: self.namespace)
                    .frame(width: geo.size.width, height: geo.size.height)
                VStack(spacing: Metrics.gap) {
                    HStack(alignment: .top, spacing: 0) {
                        Button("Close full player", systemImage: "chevron.down", action: self.close)
                            .buttonStyle(TransportStyle(size: 38, symbol: 15)).panelGlass(in: .circle, isOverArtwork: true)
                            .help("Close full player (Esc)").padding(.leading, 82)
                        Spacer(minLength: 0)
                        self.side(size: min(34, max(22, side * 0.062))).frame(width: side)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    self.controls
                }
                .padding(Metrics.gap + 4)
            }
        }
        .onExitCommand(perform: self.close)
    }

    private func side(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                TextTabs(items: [(.lyrics, "Lyrics"), (.queue, "Up Next")], selection: self.$panel)
                Spacer()
                if self.panel == .lyrics { LyricsMenu(lyrics: self.lyrics) } else { QueueMenu() }
            }
            if let error = self.lyrics.enhancementError, self.panel == .lyrics {
                Text(error).font(.system(size: 12)).padding(.top, 6)
            }
            Group {
                switch self.panel {
                case .lyrics: LyricsPane(lyrics: self.lyrics, size: size)
                case .queue: QueueList()
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 8)
        }
        .padding(18)
        .frame(maxHeight: .infinity)
        .panelGlass(in: .rect(cornerRadius: Metrics.panelRadius), isOverArtwork: true)
    }

    private var controls: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 3) {
                Text(self.player.currentTrack?.title ?? "Nothing playing").font(.display(30)).lineLimit(1).minimumScaleFactor(0.6)
                ArtistLine(song: self.player.currentTrack, detail: self.player.currentStreamInfo?.displayBadge)
            }
            .frame(minWidth: 150, maxWidth: 270, alignment: .leading)
            TransportButtons(size: 50)
            PlayerTimeline(sung: self.lyrics.sung, height: 18).frame(minWidth: 180).padding(.top, 14)
            PlayerTools(client: self.client, volumeWidth: 80).frame(width: 268)
        }
        .padding(.leading, 26).padding(.trailing, 16).frame(height: 88)
        .panelGlass(in: .rect(cornerRadius: 32), isOverArtwork: true)
    }
}
