import Foundation

enum AudioContainerFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case mp3 = "MP3"
    case aac = "AAC"
    case alac = "ALAC"
    case flac = "FLAC"
    case wav = "WAV"
    case aiff = "AIFF"
    case wma = "WMA"
    case wmaLossless = "WMA Lossless"
    case ape = "APE"
    case oggVorbis = "Ogg Vorbis"
    case opus = "Opus"
    case wavPack = "WavPack"
    case musepack = "Musepack"
    case tta = "TTA"
    case dsf = "DSD (DSF)"
    case dff = "DSD (DFF)"
    case ac3 = "AC3"
    case dts = "DTS"
    case unknown = "Audio"

    var prefersNativeAVFoundation: Bool {
        switch self {
        case .mp3, .aac, .alac, .flac, .wav, .aiff:
            true
        case .wma, .wmaLossless, .ape, .oggVorbis, .opus, .wavPack, .musepack, .tta, .dsf, .dff, .ac3, .dts, .unknown:
            false
        }
    }

    var isLikelyLossless: Bool {
        switch self {
        case .alac, .flac, .wav, .aiff, .wmaLossless, .ape, .wavPack, .tta, .dsf, .dff:
            true
        case .mp3, .aac, .wma, .oggVorbis, .opus, .musepack, .ac3, .dts, .unknown:
            false
        }
    }
}

struct AudioStreamInfo: Codable, Hashable, Sendable {
    let codecName: String
    let bitDepth: Int?
    let sampleRate: Int
    let channels: Int
    let bitrateKbps: Int?
    let isLossless: Bool

    var displayBadge: String {
        let rateKHz: String = if self.sampleRate % 1000 == 0 {
            "\(self.sampleRate / 1000) kHz"
        } else {
            String(format: "%.1f kHz", Double(self.sampleRate) / 1000.0)
        }

        if let bitDepth, bitDepth > 0 {
            return "\(self.codecName) • \(bitDepth)-bit / \(rateKHz)"
        }
        if let bitrateKbps, bitrateKbps > 0 {
            return "\(self.codecName) • \(bitrateKbps) kbps / \(rateKHz)"
        }
        return "\(self.codecName) • \(rateKHz)"
    }
}

struct LocalTrack: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let fileURL: URL
    let bookmarkData: Data?
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var artworkData: Data?
    var streamInfo: AudioStreamInfo?
    let dateAdded: Date

    init(
        id: UUID = UUID(),
        fileURL: URL,
        bookmarkData: Data? = nil,
        title: String,
        artist: String = "Unknown Artist",
        album: String = "Local Files",
        duration: TimeInterval = 0,
        artworkData: Data? = nil,
        streamInfo: AudioStreamInfo? = nil,
        dateAdded: Date = Date()
    ) {
        self.id = id
        self.fileURL = fileURL
        self.bookmarkData = bookmarkData
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkData = artworkData
        self.streamInfo = streamInfo
        self.dateAdded = dateAdded
    }

    var stableVideoId: String {
        "local://\(self.id.uuidString)"
    }

    var formattedDuration: String {
        guard self.duration.isFinite, self.duration > 0 else { return "" }
        let total = Int(self.duration)
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    func toSong() -> Song {
        Song(
            id: self.stableVideoId,
            videoId: self.stableVideoId,
            title: self.title,
            artists: [ArtistRef(id: nil, name: self.artist)],
            album: AlbumRef(id: nil, title: self.album),
            duration: self.duration,
            thumbnailURL: nil,
            likeStatus: nil
        )
    }
}

struct LocalFolderBookmark: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let name: String
    let bookmarkData: Data
    let lastPath: String

    init(id: UUID = UUID(), name: String, bookmarkData: Data, lastPath: String) {
        self.id = id
        self.name = name
        self.bookmarkData = bookmarkData
        self.lastPath = lastPath
    }
}
