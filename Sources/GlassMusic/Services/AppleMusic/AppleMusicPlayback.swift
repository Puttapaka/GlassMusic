import Foundation
@preconcurrency import MusicKit

/// Plays one Apple Music song or station at a time. GlassMusic's own queue decides what comes
/// next, which is what lets an Apple Music song be followed by one from another service.
@MainActor
final class AppleMusicPlayback: AppleMusicTransport {
    static let shared = AppleMusicPlayback()

    private let player = ApplicationMusicPlayer.shared
    private weak var playerService: PlayerService?
    private var task: Task<Void, Never>?
    /// Set by our own pause, so silence at the end of a song can be told apart from a pause.
    private var pausedByUser = false

    private init() {}

    func configure(playerService: PlayerService) {
        self.playerService = playerService
        playerService.appleMusicTransport = self
        Task { await AppleMusicService.shared.refreshSubscription() }
    }

    func play(_ song: Song, at position: TimeInterval) {
        self.task?.cancel()
        self.pausedByUser = false
        self.task = Task { await self.run(song, at: position) }
    }

    private func run(_ song: Song, at position: TimeInterval) async {
        let service = AppleMusicService.shared
        func fail(_ message: String) {
            guard !Task.isCancelled else { return }
            self.playerService?.reportAppleMusicError(message)
        }
        guard service.isAuthorized else { return fail("Connect Apple Music to play this. It's in Settings, under Accounts.") }
        if service.needsPrivacyNotice {
            // It may have been accepted since the last request.
            await service.refreshSubscription()
            _ = try? await service.home()
            if service.needsPrivacyNotice { return fail("Open the Music app once and accept Apple's privacy notice. Then this plays here.") }
        }
        // Without a subscription MusicKit accepts the song and then plays nothing.
        if service.subscriptionKnown, !service.canPlayCatalog {
            return fail("Playing songs needs an Apple Music subscription on the Apple Account signed in to this Mac.")
        }
        do {
            if song.isAppleStation {
                let station = try await service.station(id: song.videoId)
                guard !Task.isCancelled else { return }
                self.player.queue = ApplicationMusicPlayer.Queue(for: [station])
            } else {
                let playable = try await service.playableSong(for: song)
                guard !Task.isCancelled else { return }
                self.player.queue = ApplicationMusicPlayer.Queue(for: [playable])
            }
            self.player.state.repeatMode = MusicPlayer.RepeatMode.none
            self.player.state.shuffleMode = .off
            do {
                try await self.player.play()
            } catch let error as NSError where error.domain == "MPMusicPlayerControllerErrorDomain" && error.code == 6 {
                // Interrupted by the queue change just before it. The second try goes through.
                try await Task.sleep(for: .milliseconds(400))
                try await self.player.play()
            }
            guard !Task.isCancelled else { return }
            if position > 1 { self.player.playbackTime = position }
            if self.pausedByUser { self.player.pause() }
        } catch {
            if !(error is CancellationError) { fail("Apple Music couldn't play “\(song.title)”. \(AppleMusicService.describe(error))") }
            return
        }
        await self.watch(song)
    }

    /// Reports progress twice a second, and says when the song is over.
    private func watch(_ song: Song) async {
        var lastTime: TimeInterval = 0
        var hasPlayed = false
        while !Task.isCancelled {
            let time = self.player.playbackTime
            let isPlaying = self.player.state.playbackStatus == .playing
            hasPlayed = hasPlayed || (isPlaying && time > 0)
            if hasPlayed, !song.isAppleStation, !self.pausedByUser,
               Self.isOver(isPlaying: isPlaying, time: time, lastTime: lastTime, duration: song.duration ?? 0)
            {
                self.playerService?.appleMusicSongEnded()
                return
            }
            if isPlaying || time > 0 { lastTime = time }
            var live: Song?
            if song.isAppleStation, let entry = self.player.queue.currentEntry, !entry.title.isEmpty {
                live = Song(videoId: song.videoId, title: entry.title, artists: [ArtistRef(id: nil, name: entry.subtitle ?? song.title)],
                            thumbnailURL: entry.artwork?.url(width: 600, height: 600).flatMap { $0.scheme == "https" ? $0 : nil } ?? song.thumbnailURL)
            }
            if hasPlayed || self.pausedByUser { self.playerService?.updateFromAppleMusic(isPlaying: isPlaying, progress: time, live: live) }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The player stops, or pauses and rewinds, after its last song. Either only counts as an
    /// ending when the song had nearly run out, so a pause from elsewhere doesn't skip it.
    nonisolated static func isOver(isPlaying: Bool, time: TimeInterval, lastTime: TimeInterval, duration: TimeInterval) -> Bool {
        guard !isPlaying, duration > 0 else { return false }
        return max(time, lastTime) >= duration - 2.5
    }

    func pause() {
        self.pausedByUser = true
        self.player.pause()
    }

    func resume() {
        self.pausedByUser = false
        Task { try? await self.player.play() }
    }

    /// Stations pick their own next song.
    func skipInStation() { Task { try? await self.player.skipToNextEntry() } }

    func seek(to time: TimeInterval) { self.player.playbackTime = time }

    func stop() {
        self.task?.cancel()
        self.task = nil
        self.player.stop()
    }
}
