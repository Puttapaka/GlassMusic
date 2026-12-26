import AppKit
import MediaPlayer

@MainActor
final class NowPlayingController {
    static let shared = NowPlayingController()

    private weak var playerService: PlayerService?
    private var isConfigured = false
    private var cachedArtworkVideoId: String?
    private var cachedArtwork: MPMediaItemArtwork?

    private init() {}

    func configure(playerService: PlayerService) {
        self.playerService = playerService
        guard !self.isConfigured else { return }
        self.isConfigured = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.playerService?.isPlaying == false {
                    self?.playerService?.togglePlayPause()
                }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.playerService?.isPlaying == true {
                    self?.playerService?.togglePlayPause()
                }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playerService?.togglePlayPause()
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playerService?.next()
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playerService?.previous()
            }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                self?.playerService?.seek(to: posEvent.positionTime)
            }
            return .success
        }
    }

    func update(
        track: Song?,
        isPlaying: Bool,
        progress: TimeInterval,
        duration: TimeInterval,
        artworkData: Data? = nil
    ) {
        let infoCenter = MPNowPlayingInfoCenter.default()
        guard let track else {
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistsDisplay,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : (track.duration ?? 0),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let albumTitle = track.album?.title {
            info[MPMediaItemPropertyAlbumTitle] = albumTitle
        }
        if self.cachedArtworkVideoId == track.videoId, let cachedArtwork {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        } else if let artworkData, let image = NSImage(data: artworkData) {
            let artwork = Self.makeArtwork(image: image)
            self.cachedArtworkVideoId = track.videoId
            self.cachedArtwork = artwork
            info[MPMediaItemPropertyArtwork] = artwork
        } else if let url = track.highResThumbnailURL ?? track.thumbnailURL {
            Task {
                await self.loadArtwork(from: url, videoId: track.videoId)
            }
        }

        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = isPlaying ? .playing : .paused
    }

    private func loadArtwork(from url: URL, videoId: String) async {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = NSImage(data: data)
        else { return }
        let artwork = Self.makeArtwork(image: image)
        self.cachedArtworkVideoId = videoId
        self.cachedArtwork = artwork
        if var current = MPNowPlayingInfoCenter.default().nowPlayingInfo {
            current[MPMediaItemPropertyArtwork] = artwork
            MPNowPlayingInfoCenter.default().nowPlayingInfo = current
        }
    }

    nonisolated private static func makeArtwork(image: NSImage) -> MPMediaItemArtwork {
        let size = image.size
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in
            image
        }
    }
}
