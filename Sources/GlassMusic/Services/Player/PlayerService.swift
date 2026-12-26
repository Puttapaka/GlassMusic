import AppKit
import Foundation
import Observation

struct PlayEvent: Codable, Sendable {
    let song: Song
    let date: Date
}

private struct SavedSession: Codable {
    let queue: [Song]
    let originalQueue: [Song]
    let currentIndex: Int
    let position: TimeInterval
    var radioStation: RadioStation?
}

enum RepeatMode: String, CaseIterable, Sendable {
    case off
    case all
    case one

    var systemImage: String {
        switch self {
        case .off: "repeat"
        case .all: "repeat"
        case .one: "repeat.1"
        }
    }

    var nextMode: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

enum PlaybackSource: Sendable {
    case none
    case youtubeMusic
    case local
    case radio
    case appleMusic
}

/// Implemented by the MusicKit-backed player so PlayerService needn't import MusicKit.
@MainActor
protocol AppleMusicTransport: AnyObject {
    func play(_ song: Song, at position: TimeInterval)
    func pause()
    func resume()
    func skipInStation()
    func seek(to time: TimeInterval)
    func stop()
}

/// One player and one queue for every source. Each song knows where it plays from, and
/// `start(_:)` hands it to the right engine.
@MainActor
@Observable
final class PlayerService {
    private(set) var activeSource: PlaybackSource = .none
    private(set) var currentTrack: Song?
    private(set) var currentLocalTrack: LocalTrack?
    private(set) var currentRadioStation: RadioStation?
    private(set) var currentStreamInfo: AudioStreamInfo?
    private(set) var currentArtworkData: Data?
    var localPlaybackError: String?

    private(set) var queue: [Song] = []
    private(set) var currentIndex: Int = 0
    private(set) var isPlaying: Bool = false
    private(set) var isLoading: Bool = false
    private(set) var progress: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    var volume: Double = 0.85
    private(set) var isShuffleEnabled: Bool = false {
        didSet { UserDefaults.standard.set(self.isShuffleEnabled, forKey: Self.shuffleDefaultsKey) }
    }

    private(set) var repeatMode: RepeatMode = .off {
        didSet { UserDefaults.standard.set(self.repeatMode.rawValue, forKey: Self.repeatDefaultsKey) }
    }

    /// Play log used by the Listening Stats page (most recent last, capped).
    private(set) var playEvents: [PlayEvent] = []
    private(set) var playEventsVersion: Int = 0
    /// Set when a queue was restored from the last session; the first Play loads it.
    private var restoredTrackNeedsLoad = false
    private var pendingResumePosition: TimeInterval?
    private var lastSessionSaveProgress: TimeInterval = 0

    var showVideoSheet: Bool = false
    var isQueuePresented: Bool = false
    var youtubeAdVisible = false
    var isLyricsPresented: Bool = false
    var isExpandedPlayerPresented: Bool = false

    private(set) var pendingVideoIdToLoad: String?
    private(set) var pendingCommands: [PlayerCommand] = []
    /// Enqueues a WebView command. Commands used to share a single slot, so e.g. a
    /// seek followed by play silently dropped the seek.
    private var pendingCommand: PlayerCommand? {
        get { self.pendingCommands.last }
        set {
            guard let newValue else { return }
            switch newValue {
            case .seek, .setVolume, .setRate, .applyEQ:
                // Only the latest value of continuous settings matters.
                self.pendingCommands.removeAll { Self.sameKind($0, newValue) }
            case .play, .pause:
                self.pendingCommands.removeAll { $0 == .play || $0 == .pause }
            case .unload:
                self.pendingCommands.removeAll()
            }
            self.pendingCommands.append(newValue)
        }
    }

    private static func sameKind(_ a: PlayerCommand, _ b: PlayerCommand) -> Bool {
        switch (a, b) {
        case (.seek, .seek), (.setVolume, .setVolume), (.setRate, .setRate), (.applyEQ, .applyEQ): true
        default: false
        }
    }

    private(set) var recentHistory: [Song] = []
    private(set) var locallyLikedSongs: [Song] = []
    private(set) var locallyUnlikedVideoIds: Set<String> = []
    private(set) var likedSongsVersion: Int = 0
    private(set) var historyVersion: Int = 0

    private static let historyDefaultsKey = "glassmusic.recentHistory.v1"
    private static let likedSongsDefaultsKey = "glassmusic.likedSongs.v1"
    private static let unlikedIdsDefaultsKey = "glassmusic.unlikedVideoIds.v1"
    private static let shuffleDefaultsKey = "glassmusic.player.shuffle"
    private static let repeatDefaultsKey = "glassmusic.player.repeat"
    private static let sessionDefaultsKey = "glassmusic.player.session.v1"
    private static let playEventsDefaultsKey = "glassmusic.player.playEvents.v1"
    private static let maxPlayEvents = 5000
    /// Unit tests construct fresh players; don't leak a saved session into them.
    private static let restoresSessionState = !ProcessInfo.processInfo.arguments.contains {
        $0.contains("xctest") || $0.contains("swiftpm-testing-helper")
    }

    enum PlayerCommand: Equatable {
        case play
        case pause
        case seek(TimeInterval)
        case setVolume(Double)
        case setRate(Double)
        case applyEQ(enabled: Bool, preamp: Float, gains: [Float])
        case unload
    }

    private var originalQueue: [Song] = []
    /// Files played from outside the library, such as one opened from Finder.
    private var openedTracks: [String: LocalTrack] = [:]
    private weak var client: YTMusicClient?
    private let localPlayer = LocalPlayer()
    private let radioPlayer = RadioStreamPlayer()
    private var isApplyingRemoteSync = false
    weak var appleMusicTransport: AppleMusicTransport?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.historyDefaultsKey),
           let decoded = try? JSONDecoder().decode([Song].self, from: data)
        {
            self.recentHistory = decoded
        }
        if let likedData = UserDefaults.standard.data(forKey: Self.likedSongsDefaultsKey),
           let decodedLiked = try? JSONDecoder().decode([Song].self, from: likedData)
        {
            self.locallyLikedSongs = decodedLiked
        }
        if let unliked = UserDefaults.standard.stringArray(forKey: Self.unlikedIdsDefaultsKey) {
            self.locallyUnlikedVideoIds = Set(unliked)
        }
        if Self.restoresSessionState {
            self.isShuffleEnabled = UserDefaults.standard.bool(forKey: Self.shuffleDefaultsKey)
            self.repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: Self.repeatDefaultsKey) ?? "") ?? .off
            if let eventsData = UserDefaults.standard.data(forKey: Self.playEventsDefaultsKey),
               let events = try? JSONDecoder().decode([PlayEvent].self, from: eventsData)
            {
                self.playEvents = events
            }
            self.restoreLastSession()
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveSession() }
            }
        }

        self.localPlayer.onProgress = { [weak self] current, total in
            guard let self, self.activeSource == .local else { return }
            self.progress = current
            if total > 0 { self.duration = total }
            if abs(current - self.lastSessionSaveProgress) >= 10 { self.saveSession() }
            ScrobblerService.shared.updateProgress(song: self.currentTrack, progress: current, duration: self.duration)
        }
        self.localPlayer.onTrackFinished = { [weak self] in
            guard let self, self.activeSource == .local else { return }
            if AudioEffectsController.shared.handleTrackEndedForSleepTimer() {
                return
            }
            self.next()
        }
        self.localPlayer.onError = { [weak self] message in
            guard let self else { return }
            self.localPlaybackError = message
            self.isPlaying = false
            self.isLoading = false
        }

        self.radioPlayer.onStatusChanged = { [weak self] playing, buffering in
            guard let self, self.activeSource == .radio else { return }
            self.isPlaying = playing
            self.isLoading = buffering
        }
        self.radioPlayer.onMetadataTitle = { [weak self] liveTitle in
            guard let self, self.activeSource == .radio, let station = self.currentRadioStation else { return }
            self.currentTrack = station.toSong(nowPlayingTitle: liveTitle)
        }
        self.radioPlayer.onError = { [weak self] message in
            guard let self, self.activeSource == .radio else { return }
            self.localPlaybackError = message
            self.isPlaying = false
            self.isLoading = false
        }

        AudioEffectsController.shared.onSleepTimerExpired = { [weak self] in
            guard let self else { return }
            if self.isPlaying {
                self.togglePlayPause()
            }
        }

        AudioEffectsController.shared.onEQChanged = { [weak self] in
            guard let self else { return }
            self.localPlayer.applyAudioEffects()
            if self.activeSource == .youtubeMusic {
                let fx = AudioEffectsController.shared
                self.pendingCommand = .applyEQ(enabled: fx.isEQEnabled, preamp: fx.preampDB, gains: fx.bandGains)
            }
        }

        AudioEffectsController.shared.onRateChanged = { [weak self] rate in
            guard let self else { return }
            self.localPlayer.applyPlaybackRate(rate)
            if self.activeSource == .youtubeMusic {
                self.pendingCommand = .setRate(rate)
            }
        }

        self.wireListenTogether()
    }

    private func wireListenTogether() {
        let lt = ListenTogetherService.shared
        lt.onApplyRemoteSync = { [weak self] trackInfo, queueInfos, shouldPlay, positionSec in
            guard let self else { return }
            self.applyRemoteSync(trackInfo: trackInfo, queueInfos: queueInfos, shouldPlay: shouldPlay, positionSec: positionSec)
        }
        lt.onSeekRemote = { [weak self] positionSec in
            guard let self else { return }
            self.isApplyingRemoteSync = true
            self.seek(to: positionSec)
            self.isApplyingRemoteSync = false
        }
        lt.onSetPlayingRemote = { [weak self] shouldPlay in
            guard let self else { return }
            self.isApplyingRemoteSync = true
            if shouldPlay != self.isPlaying {
                self.togglePlayPause()
            }
            self.isApplyingRemoteSync = false
        }
        lt.onQueryPlaybackState = { [weak self] in
            guard let self else { return (nil, [], false, 0) }
            return (self.currentTrack, self.queue, self.isPlaying, Int64(self.progress * 1000))
        }
        lt.onAppendSuggestedTrack = { [weak self] song in
            self?.addToQueue(song)
        }
    }

    private func applyRemoteSync(trackInfo: LTTrackInfo?, queueInfos: [LTTrackInfo], shouldPlay: Bool, positionSec: TimeInterval) {
        self.isApplyingRemoteSync = true
        defer { self.isApplyingRemoteSync = false }

        let songs = queueInfos.map { $0.toSong() }
        guard let trackInfo else {
            if self.isPlaying {
                self.togglePlayPause()
            }
            return
        }

        let targetSong = trackInfo.toSong()
        if self.currentTrack?.videoId != targetSong.videoId {
            let fullQueue = songs.contains(where: { $0.videoId == targetSong.videoId }) ? songs : [targetSong] + songs
            self.play(song: targetSong, inQueue: fullQueue)
        }

        if positionSec > 0.5 {
            self.seek(to: positionSec)
        }
        if !shouldPlay, self.isPlaying {
            self.pendingCommand = .pause
            self.isPlaying = false
        } else if shouldPlay, !self.isPlaying {
            self.pendingCommand = .play
            self.isPlaying = true
        }
    }

    func configure(client: YTMusicClient) {
        self.client = client
    }

    func play(song: Song, inQueue newQueue: [Song]? = nil) {
        if let newQueue, !newQueue.isEmpty {
            self.originalQueue = newQueue
            if self.isShuffleEnabled {
                var remaining = newQueue.filter { $0.videoId != song.videoId }
                remaining.shuffle()
                self.queue = [song] + remaining
                self.currentIndex = 0
            } else {
                self.queue = newQueue
                self.currentIndex = newQueue.firstIndex(where: { $0.videoId == song.videoId }) ?? 0
            }
        } else if let existingIndex = self.queue.firstIndex(where: { $0.videoId == song.videoId }) {
            self.currentIndex = existingIndex
        } else {
            self.originalQueue = [song]
            self.queue = [song]
            self.currentIndex = 0
        }
        // A song on its own, or a one-song album, carries on with something similar.
        if self.queue.count == 1, !song.isLive, song.source != .files, !self.isApplyingRemoteSync {
            Task { await self.enrichRadioQueue(for: song) }
        }
        self.start(song)
    }

    func playLocal(track: LocalTrack, inQueue newQueue: [LocalTrack]? = nil) {
        for item in newQueue ?? [track] { self.openedTracks[item.stableVideoId] = item }
        self.play(song: track.toSong(), inQueue: (newQueue ?? [track]).map { $0.toSong() })
    }

    private func localTrack(for song: Song) -> LocalTrack? {
        self.openedTracks[song.videoId] ?? LocalLibraryStore.shared.tracks.first { $0.stableVideoId == song.videoId }
    }

    /// Plays one song with whichever engine its source needs, and quiets the others.
    private func start(_ song: Song, at position: TimeInterval = 0) {
        let source = song.source.playback
        self.silence(except: source)
        self.activeSource = source
        self.restoredTrackNeedsLoad = false
        self.currentLocalTrack = nil
        self.currentRadioStation = nil
        self.currentStreamInfo = nil
        self.currentArtworkData = nil
        self.localPlaybackError = nil
        switch source {
        case .local:
            guard let track = self.localTrack(for: song) else { return self.fail(song, "“\(song.title)” is no longer in your files. Add it again to play it.") }
            self.startLocalTrack(track)
            if self.isPlaying, position > 1, position < track.duration - 2 {
                self.localPlayer.seek(to: position)
                self.progress = position
            }
        case .appleMusic:
            self.startAppleTrack(song, at: position)
        case .radio:
            guard let station = WorldRadioService.shared.station(for: song) else { return self.fail(song, "“\(song.title)” isn't in the station list any more. Find it again under Radio.") }
            self.playRadio(station)
        case .youtubeMusic, .none:
            self.startTrack(song)
            self.pendingResumePosition = position > 1 ? position : nil
        }
    }

    private func fail(_ song: Song, _ message: String) {
        self.currentTrack = song
        self.progress = 0
        self.duration = song.duration ?? 0
        self.isPlaying = false
        self.isLoading = false
        self.localPlaybackError = message
    }

    /// Stops every engine but the one about to play.
    private func silence(except next: PlaybackSource) {
        guard self.activeSource != next else { return }
        switch self.activeSource {
        case .local: self.localPlayer.stop()
        case .radio: self.radioPlayer.stop()
        case .appleMusic: self.appleMusicTransport?.stop()
        case .youtubeMusic:
            self.pendingVideoIdToLoad = nil
            self.pendingCommand = .unload
            self.youtubeAdVisible = false
        case .none: break
        }
    }

    private func startAppleTrack(_ song: Song, at position: TimeInterval) {
        self.currentTrack = song
        self.progress = position
        self.duration = song.duration ?? 0
        self.isLoading = true
        self.isPlaying = true
        if !song.isAppleStation {
            self.recordHistory(song)
            self.recordPlay(song)
            ScrobblerService.shared.trackStarted(song)
        }
        self.saveSession()
        guard let appleMusicTransport else { return }
        appleMusicTransport.play(song, at: position)
    }

    private func startLocalTrack(_ track: LocalTrack) {
        self.currentTrack = track.toSong()
        let accessibleURL: URL
        switch LocalLibraryStore.shared.resolveURLWithStatus(for: track) {
        case let .accessible(url):
            accessibleURL = url
        case .permissionDenied:
            self.localPlaybackError = AudioDecoderError.permissionDenied(track.fileURL.lastPathComponent).localizedDescription
            self.isPlaying = false
            self.isLoading = false
            return
        case .missing:
            self.localPlaybackError = AudioDecoderError.fileNotFound(track.fileURL.lastPathComponent).localizedDescription
            self.isPlaying = false
            self.isLoading = false
            return
        }

        self.currentLocalTrack = track
        self.currentTrack = track.toSong()
        self.currentArtworkData = LocalLibraryStore.shared.artworkData(for: track)
        self.progress = 0
        self.duration = track.duration
        self.isLoading = true

        do {
            let info = try self.localPlayer.play(url: accessibleURL, volume: self.volume)
            self.currentStreamInfo = info
            self.isLoading = false
            self.isPlaying = true
            self.recordHistory(track.toSong())
            self.recordPlay(track.toSong())
            self.saveSession()
            ScrobblerService.shared.trackStarted(track.toSong())
        } catch {
            self.isLoading = false
            self.isPlaying = false
            self.localPlaybackError = error.localizedDescription
        }
    }

    func playQueueEntry(at index: Int) {
        guard self.queue.indices.contains(index) else { return }
        self.currentIndex = index
        self.start(self.queue[index])
    }

    func playQueue(_ songs: [Song], startingAt index: Int = 0) {
        guard !songs.isEmpty else { return }
        let safeIndex = max(0, min(index, songs.count - 1))
        self.play(song: songs[safeIndex], inQueue: songs)
    }

    /// Live radio has no end, so there is nothing for a queue to follow.
    private var canQueue: Bool { !self.queue.isEmpty && self.currentTrack?.isLive != true }

    func playNext(_ song: Song) {
        guard self.canQueue, !song.isLive else { return self.play(song: song, inQueue: [song]) }
        self.queue.insert(song, at: min(self.currentIndex + 1, self.queue.count))
        self.saveSession()
    }

    func addToQueue(_ song: Song) {
        guard self.canQueue, !song.isLive else { return self.play(song: song, inQueue: [song]) }
        self.queue.append(song)
        self.saveSession()
    }

    func playRadio(_ station: RadioStation) {
        guard let url = URL(string: station.streamURL) else { return }
        WorldRadioService.shared.remember([station])
        self.silence(except: .radio)
        self.activeSource = .radio
        self.currentLocalTrack = nil
        self.currentRadioStation = station
        self.currentStreamInfo = nil
        self.currentArtworkData = nil
        self.localPlaybackError = nil
        let song = station.toSong()
        self.currentTrack = song
        self.queue = [song]
        self.originalQueue = [song]
        self.currentIndex = 0
        self.progress = 0
        self.duration = 0
        self.isLoading = true
        self.isPlaying = false
        self.radioPlayer.play(url: url, volume: self.volume)
        self.restoredTrackNeedsLoad = false
        self.saveSession()
    }

    func moveQueueItem(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex >= 0, sourceIndex < self.queue.count,
              destinationIndex >= 0, destinationIndex < self.queue.count,
              sourceIndex != destinationIndex
        else { return }
        let item = self.queue.remove(at: sourceIndex)
        self.queue.insert(item, at: destinationIndex)
        // Followed by position, not ID, because the same song can be queued twice.
        if self.currentIndex == sourceIndex {
            self.currentIndex = destinationIndex
        } else if sourceIndex < self.currentIndex, destinationIndex >= self.currentIndex {
            self.currentIndex -= 1
        } else if sourceIndex > self.currentIndex, destinationIndex <= self.currentIndex {
            self.currentIndex += 1
        }
    }

    func clearUpcomingQueue() {
        guard let current = self.currentTrack else {
            self.queue.removeAll()
            self.currentIndex = 0
            return
        }
        self.queue = [current]
        self.currentIndex = 0
    }

    enum SaveQueueResult: Equatable {
        case saved(count: Int)
        case failed(String)
    }

    /// Saves the queue's songs from one service as a playlist in that service.
    func saveQueueAsPlaylist(title: String, on source: MusicSource = .youtubeMusic) async -> SaveQueueResult {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return .failed("Enter a playlist name.") }
        do {
            if source == .appleMusic {
                return .saved(count: try await AppleMusicService.shared.createPlaylist(title: cleanTitle, songs: self.queue))
            }
            guard let client else { return .failed("YouTube Music isn't ready yet.") }
            let videoIds = YTMusicClient.sanitizedVideoIds(self.queue.filter { $0.source == .youtubeMusic }.map(\.videoId))
            guard !videoIds.isEmpty else { return .failed("The queue has no YouTube Music songs to save.") }
            try await client.createPlaylist(title: cleanTitle, videoIds: videoIds)
            return .saved(count: videoIds.count)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func togglePlayPause() {
        guard let current = self.currentTrack else { return }
        if self.restoredTrackNeedsLoad {
            self.start(current, at: self.progress)
            return
        }
        if self.activeSource == .appleMusic {
            if self.isPlaying { self.appleMusicTransport?.pause() } else { self.appleMusicTransport?.resume() }
            self.isPlaying.toggle()
            return
        }
        if self.activeSource == .radio {
            if self.isPlaying {
                self.radioPlayer.pause()
                self.isPlaying = false
            } else {
                self.radioPlayer.resume()
                self.isPlaying = true
            }
            return
        }
        if self.activeSource == .local {
            if self.isPlaying {
                self.localPlayer.pause()
                self.isPlaying = false
            } else {
                self.localPlayer.resume()
                self.isPlaying = true
            }
            return
        }
        if self.isPlaying {
            self.pendingCommand = .pause
            self.isPlaying = false
            if !self.isApplyingRemoteSync {
                ListenTogetherService.shared.broadcastPause(positionMs: Int64(self.progress * 1000))
            }
        } else {
            self.pendingCommand = .play
            self.isPlaying = true
            if !self.isApplyingRemoteSync {
                ListenTogetherService.shared.broadcastPlay(positionMs: Int64(self.progress * 1000))
            }
        }
    }

    func stop() {
        if self.activeSource == .appleMusic {
            self.appleMusicTransport?.stop()
            self.isPlaying = false
            self.progress = 0
            return
        }
        if self.activeSource == .local {
            self.localPlayer.stop()
        } else if self.activeSource == .radio {
            self.radioPlayer.stop()
        } else if self.isPlaying {
            self.pendingCommand = .pause
        }
        self.isPlaying = false
        self.progress = 0
    }

    /// For the queue, not a station, to decide.
    private var isInStation: Bool { self.activeSource == .appleMusic && self.queue.indices.contains(self.currentIndex) && self.queue[self.currentIndex].isAppleStation }

    func next() {
        if self.isInStation {
            self.appleMusicTransport?.skipInStation()
            return
        }
        guard self.activeSource != .radio, !self.queue.isEmpty else { return }
        if self.repeatMode == .one, let current = self.currentTrack {
            self.restart(current)
        } else if self.currentIndex + 1 < self.queue.count {
            self.currentIndex += 1
            self.start(self.queue[self.currentIndex])
        } else if self.repeatMode == .all {
            self.currentIndex = 0
            self.start(self.queue[0])
        } else {
            if self.activeSource == .local { self.localPlayer.stop() }
            // Play starts the last song again instead of resuming at its end.
            if self.activeSource == .local || self.activeSource == .appleMusic {
                self.progress = 0
                self.restoredTrackNeedsLoad = true
                if self.activeSource == .appleMusic { self.appleMusicTransport?.stop() }
            }
            self.isPlaying = false
        }
    }

    private func restart(_ song: Song) {
        if self.activeSource == .appleMusic { return self.start(song) }
        ScrobblerService.shared.trackRestarted(song)
        self.recordPlay(song)
        self.progress = 0
        self.isPlaying = true
        if self.activeSource == .local {
            self.localPlayer.seek(to: 0)
            self.localPlayer.resume()
        } else {
            self.pendingCommand = .seek(0)
        }
    }

    func previous() {
        guard !self.isInStation, self.activeSource != .radio, !self.queue.isEmpty else { return }
        if self.progress > 3 || (self.currentIndex == 0 && self.repeatMode != .all) {
            self.seek(to: 0)
        } else {
            self.currentIndex = self.currentIndex > 0 ? self.currentIndex - 1 : self.queue.count - 1
            self.start(self.queue[self.currentIndex])
        }
    }

    func seek(to time: TimeInterval) {
        guard self.activeSource != .radio, !self.isInStation else { return }
        if self.restoredTrackNeedsLoad {
            self.progress = max(0, min(time, self.duration > 0 ? self.duration : time))
            return
        }
        let clamped = max(0, min(time, self.duration > 0 ? self.duration : time))
        self.progress = clamped
        if self.activeSource == .local {
            self.localPlayer.seek(to: clamped)
        } else if self.activeSource == .appleMusic {
            self.appleMusicTransport?.seek(to: clamped)
        } else {
            self.pendingCommand = .seek(clamped)
            if !self.isApplyingRemoteSync {
                ListenTogetherService.shared.broadcastSeek(positionMs: Int64(clamped * 1000))
            }
        }
    }

    func setVolume(_ newVolume: Double) {
        let clamped = max(0, min(1, newVolume))
        self.volume = clamped
        if self.activeSource == .local {
            self.localPlayer.setVolume(clamped)
        } else if self.activeSource == .radio {
            self.radioPlayer.setVolume(clamped)
        } else if self.activeSource == .youtubeMusic {
            self.pendingCommand = .setVolume(clamped)
        }
    }

    func toggleShuffle() {
        self.isShuffleEnabled.toggle()
        guard let current = self.currentTrack else { return }
        if self.isShuffleEnabled {
            // Snapshot the current (unshuffled) order, including any queue edits.
            self.originalQueue = self.queue
            var remaining = self.queue.filter { $0.videoId != current.videoId }
            remaining.shuffle()
            self.queue = [current] + remaining
            self.currentIndex = 0
        } else if !self.originalQueue.isEmpty {
            self.queue = self.originalQueue
            self.currentIndex = self.queue.firstIndex(where: { $0.videoId == current.videoId }) ?? 0
        }
    }

    func cycleRepeatMode() {
        self.repeatMode = self.repeatMode.nextMode
    }

    func toggleLike() async {
        guard var track = self.currentTrack, !track.isLive else { return }
        let previousStatus = track.likeStatus
        let previousLiked = self.locallyLikedSongs
        let previousUnliked = self.locallyUnlikedVideoIds
        let nextStatus: LikeStatus = track.likeStatus == .like ? .indifferent : .like
        track.likeStatus = nextStatus
        self.currentTrack = track
        if self.currentIndex < self.queue.count, self.queue[self.currentIndex].videoId == track.videoId {
            self.queue[self.currentIndex] = track
        }

        if nextStatus == .like {
            self.locallyUnlikedVideoIds.remove(track.videoId)
            self.locallyLikedSongs.removeAll { $0.videoId == track.videoId }
            self.locallyLikedSongs.insert(track, at: 0)
        } else {
            self.locallyLikedSongs.removeAll { $0.videoId == track.videoId }
            self.locallyUnlikedVideoIds.insert(track.videoId)
        }
        if let likedData = try? JSONEncoder().encode(self.locallyLikedSongs) {
            UserDefaults.standard.set(likedData, forKey: Self.likedSongsDefaultsKey)
        }
        UserDefaults.standard.set(Array(self.locallyUnlikedVideoIds), forKey: Self.unlikedIdsDefaultsKey)
        self.likedSongsVersion += 1

        do {
            switch track.source {
            case .youtubeMusic: try await client?.rateSong(videoId: track.videoId, status: nextStatus)
            case .appleMusic: try await AppleMusicService.shared.setLoved(track, nextStatus == .like)
            case .files, .radio: break
            }
        } catch {
            // Put the heart and the local liked list back the way they were.
            self.locallyLikedSongs = previousLiked
            self.locallyUnlikedVideoIds = previousUnliked
            if let likedData = try? JSONEncoder().encode(previousLiked) {
                UserDefaults.standard.set(likedData, forKey: Self.likedSongsDefaultsKey)
            }
            UserDefaults.standard.set(Array(previousUnliked), forKey: Self.unlikedIdsDefaultsKey)
            if var current = self.currentTrack, current.videoId == track.videoId {
                current.likeStatus = previousStatus
                self.currentTrack = current
                if self.currentIndex < self.queue.count, self.queue[self.currentIndex].videoId == current.videoId {
                    self.queue[self.currentIndex] = current
                }
            }
            self.likedSongsVersion += 1
            self.localPlaybackError = "\(track.source.title) didn't save your like. \(error.localizedDescription)"
        }
    }

    func removeFromQueue(at index: Int) {
        guard index >= 0, index < self.queue.count, index != self.currentIndex else { return }
        self.queue.remove(at: index)
        if index < self.currentIndex {
            self.currentIndex -= 1
        }
    }

    // MARK: - WebView Bridge Callbacks

    func consumePendingVideoLoad() -> String? {
        guard self.pendingVideoIdToLoad != nil else { return nil }
        defer { self.pendingVideoIdToLoad = nil }
        return self.pendingVideoIdToLoad
    }

    func consumePendingCommand() -> PlayerCommand? {
        guard !self.pendingCommands.isEmpty else { return nil }
        return self.pendingCommands.removeFirst()
    }

    func consumePendingCommands() -> [PlayerCommand] {
        guard !self.pendingCommands.isEmpty else { return [] }
        defer { self.pendingCommands.removeAll() }
        return self.pendingCommands
    }

    func updateFromWebView(
        isPlaying: Bool,
        progress: TimeInterval,
        duration: TimeInterval,
        ended: Bool,
        webVideoId: String? = nil,
        webTitle: String? = nil,
        webArtist: String? = nil,
        webArtworkURL: String? = nil
    ) {
        guard self.activeSource == .youtubeMusic else { return }
        if youtubeAdVisible { youtubeAdVisible = false }
        let wasLoading = self.isLoading
        self.isLoading = false
        self.isPlaying = isPlaying
        if progress.isFinite, progress >= 0 {
            self.progress = progress
            ScrobblerService.shared.updateProgress(song: self.currentTrack, progress: progress, duration: self.duration)
        }
        if duration.isFinite, duration > 0 {
            self.duration = duration
            self.backfillDuration(duration)
            if let resume = self.pendingResumePosition, resume < duration - 2 {
                self.pendingResumePosition = nil
                self.pendingCommand = .seek(resume)
            }
        }
        if abs(self.progress - self.lastSessionSaveProgress) >= 10 {
            self.saveSession()
        }

        if !wasLoading,
           self.pendingVideoIdToLoad == nil,
           let webVideoId,
           !webVideoId.isEmpty,
           webVideoId != self.currentTrack?.videoId
        {
            let syncedSong = Song(
                videoId: webVideoId,
                title: (webTitle?.isEmpty == false ? webTitle : nil) ?? "Unknown Track",
                artists: [ArtistRef(id: nil, name: (webArtist?.isEmpty == false ? webArtist : nil) ?? "Unknown Artist")],
                duration: duration > 0 ? duration : nil,
                thumbnailURL: webArtworkURL.flatMap { URL(string: $0) }
            )
            self.currentTrack = syncedSong
            if let idx = self.queue.firstIndex(where: { $0.videoId == webVideoId }) {
                self.currentIndex = idx
            } else {
                self.queue.append(syncedSong)
                self.currentIndex = self.queue.count - 1
            }
            self.recordHistory(syncedSong)
            self.recordPlay(syncedSong)
            self.saveSession()
        } else if !wasLoading,
                  self.pendingVideoIdToLoad == nil,
                  let webTitle,
                  !webTitle.isEmpty,
                  let current = self.currentTrack,
                  webTitle != current.title,
                  webVideoId == nil || webVideoId == current.videoId
        {
            let updated = Song(
                id: current.id,
                videoId: current.videoId,
                title: webTitle,
                artists: [ArtistRef(id: nil, name: (webArtist?.isEmpty == false ? webArtist : nil) ?? current.artistsDisplay)],
                album: current.album,
                duration: duration > 0 ? duration : current.duration,
                thumbnailURL: webArtworkURL.flatMap { URL(string: $0) } ?? current.thumbnailURL,
                likeStatus: current.likeStatus
            )
            self.currentTrack = updated
            self.recordHistory(updated)
        }

        if ended, !wasLoading, self.pendingVideoIdToLoad == nil {
            if AudioEffectsController.shared.handleTrackEndedForSleepTimer() {
                return
            }
            self.next()
        }
    }

    private func backfillDuration(_ duration: TimeInterval) {
        guard duration > 0 else { return }
        if var track = self.currentTrack, (track.duration ?? 0) <= 0 {
            let updated = Song(
                id: track.id,
                videoId: track.videoId,
                title: track.title,
                artists: track.artists,
                album: track.album,
                duration: duration,
                thumbnailURL: track.thumbnailURL,
                likeStatus: track.likeStatus
            )
            track = updated
            self.currentTrack = track
            if self.currentIndex < self.queue.count, self.queue[self.currentIndex].videoId == track.videoId {
                self.queue[self.currentIndex] = track
            }
            if let last = playEvents.last, last.song.videoId == track.videoId, (last.song.duration ?? 0) <= 0 {
                playEvents[playEvents.count - 1] = PlayEvent(song: track, date: last.date)
                persistPlayEvents()
            }
            if let histIdx = self.recentHistory.firstIndex(where: { $0.videoId == track.videoId }),
               (self.recentHistory[histIdx].duration ?? 0) <= 0
            {
                self.recentHistory[histIdx] = track
                self.historyVersion += 1
                if let data = try? JSONEncoder().encode(self.recentHistory) {
                    UserDefaults.standard.set(data, forKey: Self.historyDefaultsKey)
                }
            }
        }
    }

    private func startTrack(_ song: Song) {
        self.currentTrack = song
        self.progress = 0
        self.duration = song.duration ?? 0
        self.isLoading = true
        self.isPlaying = true
        // Transport commands queued for the previous video are meaningless for the new one.
        self.pendingCommands.removeAll { $0 == .play || $0 == .pause || $0 == .unload || Self.sameKind($0, .seek(0)) }
        if youtubeAdVisible { youtubeAdVisible = false }
        self.pendingVideoIdToLoad = song.videoId
        self.recordHistory(song)
        self.recordPlay(song)
        self.saveSession()
        ScrobblerService.shared.trackStarted(song)
        if !self.isApplyingRemoteSync {
            ListenTogetherService.shared.broadcastTrackChange(song: song, queue: self.queue, positionMs: 0)
        }
    }

    private func recordHistory(_ song: Song) {
        self.recentHistory.removeAll { $0.videoId == song.videoId }
        self.recentHistory.insert(song, at: 0)
        if self.recentHistory.count > 100 {
            self.recentHistory = Array(self.recentHistory.prefix(100))
        }
        self.historyVersion += 1
        if let data = try? JSONEncoder().encode(self.recentHistory) {
            UserDefaults.standard.set(data, forKey: Self.historyDefaultsKey)
        }
    }

    private func enrichRadioQueue(for song: Song) async {
        let similar = song.source == .appleMusic ? await AppleMusicService.shared.more(like: song) : try? await self.client?.getRadioQueue(videoId: song.videoId)
        if let radioSongs = similar, !radioSongs.isEmpty {
            let filtered = radioSongs.filter { $0.videoId != song.videoId }
            if self.currentTrack?.videoId == song.videoId, self.queue.count <= 1 {
                self.queue.append(contentsOf: filtered.filter { $0.source == song.source })
                self.originalQueue = self.queue
            }
        }
    }

    // MARK: - Radio, dislike

    /// Starts an endless mix of similar songs, from the service `song` belongs to.
    func startRadio(from song: Song) {
        if self.isShuffleEnabled { self.isShuffleEnabled = false }
        switch song.source {
        case .youtubeMusic:
            self.queue = []
            self.play(song: song)
        case .appleMusic:
            Task {
                if let station = await AppleMusicService.shared.station(from: song) { self.play(song: station, inQueue: [station]) }
                else { self.localPlaybackError = "Apple Music has no station for “\(song.title)”." }
            }
        case .files, .radio: break
        }
    }

    /// Marks the current song "dislike" on YouTube Music (fewer recommendations like it) and skips it.
    func dislikeCurrentAndSkip() async {
        guard let track = self.currentTrack, let client, self.activeSource == .youtubeMusic,
              !track.videoId.hasPrefix("radio://")
        else { return }
        self.locallyLikedSongs.removeAll { $0.videoId == track.videoId }
        self.locallyUnlikedVideoIds.insert(track.videoId)
        UserDefaults.standard.set(Array(self.locallyUnlikedVideoIds), forKey: Self.unlikedIdsDefaultsKey)
        if let likedData = try? JSONEncoder().encode(self.locallyLikedSongs) {
            UserDefaults.standard.set(likedData, forKey: Self.likedSongsDefaultsKey)
        }
        self.likedSongsVersion += 1
        let dislikedIndex = self.currentIndex
        self.next()
        if dislikedIndex < self.queue.count, self.queue[dislikedIndex].videoId == track.videoId,
           dislikedIndex != self.currentIndex
        {
            self.removeFromQueue(at: dislikedIndex)
        }
        do {
            try await client.rateSong(videoId: track.videoId, status: .dislike)
        } catch {
            self.localPlaybackError = "Couldn't send dislike to YouTube Music: \(error.localizedDescription)"
        }
    }

    // MARK: - Stats

    private func recordPlay(_ song: Song) {
        guard !song.videoId.hasPrefix("radio://") else { return }
        if let last = self.playEvents.last, last.song.videoId == song.videoId,
           Date().timeIntervalSince(last.date) < 5
        {
            return
        }
        self.playEvents.append(PlayEvent(song: song, date: Date()))
        if self.playEvents.count > Self.maxPlayEvents {
            self.playEvents.removeFirst(self.playEvents.count - Self.maxPlayEvents)
        }
        persistPlayEvents()
    }

    private func persistPlayEvents() {
        self.playEventsVersion += 1
        if let data = try? JSONEncoder().encode(self.playEvents) {
            UserDefaults.standard.set(data, forKey: Self.playEventsDefaultsKey)
        }
    }

    // MARK: - Session persistence

    /// Saves the queue and position so the next launch can pick up where you left off.
    func saveSession() {
        self.lastSessionSaveProgress = self.progress
        guard Self.restoresSessionState, self.activeSource != .none, !self.queue.isEmpty else { return }
        // A window around the current song, so a long queue never saves without it.
        let start = max(0, min(self.currentIndex - 100, self.queue.count - 500))
        let session = SavedSession(
            queue: Array(self.queue.dropFirst(start).prefix(500)),
            originalQueue: Array(self.originalQueue.prefix(500)),
            currentIndex: self.currentIndex - start,
            position: self.currentTrack?.isLive == true ? 0 : self.progress,
            radioStation: self.currentRadioStation
        )
        if let data = try? JSONEncoder().encode(session) {
            UserDefaults.standard.set(data, forKey: Self.sessionDefaultsKey)
        }
    }

    private func restoreLastSession() {
        guard let data = UserDefaults.standard.data(forKey: Self.sessionDefaultsKey),
              let session = try? JSONDecoder().decode(SavedSession.self, from: data),
              session.queue.indices.contains(session.currentIndex)
        else { return }
        let song = session.queue[session.currentIndex]
        if song.source == .files {
            guard let track = self.localTrack(for: song) else { return }
            self.currentLocalTrack = track
            self.currentArtworkData = LocalLibraryStore.shared.artworkData(for: track)
        } else if song.source == .radio {
            guard let station = session.radioStation else { return }
            WorldRadioService.shared.remember([station])
            self.currentRadioStation = station
        }
        self.queue = session.queue
        self.originalQueue = session.originalQueue
        self.currentIndex = session.currentIndex
        self.currentTrack = song
        self.activeSource = song.source.playback
        self.progress = session.position
        self.duration = song.duration ?? 0
        self.restoredTrackNeedsLoad = true
    }

    // MARK: - Apple Music

    /// Twice-a-second state from the Apple Music player. `live` is what a station is playing.
    func updateFromAppleMusic(isPlaying: Bool, progress: TimeInterval, live: Song? = nil) {
        guard self.activeSource == .appleMusic else { return }
        self.isLoading = false
        self.isPlaying = isPlaying
        if let live, live != self.currentTrack { self.currentTrack = live }
        guard !self.isInStation else { return }
        if progress.isFinite, progress >= 0 { self.progress = progress }
        if abs(self.progress - self.lastSessionSaveProgress) >= 10 { self.saveSession() }
        ScrobblerService.shared.updateProgress(song: self.currentTrack, progress: self.progress, duration: self.duration)
    }

    func appleMusicSongEnded() {
        guard self.activeSource == .appleMusic else { return }
        if AudioEffectsController.shared.handleTrackEndedForSleepTimer() {
            self.isPlaying = false
            return
        }
        self.next()
    }

    func reportAppleMusicError(_ message: String) {
        guard self.activeSource == .appleMusic else { return }
        self.localPlaybackError = message
        self.isLoading = false
        self.isPlaying = false
        // Pressing Play tries again.
        self.restoredTrackNeedsLoad = true
    }
}


extension PlayerService {
    func mergeLikedSongs(remote: [Song]) -> [Song] {
        var merged: [Song] = []
        var seen = Set<String>()
        for song in self.locallyLikedSongs {
            if seen.insert(song.videoId).inserted {
                merged.append(song)
            }
        }
        for song in remote {
            guard !self.locallyUnlikedVideoIds.contains(song.videoId) else { continue }
            if seen.insert(song.videoId).inserted {
                merged.append(song)
            }
        }
        return merged
    }

    /// Plays from a list that can mix sources. Returns what to tell the listener if it can't.
    func replayHistory(_ song: Song, from songs: [Song]) async -> String? {
        if song.source == .youtubeMusic, !AppEdition.includesYouTube { return "This version of GlassMusic can't play YouTube Music." }
        if song.source == .files, self.localTrack(for: song) == nil { return "Add the file to your library again." }
        if song.source == .appleMusic, !AppleMusicService.shared.isAuthorized { return "Connect Apple Music in Settings, under Accounts." }
        self.play(song: song, inQueue: songs.filter { !$0.isLive })
        return nil
    }
}
