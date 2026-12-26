import Foundation

// MARK: - Protocol Constants (GlassMusic Listen Together)

enum LTMessageType {
    static let createRoom = "create_room"
    static let joinRoom = "join_room"
    static let leaveRoom = "leave_room"
    static let approveJoin = "approve_join"
    static let rejectJoin = "reject_join"
    static let playbackAction = "playback_action"
    static let bufferReady = "buffer_ready"
    static let kickUser = "kick_user"
    static let transferHost = "transfer_host"
    static let ping = "ping"
    static let requestSync = "request_sync"
    static let reconnect = "reconnect"
    static let suggestTrack = "suggest_track"
    static let approveSuggestion = "approve_suggestion"
    static let rejectSuggestion = "reject_suggestion"
    static let clientCapabilities = "client_capabilities"

    static let roomCreated = "room_created"
    static let joinRequest = "join_request"
    static let joinApproved = "join_approved"
    static let joinRejected = "join_rejected"
    static let userJoined = "user_joined"
    static let userLeft = "user_left"
    static let syncPlayback = "sync_playback"
    static let bufferWait = "buffer_wait"
    static let bufferComplete = "buffer_complete"
    static let error = "error"
    static let pong = "pong"
    static let hostChanged = "host_changed"
    static let kicked = "kicked"
    static let syncState = "sync_state"
    static let reconnected = "reconnected"
    static let userReconnected = "user_reconnected"
    static let userDisconnected = "user_disconnected"
    static let suggestionReceived = "suggestion_received"
    static let suggestionApproved = "suggestion_approved"
    static let suggestionRejected = "suggestion_rejected"
    static let serverCapabilities = "server_capabilities"
    static let serverRestarting = "server_restarting"
    static let suggestionSubmitted = "suggestion_submitted"
}

enum LTPlaybackAction {
    static let play = "play"
    static let pause = "pause"
    static let seek = "seek"
    static let skipNext = "skip_next"
    static let skipPrev = "skip_prev"
    static let changeTrack = "change_track"
    static let queueAdd = "queue_add"
    static let queueRemove = "queue_remove"
    static let queueClear = "queue_clear"
    static let syncQueue = "sync_queue"
    static let setVolume = "set_volume"
}

enum LTProtocolFeatures {
    static let supported: [String] = [
        "request_id",
        "origin_tag",
        "drift_report",
        "desync_canary",
        "server_restarting",
        "suggestion_ack",
        "replace_queue",
        "host_sequence",
        "track_revision",
    ]
}

// MARK: - Protocol Models

struct LTTrackInfo: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let durationMs: Int64
    let thumbnail: String?
    let suggestedBy: String?

    func toSong() -> Song {
        Song(
            id: self.id,
            videoId: self.id,
            title: self.title,
            artists: [ArtistRef(id: nil, name: self.artist)],
            album: self.album.map { AlbumRef(id: nil, title: $0) },
            duration: self.durationMs > 0 ? TimeInterval(self.durationMs) / 1000.0 : nil,
            thumbnailURL: self.thumbnail.flatMap { URL(string: $0) },
            likeStatus: nil
        )
    }

    init(
        id: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationMs: Int64,
        thumbnail: String? = nil,
        suggestedBy: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.thumbnail = thumbnail
        self.suggestedBy = suggestedBy
    }

    init(song: Song, suggestedBy: String? = nil) {
        self.id = song.videoId
        self.title = song.title
        self.artist = song.artistsDisplay
        self.album = song.album?.title
        self.durationMs = Int64((song.duration ?? 0) * 1000.0)
        self.thumbnail = (song.highResThumbnailURL ?? song.thumbnailURL)?.absoluteString
        self.suggestedBy = suggestedBy
    }
}

struct LTUserInfo: Identifiable, Hashable, Sendable {
    let userId: String
    let username: String
    var isHost: Bool
    var isConnected: Bool

    var id: String { self.userId }
}

struct LTRoomState: Sendable {
    let roomCode: String
    let hostId: String
    let users: [LTUserInfo]
    let currentTrack: LTTrackInfo?
    let isPlaying: Bool
    let positionMs: Int64
    let lastUpdateMs: Int64
    let volume: Float
    let queue: [LTTrackInfo]
    let revision: UInt64
    let queueTitle: String?
}

struct LTJoinRequest: Identifiable, Hashable, Sendable {
    let userId: String
    let username: String

    var id: String { self.userId }
}

struct LTSuggestion: Identifiable, Hashable, Sendable {
    let suggestionId: String
    let fromUserId: String
    let fromUsername: String
    let trackInfo: LTTrackInfo

    var id: String { self.suggestionId }
}

struct LTEnvelope: Sendable {
    let type: String
    let payload: Data
    let compressed: Bool
    let requestId: UInt64
}

struct LTPlaybackActionMessage: Sendable {
    let action: String
    let trackId: String
    let positionMs: Int64
    let trackInfo: LTTrackInfo?
    let insertNext: Bool
    let queue: [LTTrackInfo]
    let queueTitle: String?
    let volume: Float
    let serverTimeMs: Int64
    let revision: UInt64
    let capturedAtServerTimeMs: Int64
    let replaceQueue: Bool
    let originUserId: String
    let hostSequence: UInt64
}

struct LTSyncStateMessage: Sendable {
    let currentTrack: LTTrackInfo?
    let isPlaying: Bool
    let positionMs: Int64
    let lastUpdateMs: Int64
    let queue: [LTTrackInfo]
    let volume: Float
    let revision: UInt64
    let queueTitle: String?
}

struct LTPongMessage: Sendable {
    let clientTimeMs: Int64
    let serverReceiveTimeMs: Int64
    let serverSendTimeMs: Int64
    let sequence: UInt64
    let driftValid: Bool
    let driftMs: Int64
    let stateMismatch: Bool
}

// MARK: - Protobuf Wire Codec

struct ProtobufWriter {
    private(set) var data = Data()

    mutating func writeVarint(_ value: UInt64, field: Int) {
        self.writeTag(field: field, wireType: 0)
        self.appendRawVarint(value)
    }

    mutating func writeInt64(_ value: Int64, field: Int) {
        self.writeVarint(UInt64(bitPattern: value), field: field)
    }

    mutating func writeBool(_ value: Bool, field: Int) {
        self.writeVarint(value ? 1 : 0, field: field)
    }

    mutating func writeFloat(_ value: Float, field: Int) {
        self.writeTag(field: field, wireType: 5)
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { self.data.append(contentsOf: $0) }
    }

    mutating func writeString(_ value: String, field: Int) {
        let utf8 = Data(value.utf8)
        self.writeBytes(utf8, field: field)
    }

    mutating func writeBytes(_ value: Data, field: Int) {
        self.writeTag(field: field, wireType: 2)
        self.appendRawVarint(UInt64(value.count))
        self.data.append(value)
    }

    private mutating func writeTag(field: Int, wireType: UInt8) {
        let tag = UInt64(field << 3) | UInt64(wireType & 0x07)
        self.appendRawVarint(tag)
    }

    private mutating func appendRawVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            self.data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        self.data.append(UInt8(v))
    }
}

struct ProtobufReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(data: Data) {
        self.bytes = [UInt8](data)
    }

    var hasMore: Bool { self.offset < self.bytes.count }

    mutating func nextField() -> (field: Int, wireType: UInt8)? {
        guard self.hasMore, let tag = self.readVarint() else { return nil }
        let field = Int(tag >> 3)
        let wireType = UInt8(tag & 0x07)
        return (field, wireType)
    }

    mutating func readVarint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while self.offset < self.bytes.count {
            let byte = self.bytes[self.offset]
            self.offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    mutating func readInt64() -> Int64? {
        self.readVarint().map { Int64(bitPattern: $0) }
    }

    mutating func readBool() -> Bool? {
        self.readVarint().map { $0 != 0 }
    }

    mutating func readFloat() -> Float? {
        guard self.offset + 4 <= self.bytes.count else { return nil }
        let raw = UInt32(self.bytes[self.offset])
            | (UInt32(self.bytes[self.offset + 1]) << 8)
            | (UInt32(self.bytes[self.offset + 2]) << 16)
            | (UInt32(self.bytes[self.offset + 3]) << 24)
        self.offset += 4
        return Float(bitPattern: raw)
    }

    mutating func readBytes() -> Data? {
        guard let len = self.readVarint(), len <= UInt64(self.bytes.count - self.offset) else { return nil }
        let count = Int(len)
        let slice = self.bytes[self.offset ..< self.offset + count]
        self.offset += count
        return Data(slice)
    }

    mutating func readString() -> String? {
        self.readBytes().flatMap { String(data: $0, encoding: .utf8) }
    }

    mutating func skip(wireType: UInt8) {
        switch wireType {
        case 0:
            _ = self.readVarint()
        case 1:
            self.offset = min(self.bytes.count, self.offset + 8)
        case 2:
            _ = self.readBytes()
        case 5:
            self.offset = min(self.bytes.count, self.offset + 4)
        default:
            self.offset = self.bytes.count
        }
    }
}

// MARK: - Message Encoding / Decoding

enum LTCodec {
    static func encodeEnvelope(type: String, payload: Data, requestId: UInt64 = 0) -> Data {
        var writer = ProtobufWriter()
        if !type.isEmpty { writer.writeString(type, field: 1) }
        if !payload.isEmpty { writer.writeBytes(payload, field: 2) }
        if requestId > 0 { writer.writeVarint(requestId, field: 4) }
        return writer.data
    }

    static func decodeEnvelope(_ data: Data) -> LTEnvelope? {
        var reader = ProtobufReader(data: data)
        var type = ""
        var payload = Data()
        var compressed = false
        var requestId: UInt64 = 0
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: type = reader.readString() ?? ""
            case 2: payload = reader.readBytes() ?? Data()
            case 3: compressed = reader.readBool() ?? false
            case 4: requestId = reader.readVarint() ?? 0
            default: reader.skip(wireType: wireType)
            }
        }
        guard !type.isEmpty else { return nil }
        return LTEnvelope(type: type, payload: payload, compressed: compressed, requestId: requestId)
    }

    static func encodeClientCapabilities(version: String = "1.0.0") -> Data {
        var writer = ProtobufWriter()
        writer.writeBool(true, field: 1)
        writer.writeBool(false, field: 2)
        writer.writeString(version, field: 3)
        for feature in LTProtocolFeatures.supported {
            writer.writeString(feature, field: 4)
        }
        return writer.data
    }

    static func encodeCreateRoom(username: String) -> Data {
        var writer = ProtobufWriter()
        if !username.isEmpty { writer.writeString(username, field: 1) }
        return writer.data
    }

    static func encodeJoinRoom(roomCode: String, username: String) -> Data {
        var writer = ProtobufWriter()
        if !roomCode.isEmpty { writer.writeString(roomCode, field: 1) }
        if !username.isEmpty { writer.writeString(username, field: 2) }
        return writer.data
    }

    static func encodeApproveJoin(userId: String) -> Data {
        var writer = ProtobufWriter()
        writer.writeString(userId, field: 1)
        return writer.data
    }

    static func encodeRejectJoin(userId: String, reason: String) -> Data {
        var writer = ProtobufWriter()
        writer.writeString(userId, field: 1)
        if !reason.isEmpty { writer.writeString(reason, field: 2) }
        return writer.data
    }

    static func encodeKickUser(userId: String, reason: String = "") -> Data {
        var writer = ProtobufWriter()
        writer.writeString(userId, field: 1)
        if !reason.isEmpty { writer.writeString(reason, field: 2) }
        return writer.data
    }

    static func encodeTransferHost(newHostId: String) -> Data {
        var writer = ProtobufWriter()
        writer.writeString(newHostId, field: 1)
        return writer.data
    }

    static func encodeReconnect(sessionToken: String) -> Data {
        var writer = ProtobufWriter()
        writer.writeString(sessionToken, field: 1)
        return writer.data
    }

    static func encodeBufferReady(trackId: String, trackRevision: UInt64 = 0) -> Data {
        var writer = ProtobufWriter()
        writer.writeString(trackId, field: 1)
        if trackRevision > 0 { writer.writeVarint(trackRevision, field: 2) }
        return writer.data
    }

    static func encodeSuggestTrack(_ track: LTTrackInfo) -> Data {
        var writer = ProtobufWriter()
        writer.writeBytes(Self.encodeTrackInfo(track), field: 1)
        return writer.data
    }

    static func encodeSuggestionDecision(suggestionId: String, reason: String = "") -> Data {
        var writer = ProtobufWriter()
        writer.writeString(suggestionId, field: 1)
        if !reason.isEmpty { writer.writeString(reason, field: 2) }
        return writer.data
    }

    static func encodePing(
        clientTimeMs: Int64,
        sequence: UInt64,
        trackId: String? = nil,
        positionMs: Int64? = nil,
        capturedAtServerTimeMs: Int64 = 0
    ) -> Data {
        var writer = ProtobufWriter()
        writer.writeInt64(clientTimeMs, field: 1)
        writer.writeVarint(sequence, field: 2)
        if let trackId, let positionMs {
            writer.writeBool(true, field: 3)
            writer.writeString(trackId, field: 4)
            writer.writeInt64(positionMs, field: 5)
            if capturedAtServerTimeMs > 0 {
                writer.writeInt64(capturedAtServerTimeMs, field: 6)
            }
        }
        return writer.data
    }

    static func encodePlaybackAction(
        action: String,
        trackId: String = "",
        positionMs: Int64 = 0,
        trackInfo: LTTrackInfo? = nil,
        queue: [LTTrackInfo] = [],
        queueTitle: String? = nil,
        volume: Float = 1,
        replaceQueue: Bool = false,
        hostSequence: UInt64 = 0
    ) -> Data {
        var writer = ProtobufWriter()
        writer.writeString(action, field: 1)
        if !trackId.isEmpty { writer.writeString(trackId, field: 2) }
        if positionMs > 0 { writer.writeInt64(positionMs, field: 3) }
        if let trackInfo { writer.writeBytes(Self.encodeTrackInfo(trackInfo), field: 4) }
        for item in queue {
            writer.writeBytes(Self.encodeTrackInfo(item), field: 6)
        }
        if let queueTitle, !queueTitle.isEmpty { writer.writeString(queueTitle, field: 7) }
        if volume != 0 { writer.writeFloat(volume, field: 8) }
        if replaceQueue { writer.writeBool(true, field: 12) }
        if hostSequence > 0 { writer.writeVarint(hostSequence, field: 14) }
        return writer.data
    }

    static func encodeTrackInfo(_ track: LTTrackInfo) -> Data {
        var writer = ProtobufWriter()
        if !track.id.isEmpty { writer.writeString(track.id, field: 1) }
        if !track.title.isEmpty { writer.writeString(track.title, field: 2) }
        if !track.artist.isEmpty { writer.writeString(track.artist, field: 3) }
        if let album = track.album, !album.isEmpty { writer.writeString(album, field: 4) }
        if track.durationMs > 0 { writer.writeInt64(track.durationMs, field: 5) }
        if let thumbnail = track.thumbnail, !thumbnail.isEmpty { writer.writeString(thumbnail, field: 6) }
        if let suggestedBy = track.suggestedBy, !suggestedBy.isEmpty { writer.writeString(suggestedBy, field: 7) }
        return writer.data
    }

    static func decodeTrackInfo(_ data: Data) -> LTTrackInfo {
        var reader = ProtobufReader(data: data)
        var id = ""
        var title = ""
        var artist = ""
        var album: String?
        var durationMs: Int64 = 0
        var thumbnail: String?
        var suggestedBy: String?
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: id = reader.readString() ?? ""
            case 2: title = reader.readString() ?? ""
            case 3: artist = reader.readString() ?? ""
            case 4: album = reader.readString()
            case 5: durationMs = reader.readInt64() ?? 0
            case 6: thumbnail = reader.readString()
            case 7: suggestedBy = reader.readString()
            default: reader.skip(wireType: wireType)
            }
        }
        return LTTrackInfo(
            id: id,
            title: title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            thumbnail: thumbnail,
            suggestedBy: suggestedBy
        )
    }

    static func decodeUserInfo(_ data: Data) -> LTUserInfo {
        var reader = ProtobufReader(data: data)
        var userId = ""
        var username = ""
        var isHost = false
        var isConnected = true
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: userId = reader.readString() ?? ""
            case 2: username = reader.readString() ?? ""
            case 3: isHost = reader.readBool() ?? false
            case 4: isConnected = reader.readBool() ?? true
            default: reader.skip(wireType: wireType)
            }
        }
        return LTUserInfo(userId: userId, username: username, isHost: isHost, isConnected: isConnected)
    }

    static func decodeRoomState(_ data: Data) -> LTRoomState {
        var reader = ProtobufReader(data: data)
        var roomCode = ""
        var hostId = ""
        var users: [LTUserInfo] = []
        var currentTrack: LTTrackInfo?
        var isPlaying = false
        var positionMs: Int64 = 0
        var lastUpdateMs: Int64 = 0
        var volume: Float = 1
        var queue: [LTTrackInfo] = []
        var revision: UInt64 = 0
        var queueTitle: String?

        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: roomCode = reader.readString() ?? ""
            case 2: hostId = reader.readString() ?? ""
            case 3: if let b = reader.readBytes() { users.append(Self.decodeUserInfo(b)) }
            case 4: if let b = reader.readBytes() { currentTrack = Self.decodeTrackInfo(b) }
            case 5: isPlaying = reader.readBool() ?? false
            case 6: positionMs = reader.readInt64() ?? 0
            case 7: lastUpdateMs = reader.readInt64() ?? 0
            case 8: volume = reader.readFloat() ?? 1
            case 9: if let b = reader.readBytes() { queue.append(Self.decodeTrackInfo(b)) }
            case 10: revision = reader.readVarint() ?? 0
            case 11: queueTitle = reader.readString()
            default: reader.skip(wireType: wireType)
            }
        }
        return LTRoomState(
            roomCode: roomCode,
            hostId: hostId,
            users: users,
            currentTrack: currentTrack,
            isPlaying: isPlaying,
            positionMs: positionMs,
            lastUpdateMs: lastUpdateMs,
            volume: volume,
            queue: queue,
            revision: revision,
            queueTitle: queueTitle
        )
    }

    static func decodeRoomCreated(_ data: Data) -> (roomCode: String, userId: String, sessionToken: String) {
        var reader = ProtobufReader(data: data)
        var roomCode = ""
        var userId = ""
        var token = ""
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: roomCode = reader.readString() ?? ""
            case 2: userId = reader.readString() ?? ""
            case 3: token = reader.readString() ?? ""
            default: reader.skip(wireType: wireType)
            }
        }
        return (roomCode, userId, token)
    }

    static func decodeJoinApproved(_ data: Data) -> (roomCode: String, userId: String, sessionToken: String, state: LTRoomState?) {
        var reader = ProtobufReader(data: data)
        var roomCode = ""
        var userId = ""
        var token = ""
        var state: LTRoomState?
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: roomCode = reader.readString() ?? ""
            case 2: userId = reader.readString() ?? ""
            case 3: token = reader.readString() ?? ""
            case 4: if let b = reader.readBytes() { state = Self.decodeRoomState(b) }
            default: reader.skip(wireType: wireType)
            }
        }
        return (roomCode, userId, token, state)
    }

    static func decodeTwoStrings(_ data: Data) -> (first: String, second: String) {
        var reader = ProtobufReader(data: data)
        var first = ""
        var second = ""
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: first = reader.readString() ?? ""
            case 2: second = reader.readString() ?? ""
            default: reader.skip(wireType: wireType)
            }
        }
        return (first, second)
    }

    static func decodeSingleString(_ data: Data, field targetField: Int = 1) -> String {
        var reader = ProtobufReader(data: data)
        while let (field, wireType) = reader.nextField() {
            if field == targetField {
                return reader.readString() ?? ""
            }
            reader.skip(wireType: wireType)
        }
        return ""
    }

    static func decodePlaybackAction(_ data: Data) -> LTPlaybackActionMessage {
        var reader = ProtobufReader(data: data)
        var action = ""
        var trackId = ""
        var positionMs: Int64 = 0
        var trackInfo: LTTrackInfo?
        var insertNext = false
        var queue: [LTTrackInfo] = []
        var queueTitle: String?
        var volume: Float = 1
        var serverTimeMs: Int64 = 0
        var revision: UInt64 = 0
        var capturedAtServerTimeMs: Int64 = 0
        var replaceQueue = false
        var originUserId = ""
        var hostSequence: UInt64 = 0

        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: action = reader.readString() ?? ""
            case 2: trackId = reader.readString() ?? ""
            case 3: positionMs = reader.readInt64() ?? 0
            case 4: if let b = reader.readBytes() { trackInfo = Self.decodeTrackInfo(b) }
            case 5: insertNext = reader.readBool() ?? false
            case 6: if let b = reader.readBytes() { queue.append(Self.decodeTrackInfo(b)) }
            case 7: queueTitle = reader.readString()
            case 8: volume = reader.readFloat() ?? 1
            case 9: serverTimeMs = reader.readInt64() ?? 0
            case 10: revision = reader.readVarint() ?? 0
            case 11: capturedAtServerTimeMs = reader.readInt64() ?? 0
            case 12: replaceQueue = reader.readBool() ?? false
            case 13: originUserId = reader.readString() ?? ""
            case 14: hostSequence = reader.readVarint() ?? 0
            default: reader.skip(wireType: wireType)
            }
        }
        return LTPlaybackActionMessage(
            action: action,
            trackId: trackId,
            positionMs: positionMs,
            trackInfo: trackInfo,
            insertNext: insertNext,
            queue: queue,
            queueTitle: queueTitle,
            volume: volume,
            serverTimeMs: serverTimeMs,
            revision: revision,
            capturedAtServerTimeMs: capturedAtServerTimeMs,
            replaceQueue: replaceQueue,
            originUserId: originUserId,
            hostSequence: hostSequence
        )
    }

    static func decodeSyncState(_ data: Data) -> LTSyncStateMessage {
        var reader = ProtobufReader(data: data)
        var currentTrack: LTTrackInfo?
        var isPlaying = false
        var positionMs: Int64 = 0
        var lastUpdateMs: Int64 = 0
        var queue: [LTTrackInfo] = []
        var volume: Float = 1
        var revision: UInt64 = 0
        var queueTitle: String?

        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: if let b = reader.readBytes() { currentTrack = Self.decodeTrackInfo(b) }
            case 2: isPlaying = reader.readBool() ?? false
            case 3: positionMs = reader.readInt64() ?? 0
            case 4: lastUpdateMs = reader.readInt64() ?? 0
            case 5: if let b = reader.readBytes() { queue.append(Self.decodeTrackInfo(b)) }
            case 6: volume = reader.readFloat() ?? 1
            case 7: revision = reader.readVarint() ?? 0
            case 8: queueTitle = reader.readString()
            default: reader.skip(wireType: wireType)
            }
        }
        return LTSyncStateMessage(
            currentTrack: currentTrack,
            isPlaying: isPlaying,
            positionMs: positionMs,
            lastUpdateMs: lastUpdateMs,
            queue: queue,
            volume: volume,
            revision: revision,
            queueTitle: queueTitle
        )
    }

    static func decodePong(_ data: Data) -> LTPongMessage {
        var reader = ProtobufReader(data: data)
        var clientTimeMs: Int64 = 0
        var serverReceiveMs: Int64 = 0
        var serverSendMs: Int64 = 0
        var sequence: UInt64 = 0
        var driftValid = false
        var driftMs: Int64 = 0
        var stateMismatch = false

        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: clientTimeMs = reader.readInt64() ?? 0
            case 2: serverReceiveMs = reader.readInt64() ?? 0
            case 3: serverSendMs = reader.readInt64() ?? 0
            case 4: sequence = reader.readVarint() ?? 0
            case 5: driftValid = reader.readBool() ?? false
            case 6: driftMs = reader.readInt64() ?? 0
            case 7: stateMismatch = reader.readBool() ?? false
            default: reader.skip(wireType: wireType)
            }
        }
        return LTPongMessage(
            clientTimeMs: clientTimeMs,
            serverReceiveTimeMs: serverReceiveMs,
            serverSendTimeMs: serverSendMs,
            sequence: sequence,
            driftValid: driftValid,
            driftMs: driftMs,
            stateMismatch: stateMismatch
        )
    }

    static func decodeReconnected(_ data: Data) -> (roomCode: String, userId: String, state: LTRoomState?, isHost: Bool) {
        var reader = ProtobufReader(data: data)
        var roomCode = ""
        var userId = ""
        var state: LTRoomState?
        var isHost = false
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: roomCode = reader.readString() ?? ""
            case 2: userId = reader.readString() ?? ""
            case 3: if let b = reader.readBytes() { state = Self.decodeRoomState(b) }
            case 4: isHost = reader.readBool() ?? false
            default: reader.skip(wireType: wireType)
            }
        }
        return (roomCode, userId, state, isHost)
    }

    static func decodeSuggestionReceived(_ data: Data) -> LTSuggestion? {
        var reader = ProtobufReader(data: data)
        var suggestionId = ""
        var fromUserId = ""
        var fromUsername = ""
        var trackInfo: LTTrackInfo?
        while let (field, wireType) = reader.nextField() {
            switch field {
            case 1: suggestionId = reader.readString() ?? ""
            case 2: fromUserId = reader.readString() ?? ""
            case 3: fromUsername = reader.readString() ?? ""
            case 4: if let b = reader.readBytes() { trackInfo = Self.decodeTrackInfo(b) }
            default: reader.skip(wireType: wireType)
            }
        }
        guard !suggestionId.isEmpty, let trackInfo else { return nil }
        return LTSuggestion(
            suggestionId: suggestionId,
            fromUserId: fromUserId,
            fromUsername: fromUsername,
            trackInfo: trackInfo
        )
    }
}
