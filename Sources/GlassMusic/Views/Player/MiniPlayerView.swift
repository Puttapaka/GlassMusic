import SwiftUI

/// The sleeve with a slip of glass over its foot. Controls appear while the pointer is there.
struct MiniPlayerView: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var scheme
    private let inkStore = InkStore.shared
    private let motion = MotionPreference()
    @State private var hovering = false

    var body: some View {
        let ink = self.inkStore.current(self.scheme)
        ZStack(alignment: .bottom) {
            Backdrop()
            CurrentSleeve()
            VStack(alignment: .leading, spacing: 1) {
                Text(self.player.currentTrack?.title ?? "Nothing playing").font(.display(21))
                Text(self.player.currentTrack?.artistsDisplay ?? "GlassMusic").font(.system(size: 12, weight: .medium)).foregroundStyle(ink.dim)
                if self.hovering || !self.player.isPlaying {
                    TransportButtons(size: 40).frame(maxWidth: .infinity).padding(.top, 4).transition(.opacity)
                }
                PlayerTimeline(height: 8).padding(.top, 6)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            .panelGlass(in: .rect(cornerRadius: 18), isOverArtwork: true)
            .padding(8)
        }
        .frame(width: 296, height: 296)
        // The window adds its title bar to this height, and the sleeve starts underneath it.
        .frame(height: 264, alignment: .top)
        .environment(\.scene, self.inkStore.backdrop)
        .page(ink)
        .ignoresSafeArea()
        .onHover { self.hovering = $0 }
        .animation(self.motion.animation(.easeOut(duration: 0.15)), value: self.hovering)
    }
}
