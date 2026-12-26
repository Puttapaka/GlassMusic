import Foundation
import Observation

enum LTConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting
}

@MainActor
@Observable
final class ListenTogetherService {
    static let shared = ListenTogetherService()
    static let defaultServerURL = "wss://metroserverx.meowery.eu/ws"

    var connectionState: LTConnectionState = .disconnected
    var roomCode: String?
    var userId: String?
    var isHost = false
    var users: [LTUserInfo] = []
    var pendingJoinRequests: [LTJoinRequest] = []
    var pendingSuggestions: [LTSuggestion] = []
    var waitingForUsers: [String] = []
    var currentSyncedTrack: LTTrackInfo?
    var syncedQueue: [LTTrackInfo] = []
    var serverLatencyMs: Int?
    var statusMessage: String?
    var lastError: String?
    var isWaitingForApproval = false

    var username: String {
        didSet { UserDefaults.standard.set(self.username, forKey: "glassmusic.lt.username") }
    }

    var serverURLString: String {
        didSet { UserDefaults.standard.set(self.serverURLString, forKey: "glassmusic.lt.serverURL") }
    }

    // Callbacks wired by PlayerService
    var onApplyRemoteSync: ((LTTrackInfo?, [LTTrackInfo], Bool, TimeInterval) -> Void)?
    var onSeekRemote: ((TimeInterval) -> Void)?
    var onSetPlayingRemote: ((Bool) -> Void)?
    var onQueryPlaybackState: (() -> (track: Song?, queue: [Song], isPlaying: Bool, positionMs: Int64))?
    var onAppendSuggestedTrack: ((Song) -> Void)?

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var connectionGeneration: UInt64 = 0
    private var requestCounter: UInt64 = 0
    private var pingSequence: UInt64 = 0
    private var hostSequence: UInt64 = 0
    private var currentRevision: UInt64 = 0
    private var sessionToken: String?
    private var pendingActionAfterConnect: (() -> Void)?
    private var lastSyncedTrackId: String?

    var isInRoom: Bool {
        self.roomCode != nil
    }

    var inviteURLString: String? {
        guard let roomCode else { return nil }
        return "glassmusic://listen?code=\(roomCode)"
    }

    init(username: String, server: String) {
        self.username = username
        self.serverURLString = server
    }

    private convenience init() {
        let defaultName = NSFullUserName().split(separator: " ").first.map(String.init) ?? "Listener"
        self.init(username: UserDefaults.standard.string(forKey: "glassmusic.lt.username") ?? defaultName,
                  server: UserDefaults.standard.string(forKey: "glassmusic.lt.serverURL") ?? Self.defaultServerURL)
    }

    // MARK: - Room Actions

    func createRoom() {
        let name = self.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            self.lastError = "Please enter a display name first."
            return
        }
        self.lastError = nil
        self.statusMessage = "Creating room…"
        self.connectIfNeeded { [weak self] in
            guard let self else { return }
            let payload = LTCodec.encodeCreateRoom(username: name)
            self.send(type: LTMessageType.createRoom, payload: payload)
        }
    }

    func joinRoom(input: String) {
        let name = self.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            self.lastError = "Please enter a display name first."
            return
        }
        guard let code = Self.extractRoomCode(from: input) else {
            self.lastError = "Enter a valid room code or GlassMusic invite link."
            return
        }
        self.lastError = nil
        self.isWaitingForApproval = true
        self.statusMessage = "Joining room \(code)…"
        self.connectIfNeeded { [weak self] in
            guard let self else { return }
            let payload = LTCodec.encodeJoinRoom(roomCode: code, username: name)
            self.send(type: LTMessageType.joinRoom, payload: payload)
        }
    }

    func leaveRoom() {
        if self.connectionState == .connected {
            self.send(type: LTMessageType.leaveRoom, payload: Data())
        }
        self.disconnectAndReset()
    }

    func approveJoin(userId: String) {
        self.pendingJoinRequests.removeAll { $0.userId == userId }
        self.send(type: LTMessageType.approveJoin, payload: LTCodec.encodeApproveJoin(userId: userId))
    }

    func rejectJoin(userId: String, reason: String = "") {
        self.pendingJoinRequests.removeAll { $0.userId == userId }
        self.send(type: LTMessageType.rejectJoin, payload: LTCodec.encodeRejectJoin(userId: userId, reason: reason))
    }

    func kickUser(userId: String) {
        guard self.isHost else { return }
        self.send(type: LTMessageType.kickUser, payload: LTCodec.encodeKickUser(userId: userId))
    }

    func transferHost(to userId: String) {
        guard self.isHost else { return }
        self.send(type: LTMessageType.transferHost, payload: LTCodec.encodeTransferHost(newHostId: userId))
    }

    func suggestTrack(_ song: Song) {
        guard self.isInRoom, !self.isHost else { return }
        guard !song.videoId.contains("://") else {
            self.lastError = "Only YouTube Music tracks can be shared in Listen Together rooms."
            return
        }
        let info = LTTrackInfo(song: song, suggestedBy: self.username)
        self.send(type: LTMessageType.suggestTrack, payload: LTCodec.encodeSuggestTrack(info))
        self.statusMessage = "Suggested \"\(song.title)\" to host."
    }

    func approveSuggestion(_ suggestion: LTSuggestion) {
        guard self.isHost else { return }
        self.pendingSuggestions.removeAll { $0.suggestionId == suggestion.suggestionId }
        self.send(type: LTMessageType.approveSuggestion, payload: LTCodec.encodeSuggestionDecision(suggestionId: suggestion.suggestionId))
        self.onAppendSuggestedTrack?(suggestion.trackInfo.toSong())
    }

    func rejectSuggestion(_ suggestion: LTSuggestion) {
        guard self.isHost else { return }
        self.pendingSuggestions.removeAll { $0.suggestionId == suggestion.suggestionId }
        self.send(type: LTMessageType.rejectSuggestion, payload: LTCodec.encodeSuggestionDecision(suggestionId: suggestion.suggestionId))
    }

    func requestSync() {
        guard self.isInRoom, self.connectionState == .connected else { return }
        self.send(type: LTMessageType.requestSync, payload: Data())
    }

    // MARK: - Host Playback Broadcasts

    func broadcastTrackChange(song: Song, queue: [Song], positionMs: Int64 = 0) {
        guard self.isInRoom, self.isHost, self.connectionState == .connected else { return }
        guard !song.videoId.contains("://") else { return }
        self.hostSequence &+= 1
        let trackInfo = LTTrackInfo(song: song)
        let queueInfos = Array(queue.lazy.filter { !$0.videoId.contains("://") }.prefix(500).map { LTTrackInfo(song: $0) })
        self.currentSyncedTrack = trackInfo
        self.syncedQueue = queueInfos
        let payload = LTCodec.encodePlaybackAction(
            action: LTPlaybackAction.changeTrack,
            trackId: song.videoId,
            positionMs: max(0, positionMs),
            trackInfo: trackInfo,
            queue: queueInfos,
            replaceQueue: true,
            hostSequence: self.hostSequence
        )
        self.send(type: LTMessageType.playbackAction, payload: payload)
    }

    func broadcastPlay(positionMs: Int64) {
        guard self.isInRoom, self.isHost, self.connectionState == .connected else { return }
        self.hostSequence &+= 1
        let payload = LTCodec.encodePlaybackAction(
            action: LTPlaybackAction.play,
            positionMs: max(0, positionMs),
            hostSequence: self.hostSequence
        )
        self.send(type: LTMessageType.playbackAction, payload: payload)
    }

    func broadcastPause(positionMs: Int64) {
        guard self.isInRoom, self.isHost, self.connectionState == .connected else { return }
        self.hostSequence &+= 1
        let payload = LTCodec.encodePlaybackAction(
            action: LTPlaybackAction.pause,
            positionMs: max(0, positionMs),
            hostSequence: self.hostSequence
        )
        self.send(type: LTMessageType.playbackAction, payload: payload)
    }

    func broadcastSeek(positionMs: Int64) {
        guard self.isInRoom, self.isHost, self.connectionState == .connected else { return }
        self.hostSequence &+= 1
        let payload = LTCodec.encodePlaybackAction(
            action: LTPlaybackAction.seek,
            positionMs: max(0, positionMs),
            hostSequence: self.hostSequence
        )
        self.send(type: LTMessageType.playbackAction, payload: payload)
    }

    // MARK: - Transport

    private func connectIfNeeded(onReady: @escaping () -> Void) {
        if self.connectionState == .connected, self.webSocketTask != nil {
            onReady()
            return
        }

        self.pendingActionAfterConnect = onReady
        guard self.connectionState != .connecting else { return }

        guard let url = URL(string: self.serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "wss" || url.scheme == "ws"
        else {
            self.lastError = "Invalid server URL. Expected wss:// or ws://."
            self.isWaitingForApproval = false
            return
        }

        self.connectionGeneration &+= 1
        let generation = self.connectionGeneration
        self.connectionState = .connecting

        let task = URLSession.shared.webSocketTask(with: url)
        self.webSocketTask = task
        task.resume()

        // Send ClientCapabilities immediately as the first frame
        self.send(type: LTMessageType.clientCapabilities, payload: LTCodec.encodeClientCapabilities())

        self.receiveTask?.cancel()
        self.receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task, generation: generation)
        }

        self.pingTask?.cancel()
        self.pingTask = Task { [weak self] in
            await self?.pingLoop(generation: generation)
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask, generation: UInt64) async {
        while !Task.isCancelled, self.connectionGeneration == generation {
            do {
                let message = try await task.receive()
                guard self.connectionGeneration == generation else { return }
                switch message {
                case let .data(data):
                    self.handleIncomingData(data)
                case let .string(text):
                    if let data = text.data(using: .utf8) {
                        self.handleIncomingData(data)
                    }
                @unknown default:
                    break
                }
            } catch {
                guard self.connectionGeneration == generation else { return }
                self.handleSocketDisconnect(error: error)
                return
            }
        }
    }

    private func pingLoop(generation: UInt64) async {
        while !Task.isCancelled, self.connectionGeneration == generation {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            guard self.connectionState == .connected else { continue }

            self.pingSequence &+= 1
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let state = self.onQueryPlaybackState?()
            let payload = LTCodec.encodePing(
                clientTimeMs: nowMs,
                sequence: self.pingSequence,
                trackId: state?.track?.videoId,
                positionMs: state?.positionMs
            )
            self.send(type: LTMessageType.ping, payload: payload)
        }
    }

    func handleIncomingData(_ data: Data) {
        guard let envelope = LTCodec.decodeEnvelope(data) else { return }
        let payload = envelope.payload

        switch envelope.type {
        case LTMessageType.serverCapabilities:
            self.connectionState = .connected
            if let pending = self.pendingActionAfterConnect {
                self.pendingActionAfterConnect = nil
                pending()
            } else if let token = self.sessionToken, self.roomCode != nil {
                self.send(type: LTMessageType.reconnect, payload: LTCodec.encodeReconnect(sessionToken: token))
            }

        case LTMessageType.roomCreated:
            let info = LTCodec.decodeRoomCreated(payload)
            self.roomCode = info.roomCode
            self.userId = info.userId
            self.sessionToken = info.sessionToken
            self.isHost = true
            self.isWaitingForApproval = false
            self.users = [LTUserInfo(userId: info.userId, username: self.username, isHost: true, isConnected: true)]
            self.statusMessage = "Room \(info.roomCode) created"

            if let state = self.onQueryPlaybackState?(), let track = state.track, !track.videoId.contains("://") {
                self.broadcastTrackChange(song: track, queue: state.queue, positionMs: state.positionMs)
                if state.isPlaying {
                    self.broadcastPlay(positionMs: state.positionMs)
                }
            }

        case LTMessageType.joinRequest:
            let req = LTCodec.decodeTwoStrings(payload)
            if !self.pendingJoinRequests.contains(where: { $0.userId == req.first }) {
                self.pendingJoinRequests.append(LTJoinRequest(userId: req.first, username: req.second))
            }

        case LTMessageType.joinApproved:
            let approved = LTCodec.decodeJoinApproved(payload)
            self.roomCode = approved.roomCode
            self.userId = approved.userId
            self.sessionToken = approved.sessionToken
            self.isHost = false
            self.isWaitingForApproval = false
            self.statusMessage = "Joined room \(approved.roomCode)"
            if let state = approved.state {
                self.applyRoomState(state)
            }

        case LTMessageType.joinRejected:
            let reason = LTCodec.decodeSingleString(payload)
            self.isWaitingForApproval = false
            self.lastError = reason.isEmpty ? "Join request was declined by the host." : "Declined: \(reason)"
            self.statusMessage = nil

        case LTMessageType.userJoined:
            let info = LTCodec.decodeTwoStrings(payload)
            if !self.users.contains(where: { $0.userId == info.first }) {
                self.users.append(LTUserInfo(userId: info.first, username: info.second, isHost: false, isConnected: true))
            }
            self.statusMessage = "\(info.second) joined"

        case LTMessageType.userLeft:
            let info = LTCodec.decodeTwoStrings(payload)
            self.users.removeAll { $0.userId == info.first }
            self.statusMessage = "\(info.second) left"

        case LTMessageType.userDisconnected:
            let info = LTCodec.decodeTwoStrings(payload)
            if let idx = self.users.firstIndex(where: { $0.userId == info.first }) {
                self.users[idx].isConnected = false
            }

        case LTMessageType.userReconnected:
            let info = LTCodec.decodeTwoStrings(payload)
            if let idx = self.users.firstIndex(where: { $0.userId == info.first }) {
                self.users[idx].isConnected = true
            }

        case LTMessageType.hostChanged:
            let info = LTCodec.decodeTwoStrings(payload)
            for idx in self.users.indices {
                self.users[idx].isHost = (self.users[idx].userId == info.first)
            }
            self.isHost = (info.first == self.userId)
            self.statusMessage = self.isHost ? "You are now the host" : "\(info.second) is now the host"

        case LTMessageType.kicked:
            let reason = LTCodec.decodeSingleString(payload)
            self.lastError = reason.isEmpty ? "You were removed from the room." : "Removed: \(reason)"
            self.disconnectAndReset()

        case LTMessageType.syncPlayback:
            let msg = LTCodec.decodePlaybackAction(payload)
            self.handleSyncPlayback(msg)

        case LTMessageType.syncState:
            let state = LTCodec.decodeSyncState(payload)
            self.handleSyncState(state)

        case LTMessageType.reconnected:
            let rec = LTCodec.decodeReconnected(payload)
            self.roomCode = rec.roomCode
            self.userId = rec.userId
            self.isHost = rec.isHost
            if let state = rec.state {
                self.applyRoomState(state)
            }
            self.statusMessage = "Reconnected to room \(rec.roomCode)"

        case LTMessageType.bufferWait:
            let trackId = LTCodec.decodeSingleString(payload, field: 1)
            if !trackId.isEmpty {
                self.statusMessage = "Waiting for listeners to buffer…"
            }

        case LTMessageType.bufferComplete:
            self.waitingForUsers = []
            self.statusMessage = "All listeners synced"

        case LTMessageType.pong:
            let pong = LTCodec.decodePong(payload)
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            if pong.clientTimeMs > 0 {
                self.serverLatencyMs = max(0, Int((nowMs - pong.clientTimeMs) / 2))
            }
            if !self.isHost, pong.driftValid, abs(pong.driftMs) > 1500,
               let current = self.onQueryPlaybackState?()
            {
                let targetSec = max(0, Double(current.positionMs - pong.driftMs) / 1000.0)
                self.onSeekRemote?(targetSec)
            }
            if pong.stateMismatch {
                self.requestSync()
            }

        case LTMessageType.suggestionReceived:
            if let suggestion = LTCodec.decodeSuggestionReceived(payload),
               !self.pendingSuggestions.contains(where: { $0.suggestionId == suggestion.suggestionId })
            {
                self.pendingSuggestions.append(suggestion)
            }

        case LTMessageType.suggestionApproved:
            let info = LTCodec.decodeTwoStrings(payload)
            self.statusMessage = "Your track suggestion was approved!"
            _ = info

        case LTMessageType.suggestionRejected:
            let info = LTCodec.decodeTwoStrings(payload)
            self.statusMessage = info.second.isEmpty ? "Track suggestion declined." : "Suggestion declined: \(info.second)"

        case LTMessageType.error:
            let err = LTCodec.decodeTwoStrings(payload)
            if err.first != "sync_rate_limited" {
                self.lastError = err.second.isEmpty ? "Server error (\(err.first))" : err.second
            }
            self.isWaitingForApproval = false

        case LTMessageType.serverRestarting:
            self.statusMessage = "Server restarting — reconnecting shortly…"

        default:
            break
        }
    }

    private func applyRoomState(_ state: LTRoomState) {
        self.users = state.users
        self.isHost = (state.hostId == self.userId)
        self.currentRevision = state.revision
        self.currentSyncedTrack = state.currentTrack
        self.syncedQueue = state.queue

        guard !self.isHost else { return }
        let posSec = max(0, TimeInterval(state.positionMs) / 1000.0)
        self.onApplyRemoteSync?(state.currentTrack, state.queue, state.isPlaying, posSec)
        if let track = state.currentTrack {
            self.lastSyncedTrackId = track.id
            self.send(type: LTMessageType.bufferReady, payload: LTCodec.encodeBufferReady(trackId: track.id, trackRevision: state.revision))
        }
    }

    private func handleSyncPlayback(_ msg: LTPlaybackActionMessage) {
        self.currentRevision = max(self.currentRevision, msg.revision)
        guard !self.isHost else { return }
        if !msg.originUserId.isEmpty, msg.originUserId == self.userId { return }

        let posSec = max(0, TimeInterval(msg.positionMs) / 1000.0)
        switch msg.action {
        case LTPlaybackAction.changeTrack:
            if let track = msg.trackInfo {
                self.currentSyncedTrack = track
                self.syncedQueue = msg.queue
                self.lastSyncedTrackId = track.id
                self.onApplyRemoteSync?(track, msg.queue, true, posSec)
                self.send(type: LTMessageType.bufferReady, payload: LTCodec.encodeBufferReady(trackId: track.id, trackRevision: msg.revision))
            }
        case LTPlaybackAction.play:
            self.onSeekRemote?(posSec)
            self.onSetPlayingRemote?(true)
        case LTPlaybackAction.pause:
            self.onSeekRemote?(posSec)
            self.onSetPlayingRemote?(false)
        case LTPlaybackAction.seek:
            self.onSeekRemote?(posSec)
        case LTPlaybackAction.syncQueue:
            self.syncedQueue = msg.queue
        default:
            break
        }
    }

    private func handleSyncState(_ state: LTSyncStateMessage) {
        self.currentRevision = state.revision
        self.currentSyncedTrack = state.currentTrack
        self.syncedQueue = state.queue
        guard !self.isHost else { return }

        let posSec = max(0, TimeInterval(state.positionMs) / 1000.0)
        self.onApplyRemoteSync?(state.currentTrack, state.queue, state.isPlaying, posSec)
        if let track = state.currentTrack {
            self.lastSyncedTrackId = track.id
            self.send(type: LTMessageType.bufferReady, payload: LTCodec.encodeBufferReady(trackId: track.id, trackRevision: state.revision))
        }
    }

    private func send(type: String, payload: Data) {
        guard let task = self.webSocketTask else { return }
        self.requestCounter &+= 1
        let frame = LTCodec.encodeEnvelope(type: type, payload: payload, requestId: self.requestCounter)
        task.send(.data(frame)) { _ in }
    }

    #if DEBUG
    func interruptConnectionForTesting() {
        webSocketTask?.cancel(with: .goingAway, reason: nil)
    }
    #endif

    private func handleSocketDisconnect(error: Error) {
        self.webSocketTask = nil
        self.receiveTask?.cancel()
        self.pingTask?.cancel()

        if self.roomCode != nil, let token = self.sessionToken {
            self.connectionState = .reconnecting
            self.statusMessage = "Connection lost — reconnecting…"
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.roomCode != nil, self.connectionState == .reconnecting else { return }
                self.connectIfNeeded { [weak self] in
                    self?.send(type: LTMessageType.reconnect, payload: LTCodec.encodeReconnect(sessionToken: token))
                }
            }
        } else {
            self.connectionState = .disconnected
            self.isWaitingForApproval = false
            self.lastError = error.localizedDescription
        }
    }

    private func disconnectAndReset() {
        self.connectionGeneration &+= 1
        self.receiveTask?.cancel()
        self.receiveTask = nil
        self.pingTask?.cancel()
        self.pingTask = nil
        self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
        self.webSocketTask = nil
        self.pendingActionAfterConnect = nil
        self.connectionState = .disconnected
        self.roomCode = nil
        self.userId = nil
        self.sessionToken = nil
        self.isHost = false
        self.users = []
        self.pendingJoinRequests = []
        self.pendingSuggestions = []
        self.waitingForUsers = []
        self.currentSyncedTrack = nil
        self.syncedQueue = []
        self.serverLatencyMs = nil
        self.isWaitingForApproval = false
        self.statusMessage = nil
    }

    static func extractRoomCode(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed),
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        {
            if let code = components.queryItems?.first(where: { $0.name == "code" || $0.name == "r" })?.value,
               !code.isEmpty
            {
                return code.uppercased()
            }
            let last = url.lastPathComponent
            if last.count >= 6, last.count <= 12, last.allSatisfy({ $0.isLetter || $0.isNumber }) {
                return last.uppercased()
            }
        }

        let cleaned = trimmed.uppercased().filter { $0.isLetter || $0.isNumber }
        guard cleaned.count >= 4, cleaned.count <= 12 else { return nil }
        return cleaned
    }
}
