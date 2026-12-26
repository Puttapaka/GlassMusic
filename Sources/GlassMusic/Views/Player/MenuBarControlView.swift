import SwiftUI

struct MenuBarControlView: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var scheme
    private let inkStore = InkStore.shared

    var body: some View {
        let ink = self.inkStore.current(self.scheme)
        HStack(alignment: .top, spacing: 0) {
            CurrentSleeve(radius: 12).frame(width: 128, height: 128).padding(10)
            VStack(alignment: .leading, spacing: 0) {
                Text(self.player.currentTrack?.title ?? "Nothing playing").font(.display(22)).lineLimit(2).minimumScaleFactor(0.8)
                Text(self.player.currentTrack?.artistsDisplay ?? "Open GlassMusic to pick a song").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink.dim).lineLimit(1).padding(.top, 2)
                Spacer(minLength: 6)
                PlayerTimeline(height: 8)
                HStack(spacing: 0) {
                    TransportButtons(size: 34).padding(.leading, -7)
                    Spacer()
                    Button("Shrink to notch", systemImage: "rectangle.topthird.inset.filled") { NotchIslandController.shared.minimizeMainWindowAndShow() }
                        .buttonStyle(.icon(size: 26, symbol: 12)).help("Shrink to notch")
                    Button("Open GlassMusic", systemImage: "macwindow") { NotchIslandController.shared.restoreMainWindow() }
                        .buttonStyle(.icon(size: 26, symbol: 12)).help("Open GlassMusic").padding(.trailing, -6)
                }
            }
            .padding(.leading, 6).padding(.trailing, 14).padding(.top, 11).padding(.bottom, 6)
        }
        .frame(width: 372, height: 148)
        .background { Backdrop() }
        .environment(\.scene, self.inkStore.backdrop)
        .environment(\.isOnGlass, true)
        .page(ink)
    }
}
