import AppIntents
import ImageIO
import SwiftUI
import WidgetKit

struct SharedNowPlayingState: Codable, Sendable {
    let videoId: String
    let title: String
    let artist: String
    let thumbnailURL: String?
    let isPlaying: Bool
    let progress: TimeInterval
    let duration: TimeInterval
    let updatedAt: Date
    var field: [Double]?
    var onField: [Double]?
}

enum WidgetBridgeClient {
    static var stateFileURL: URL {
        // Sandboxed app + widget share data through an App Group container. The group ID comes
        // from Info.plist (GMAppGroupIdentifier = $(TeamIdentifierPrefix)…, filled in by Xcode).
        if let group = Bundle.main.object(forInfoDictionaryKey: "GMAppGroupIdentifier") as? String,
           !group.isEmpty, !group.contains("$("),
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        {
            return container.appendingPathComponent("now_playing.json")
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("GlassMusic", isDirectory: true)
            .appendingPathComponent("now_playing.json")
    }

    static func loadState() -> SharedNowPlayingState? {
        guard let data = try? Data(contentsOf: Self.stateFileURL) else { return nil }
        return try? JSONDecoder().decode(SharedNowPlayingState.self, from: data)
    }

    static func sendCommand(_ command: String) {
        // Widget bundle ID is "<app bundle ID>.widget"; commands go to that app only.
        let widgetID = Bundle.main.bundleIdentifier ?? "com.glassmusic.app.widget"
        let appID = widgetID.hasSuffix(".widget") ? String(widgetID.dropLast(".widget".count)) : widgetID
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(appID).widgetCommand.\(command)"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

struct GlassMusicWidgetCommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Control GlassMusic Playback"

    @Parameter(title: "Command")
    var command: String

    init() {
        self.command = "togglePlayPause"
    }

    init(command: String) {
        self.command = command
    }

    func perform() async throws -> some IntentResult {
        WidgetBridgeClient.sendCommand(self.command)
        return .result()
    }
}

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let state: SharedNowPlayingState?
    var artwork: CGImage?
}

struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(
            date: Date(),
            state: SharedNowPlayingState(
                videoId: "",
                title: "GlassMusic",
                artist: "Now playing",
                thumbnailURL: nil,
                isPlaying: true,
                progress: 45,
                duration: 210,
                updatedAt: Date()
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (NowPlayingEntry) -> Void) {
        Task { completion(await Self.entry()) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<NowPlayingEntry>) -> Void) {
        Task { completion(Timeline(entries: [await Self.entry()], policy: .after(Date().addingTimeInterval(300)))) }
    }

    private static func entry() async -> NowPlayingEntry {
        let state = WidgetBridgeClient.loadState()
        var artwork: CGImage?
        if let url = state?.thumbnailURL.flatMap(URL.init(string:)), let (data, _) = try? await URLSession.shared.data(from: url),
           let source = CGImageSourceCreateWithData(data as CFData, nil)
        {
            artwork = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480,
            ] as CFDictionary)
        }
        return NowPlayingEntry(date: Date(), state: state, artwork: artwork)
    }
}

/// The sleeve, edge to edge, with its title on a strip of the record's own ink.
struct GlassMusicWidgetEntryView: View {
    let entry: NowPlayingEntry
    @Environment(\.widgetFamily) private var family

    private func color(_ parts: [Double]?, _ fallback: Color) -> Color {
        guard let parts, parts.count == 3 else { return fallback }
        return Color(.sRGB, red: parts[0], green: parts[1], blue: parts[2])
    }

    var body: some View {
        let field = self.color(self.entry.state?.field, Color(red: 0.42, green: 0.13, blue: 0.13))
        let ink = self.color(self.entry.state?.onField, .white)
        GeometryReader { geo in
            if self.family == .systemSmall {
                VStack(spacing: 0) {
                    self.sleeve(ink).frame(width: geo.size.width, height: geo.size.height - 50)
                        .overlay(alignment: .bottomTrailing) { self.button("togglePlayPause", self.playIcon, 34).background(field, in: .circle).padding(8) }
                    self.title(size: 17).padding(.horizontal, 13).frame(width: geo.size.width, height: 50, alignment: .leading)
                }
            } else {
                HStack(spacing: 0) {
                    self.sleeve(ink).frame(width: geo.size.height, height: geo.size.height)
                    VStack(alignment: .leading, spacing: 0) {
                        self.title(size: 25)
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            self.button("previous", "backward.fill", 32)
                            self.button("togglePlayPause", self.playIcon, 40)
                            self.button("next", "forward.fill", 32)
                        }
                        .padding(.leading, -8)
                    }
                    .padding(.horizontal, 16).padding(.top, 15).padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .foregroundStyle(ink)
        .containerBackground(field, for: .widget)
    }

    private var playIcon: String { self.entry.state?.isPlaying == true ? "pause.fill" : "play.fill" }

    @ViewBuilder
    private func sleeve(_ ink: Color) -> some View {
        Color.clear.overlay {
            if let artwork = self.entry.artwork {
                Image(decorative: artwork, scale: 1).resizable().scaledToFill()
            } else {
                ZStack {
                    ink.opacity(0.10)
                    Circle().fill(ink.opacity(0.14)).padding(36)
                    Circle().fill(ink.opacity(0.4)).frame(width: 8)
                }
            }
        }
        .clipped()
    }

    private func title(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(self.entry.state?.title ?? "Nothing playing").font(.system(size: size, weight: .heavy).width(.compressed))
                .lineLimit(self.family == .systemSmall ? 1 : 2)
            Text(self.entry.state?.artist ?? "Open GlassMusic").font(.system(size: 11, weight: .medium)).opacity(0.8).lineLimit(1)
        }
    }

    private func button(_ command: String, _ icon: String, _ side: CGFloat) -> some View {
        Button(intent: GlassMusicWidgetCommandIntent(command: command)) {
            Image(systemName: icon).font(.system(size: side * 0.42, weight: .bold)).frame(width: side, height: side).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(command == "togglePlayPause" ? "Play or pause" : command == "next" ? "Next" : "Previous")
    }
}

@main
struct GlassMusicWidgetBundle: WidgetBundle {
    var body: some Widget {
        GlassMusicNowPlayingWidget()
    }
}

struct GlassMusicNowPlayingWidget: Widget {
    let kind: String = "com.glassmusic.app.nowplaying"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: self.kind, provider: NowPlayingProvider()) { entry in
            GlassMusicWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("The sleeve of what's playing, with play controls.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
