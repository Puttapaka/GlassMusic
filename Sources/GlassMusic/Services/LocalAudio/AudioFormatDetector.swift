import Foundation

enum AudioFormatDetector {
    private static let asfHeaderGUID: [UInt8] = [
        0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
        0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
    ]

    static func detect(url: URL) -> AudioContainerFormat {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return self.fallbackFromExtension(url.pathExtension)
        }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 4096)) ?? Data()
        let detected = self.detect(headerData: header)
        if detected != .unknown {
            return detected
        }
        return self.fallbackFromExtension(url.pathExtension)
    }

    static func detect(headerData data: Data) -> AudioContainerFormat {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return .unknown }

        if self.matches(bytes, at: 0, ascii: "fLaC") {
            return .flac
        }
        if self.matches(bytes, at: 0, ascii: "MAC ") {
            return .ape
        }
        if self.matches(bytes, at: 0, ascii: "wvpk") {
            return .wavPack
        }
        if self.matches(bytes, at: 0, ascii: "MPCK") || self.matches(bytes, at: 0, ascii: "MP+") {
            return .musepack
        }
        if self.matches(bytes, at: 0, ascii: "TTA1") {
            return .tta
        }
        if self.matches(bytes, at: 0, ascii: "DSD ") {
            return .dsf
        }
        if self.matches(bytes, at: 0, ascii: "FRM8"), bytes.count >= 12, self.matches(bytes, at: 8, ascii: "DSD ") {
            return .dff
        }
        if self.matches(bytes, at: 0, ascii: "RIFF"), bytes.count >= 12, self.matches(bytes, at: 8, ascii: "WAVE") {
            return .wav
        }
        if self.matches(bytes, at: 0, ascii: "FORM"), bytes.count >= 12,
           self.matches(bytes, at: 8, ascii: "AIFF") || self.matches(bytes, at: 8, ascii: "AIFC")
        {
            return .aiff
        }

        if bytes.count >= 16, Array(bytes[0 ..< 16]) == self.asfHeaderGUID {
            if self.containsBytes(bytes, pattern: [0x63, 0x01]) {
                return .wmaLossless
            }
            return .wma
        }

        if self.matches(bytes, at: 0, ascii: "OggS") {
            if self.containsASCII(bytes, "OpusHead") {
                return .opus
            }
            if self.containsASCII(bytes, "vorbis") {
                return .oggVorbis
            }
            if self.containsASCII(bytes, "FLAC") {
                return .flac
            }
            return .oggVorbis
        }

        if bytes.count >= 12, self.matches(bytes, at: 4, ascii: "ftyp") {
            if self.containsASCII(bytes, "alac") {
                return .alac
            }
            return .aac
        }

        if self.matches(bytes, at: 0, ascii: "ID3") {
            return .mp3
        }
        if bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 {
            let layerBits = (bytes[1] >> 1) & 0x03
            if layerBits == 0 {
                return .aac
            }
            return .mp3
        }
        if self.matches(bytes, at: 0, ascii: "ADIF") {
            return .aac
        }
        if bytes[0] == 0x0B, bytes[1] == 0x77 {
            return .ac3
        }
        if bytes[0] == 0x7F, bytes[1] == 0xFE, bytes[2] == 0x80, bytes[3] == 0x01 {
            return .dts
        }

        return .unknown
    }

    static func fallbackFromExtension(_ ext: String) -> AudioContainerFormat {
        switch ext.lowercased() {
        case "mp3": .mp3
        case "aac", "m4a", "mp4": .aac
        case "alac": .alac
        case "flac": .flac
        case "wav", "wave": .wav
        case "aif", "aiff", "aifc": .aiff
        case "wma": .wma
        case "ape": .ape
        case "ogg", "oga": .oggVorbis
        case "opus": .opus
        case "wv": .wavPack
        case "mpc", "mpp", "mp+": .musepack
        case "tta": .tta
        case "dsf": .dsf
        case "dff", "dsdiff": .dff
        case "ac3", "eac3": .ac3
        case "dts": .dts
        default: .unknown
        }
    }

    private static func matches(_ bytes: [UInt8], at offset: Int, ascii: String) -> Bool {
        let target = Array(ascii.utf8)
        guard offset + target.count <= bytes.count else { return false }
        return Array(bytes[offset ..< offset + target.count]) == target
    }

    private static func containsASCII(_ bytes: [UInt8], _ ascii: String) -> Bool {
        self.containsBytes(bytes, pattern: Array(ascii.utf8))
    }

    private static func containsBytes(_ bytes: [UInt8], pattern: [UInt8]) -> Bool {
        guard !pattern.isEmpty, bytes.count >= pattern.count else { return false }
        let limit = bytes.count - pattern.count
        for i in 0 ... limit {
            if Array(bytes[i ..< i + pattern.count]) == pattern {
                return true
            }
        }
        return false
    }
}
