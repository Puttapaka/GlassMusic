import AppKit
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
    /// The record's field colour and the colour of type on it, as sRGB components.
    var field: [Double]?
    var onField: [Double]?
}

@MainActor
final class WidgetStateBridge {
    static let shared = WidgetStateBridge()

    private static let commandNotification = Notification.Name("com.glassmusic.app.widgetCommand")

    private weak var playerService: PlayerService?
    private var observer: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    nonisolated static var stateFileURL: URL {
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

    func configure(playerService: PlayerService) {
        self.playerService = playerService
        guard self.observer == nil else { return }

        // Sandboxed apps can't receive userInfo on distributed notifications, so each command is
        // its own notification name, scoped to this edition's bundle ID.
        let base = Bundle.main.bundleIdentifier ?? "com.glassmusic.app"
        for command in ["togglePlayPause", "next", "previous"] {
            self.observers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("\(base).widgetCommand.\(command)"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
            Task { @MainActor in
                guard let player = self?.playerService else { return }
                switch command {
                case "togglePlayPause": player.togglePlayPause()
                case "next": player.next()
                case "previous": player.previous()
                default: break
                }
            }
            })
        }
        self.observer = self.observers.first
    }

    private static func components(_ color: Color) -> [Double]? {
        NSColor(color).usingColorSpace(.sRGB).map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)] }
    }

    func publish(track: Song?, isPlaying: Bool, progress: TimeInterval, duration: TimeInterval) {
        let url = Self.stateFileURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if let track {
            let ink = InkStore.shared.current(.dark)
            let state = SharedNowPlayingState(
                videoId: track.videoId,
                title: track.title,
                artist: track.artistsDisplay,
                thumbnailURL: (track.highResThumbnailURL ?? track.thumbnailURL)?.absoluteString,
                isPlaying: isPlaying,
                progress: progress,
                duration: duration,
                updatedAt: Date(),
                field: Self.components(ink.field),
                onField: Self.components(ink.onField)
            )
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: url, options: .atomic)
            }
        } else {
            try? FileManager.default.removeItem(at: url)
        }

        WidgetCenter.shared.reloadAllTimelines()
    }
}
