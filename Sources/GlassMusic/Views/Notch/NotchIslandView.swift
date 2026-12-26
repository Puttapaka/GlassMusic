import SwiftUI

struct NotchIslandView: View {
    @Environment(PlayerService.self) private var playerService
    private var controller = NotchIslandController.shared
    private let inkStore = InkStore.shared
    private let motion = MotionPreference()

    private var isExpanded: Bool {
        self.controller.isExpanded
    }

    private var currentWidth: CGFloat {
        self.isExpanded ? self.controller.expandedWidth : self.controller.compactWidth
    }

    private var currentHeight: CGFloat {
        self.isExpanded ? self.controller.expandedHeight : self.controller.notchHeight
    }

    private var cornerRadius: CGFloat {
        self.isExpanded ? 26 : 14
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: self.cornerRadius,
            bottomTrailingRadius: self.cornerRadius,
            topTrailingRadius: 0,
            style: .continuous
        )

        ZStack(alignment: .top) {
            self.compactContent
                .opacity(self.isExpanded ? 0 : 1)
                .scaleEffect(self.isExpanded ? 0.9 : 1.0, anchor: .top)
                .allowsHitTesting(!self.isExpanded)
                .accessibilityHidden(self.isExpanded)

            self.expandedContent
                .opacity(self.isExpanded ? 1 : 0)
                .scaleEffect(self.isExpanded ? 1.0 : 0.88, anchor: .top)
                .allowsHitTesting(self.isExpanded)
                .accessibilityHidden(!self.isExpanded)
        }
        .frame(width: self.currentWidth, height: self.currentHeight, alignment: .top)
        .background {
            shape.fill(.black)
        }
        .clipShape(shape)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(shape)
        .onHover { hovering in
            self.controller.handleHover(hovering)
        }
        .animation(self.motion.animation(.spring(response: 0.48, dampingFraction: 0.82)), value: self.isExpanded)
        .environment(\.ink, self.inkStore.current(.dark))
        .environment(\.surface, Self.surface(self.inkStore.current(.dark)))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    /// Black, because it has to disappear into the notch. The record's ink shows in the marks.
    private static func surface(_ ink: Ink) -> Surface {
        Surface(text: .white, dim: .white.opacity(0.66), faint: .white.opacity(0.24), spot: ink.spot, onSpot: ink.onSpot, hover: .white.opacity(0.12))
    }

    private var compactContent: some View {
        HStack(spacing: 0) {
            CurrentSleeve(radius: 3).frame(width: 20, height: 20).padding(.leading, 12)
            Spacer(minLength: 164)
            PlayingMark(isPlaying: self.playerService.isPlaying)
                .foregroundStyle(self.inkStore.current(.dark).spot).padding(.trailing, 14)
        }
        .frame(width: self.controller.compactWidth, height: self.controller.notchHeight)
    }

    private var expandedContent: some View {
        HStack(alignment: .top, spacing: 14) {
            CurrentSleeve(radius: 3).frame(width: 112, height: 112)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 2) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(self.playerService.currentTrack?.title ?? "Nothing playing").font(.display(21))
                        Text(self.playerService.currentTrack?.artistsDisplay ?? "GlassMusic").font(.system(size: 12, weight: .medium)).opacity(0.66)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    if let track = self.playerService.currentTrack, !track.isLive {
                        Button("Like", systemImage: track.likeStatus == .like ? "heart.fill" : "heart") { Task { await self.playerService.toggleLike() } }
                            .buttonStyle(.icon(size: 26, symbol: 12, isOn: track.likeStatus == .like))
                    }
                    Button("Open GlassMusic", systemImage: "arrow.up.left.and.arrow.down.right") { self.controller.restoreMainWindow() }
                        .buttonStyle(.icon(size: 26, symbol: 11)).help("Open GlassMusic")
                }
                Spacer(minLength: 2)
                PlayerTimeline(height: 8)
                TransportButtons(size: 34).frame(maxWidth: .infinity)
            }
        }
        .frame(height: 112)
        .padding(.horizontal, 18)
        .padding(.top, self.controller.notchHeight + 10)
        .padding(.bottom, 16)
        .frame(width: self.controller.expandedWidth, height: self.controller.expandedHeight, alignment: .top)
    }
}
