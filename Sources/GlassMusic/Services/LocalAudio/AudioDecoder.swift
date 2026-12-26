@preconcurrency import AVFAudio
import AVFoundation
import Foundation
#if !APP_STORE
// FFmpegKit is GPLv3, which is incompatible with Mac App Store terms. The App Store
// edition is built with -DAPP_STORE and decodes with AVFoundation only.
@preconcurrency import Libavcodec
@preconcurrency import Libavformat
@preconcurrency import Libavutil
@preconcurrency import Libswresample
#endif

enum AudioDecoderError: LocalizedError, Sendable {
    case fileNotFound(String)
    case permissionDenied(String)
    case unsupportedOrCorrupt(String)
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case let .fileNotFound(name):
            "The file \"\(name)\" could not be found. It may have been moved or deleted."
        case let .permissionDenied(name):
            "GlassMusic doesn't have permission to read \"\(name)\". Please re-open the file or add its folder to grant access."
        case let .unsupportedOrCorrupt(name):
            "\"\(name)\" is corrupted or uses an unsupported audio format."
        case let .decodingFailed(reason):
            "Audio decoding failed: \(reason)"
        }
    }
}

struct DecodedAudioMetadata: Sendable {
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let artworkData: Data?
    let streamInfo: AudioStreamInfo
}

protocol AudioDecoderSession: AnyObject, Sendable {
    var processingFormat: AVAudioFormat { get }
    var duration: TimeInterval { get }
    var streamInfo: AudioStreamInfo { get }
    func readNextBuffer(frameCount: AVAudioFrameCount) throws -> AVAudioPCMBuffer?
    func seek(to time: TimeInterval) throws
}

enum LayeredAudioDecoder {
    static func probeMetadata(for url: URL) async throws -> DecodedAudioMetadata {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioDecoderError.fileNotFound(url.lastPathComponent)
        }

        let detected = AudioFormatDetector.detect(url: url)
        if detected.prefersNativeAVFoundation,
           let nativeMeta = try? await NativeAVAudioDecoder.probeMetadata(for: url, detectedFormat: detected)
        {
            return nativeMeta
        }

        #if APP_STORE
        return try await NativeAVAudioDecoder.probeMetadata(for: url, detectedFormat: detected)
        #else
        return try FFmpegAudioDecoder.probeMetadata(for: url, detectedFormat: detected)
        #endif
    }

    static func openSession(for url: URL) throws -> any AudioDecoderSession {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioDecoderError.fileNotFound(url.lastPathComponent)
        }

        let detected = AudioFormatDetector.detect(url: url)
        if detected.prefersNativeAVFoundation,
           let nativeSession = try? NativeAVAudioSession(url: url, detectedFormat: detected)
        {
            return nativeSession
        }

        #if APP_STORE
        do {
            return try NativeAVAudioSession(url: url, detectedFormat: detected)
        } catch {
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }
        #else
        return try FFmpegAudioSession(url: url, detectedFormat: detected)
        #endif
    }
}

// MARK: - Layer 1: Native AVFoundation / AVAudioFile Decoder

enum NativeAVAudioDecoder {
    static func probeMetadata(for url: URL, detectedFormat: AudioContainerFormat) async throws -> DecodedAudioMetadata {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let sampleRate = Int(format.sampleRate)
        let channels = Int(format.channelCount)
        let duration = format.sampleRate > 0 ? Double(file.length) / format.sampleRate : 0

        let fileFormatSettings = file.fileFormat.settings
        let bitDepth = (fileFormatSettings[AVLinearPCMBitDepthKey] as? Int)
            ?? (detectedFormat.isLikelyLossless ? 16 : nil)

        var title = url.deletingPathExtension().lastPathComponent
        var artist = "Unknown Artist"
        var album = "Local Files"
        var artworkData: Data?

        let asset = AVURLAsset(url: url)
        let metadata = (try? await asset.load(.metadata)) ?? []
        for item in metadata {
            guard let commonKey = item.commonKey else { continue }
            switch commonKey {
            case .commonKeyTitle:
                if let val = try? await item.load(.stringValue), !val.isEmpty { title = val }
            case .commonKeyArtist:
                if let val = try? await item.load(.stringValue), !val.isEmpty { artist = val }
            case .commonKeyAlbumName:
                if let val = try? await item.load(.stringValue), !val.isEmpty { album = val }
            case .commonKeyArtwork:
                if artworkData == nil, let data = try? await item.load(.dataValue) {
                    artworkData = data
                }
            default:
                break
            }
        }

        let streamInfo = AudioStreamInfo(
            codecName: detectedFormat == .unknown ? "PCM" : detectedFormat.rawValue,
            bitDepth: bitDepth,
            sampleRate: max(sampleRate, 1),
            channels: max(channels, 1),
            bitrateKbps: nil,
            isLossless: detectedFormat.isLikelyLossless
        )

        return DecodedAudioMetadata(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            artworkData: artworkData,
            streamInfo: streamInfo
        )
    }
}

final class NativeAVAudioSession: AudioDecoderSession, @unchecked Sendable {
    private let audioFile: AVAudioFile
    private let lock = NSLock()
    let processingFormat: AVAudioFormat
    let duration: TimeInterval
    let streamInfo: AudioStreamInfo

    init(url: URL, detectedFormat: AudioContainerFormat) throws {
        let file = try AVAudioFile(forReading: url)
        if file.processingFormat.channelCount > 2 {
            throw AudioDecoderError.decodingFailed("Multi-channel audio routed to FFmpeg downmixer.")
        }
        self.audioFile = file
        self.processingFormat = file.processingFormat
        let sampleRate = Int(file.processingFormat.sampleRate)
        let channels = Int(file.processingFormat.channelCount)
        self.duration = file.processingFormat.sampleRate > 0
            ? Double(file.length) / file.processingFormat.sampleRate
            : 0
        let bitDepth = (file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int)
            ?? (detectedFormat.isLikelyLossless ? 16 : nil)
        self.streamInfo = AudioStreamInfo(
            codecName: detectedFormat == .unknown ? "PCM" : detectedFormat.rawValue,
            bitDepth: bitDepth,
            sampleRate: max(sampleRate, 1),
            channels: max(channels, 1),
            bitrateKbps: nil,
            isLossless: detectedFormat.isLikelyLossless
        )
    }

    func readNextBuffer(frameCount: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        self.lock.lock()
        defer { self.lock.unlock() }

        guard self.audioFile.framePosition < self.audioFile.length else {
            return nil
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: self.processingFormat, frameCapacity: frameCount) else {
            return nil
        }
        try self.audioFile.read(into: buffer, frameCount: frameCount)
        return buffer.frameLength > 0 ? buffer : nil
    }

    func seek(to time: TimeInterval) throws {
        self.lock.lock()
        defer { self.lock.unlock() }

        let targetFrame = AVAudioFramePosition(max(0, time) * self.processingFormat.sampleRate)
        self.audioFile.framePosition = min(targetFrame, self.audioFile.length)
    }
}

#if !APP_STORE
// MARK: - Layer 2: FFmpeg Fallback Decoder (LGPL)

enum FFmpegAudioDecoder {
    static func probeMetadata(for url: URL, detectedFormat: AudioContainerFormat) throws -> DecodedAudioMetadata {
        var formatCtx: UnsafeMutablePointer<AVFormatContext>?
        let path = url.path
        guard avformat_open_input(&formatCtx, path, nil, nil) >= 0, let fmt = formatCtx else {
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }
        defer { avformat_close_input(&formatCtx) }

        guard avformat_find_stream_info(fmt, nil) >= 0 else {
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }

        let streamIndex = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
        guard streamIndex >= 0, let stream = fmt.pointee.streams[Int(streamIndex)] else {
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }

        let codecpar = stream.pointee.codecpar.pointee
        let codecNameRaw = String(cString: avcodec_get_name(codecpar.codec_id))
        let friendlyCodec = detectedFormat == .unknown ? codecNameRaw.uppercased() : detectedFormat.rawValue
        let sampleRate = Int(codecpar.sample_rate)
        let channels = Int(codecpar.ch_layout.nb_channels)
        let bitDepthRaw = Int(codecpar.bits_per_raw_sample)
        let bitDepth = bitDepthRaw > 0 ? bitDepthRaw : (detectedFormat.isLikelyLossless ? 16 : nil)
        let bitrateKbps = codecpar.bit_rate > 0 ? Int(codecpar.bit_rate / 1000) : nil

        let duration: TimeInterval = if fmt.pointee.duration > 0 {
            Double(fmt.pointee.duration) / Double(AV_TIME_BASE)
        } else if stream.pointee.duration > 0, stream.pointee.time_base.den > 0 {
            Double(stream.pointee.duration) * av_q2d(stream.pointee.time_base)
        } else {
            0
        }

        var title = Self.readTag("title", from: fmt.pointee.metadata)
            ?? Self.readTag("title", from: stream.pointee.metadata)
            ?? url.deletingPathExtension().lastPathComponent
        if title.isEmpty {
            title = url.deletingPathExtension().lastPathComponent
        }

        let artist = Self.readTag("artist", from: fmt.pointee.metadata)
            ?? Self.readTag("album_artist", from: fmt.pointee.metadata)
            ?? Self.readTag("artist", from: stream.pointee.metadata)
            ?? "Unknown Artist"

        let album = Self.readTag("album", from: fmt.pointee.metadata)
            ?? Self.readTag("album", from: stream.pointee.metadata)
            ?? "Local Files"

        let artworkData = Self.extractArtwork(from: fmt)

        let streamInfo = AudioStreamInfo(
            codecName: friendlyCodec,
            bitDepth: bitDepth,
            sampleRate: max(sampleRate, 44100),
            channels: max(channels, 1),
            bitrateKbps: bitrateKbps,
            isLossless: detectedFormat.isLikelyLossless || codecNameRaw.contains("lossless")
        )

        return DecodedAudioMetadata(
            title: title,
            artist: artist,
            album: album,
            duration: max(0, duration),
            artworkData: artworkData,
            streamInfo: streamInfo
        )
    }

    private static func readTag(_ key: String, from dict: OpaquePointer?) -> String? {
        guard let dict else { return nil }
        guard let entry = av_dict_get(dict, key, nil, 0),
              let valuePtr = entry.pointee.value
        else { return nil }
        let value = String(cString: valuePtr).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func extractArtwork(from fmt: UnsafeMutablePointer<AVFormatContext>) -> Data? {
        let count = Int(fmt.pointee.nb_streams)
        for i in 0 ..< count {
            guard let stream = fmt.pointee.streams[i] else { continue }
            if (stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC) != 0 {
                let pkt = stream.pointee.attached_pic
                if pkt.size > 0, let dataPtr = pkt.data {
                    return Data(bytes: dataPtr, count: Int(pkt.size))
                }
            }
        }
        return nil
    }
}

final class FFmpegAudioSession: AudioDecoderSession, @unchecked Sendable {
    private let lock = NSLock()
    private var formatCtx: UnsafeMutablePointer<AVFormatContext>?
    private var codecCtx: UnsafeMutablePointer<AVCodecContext>?
    private var swrCtx: OpaquePointer?
    private var packet: UnsafeMutablePointer<AVPacket>?
    private var frame: UnsafeMutablePointer<AVFrame>?
    private let audioStreamIndex: Int32
    private let timeBase: AVRational
    private var isEOF = false

    let processingFormat: AVAudioFormat
    let duration: TimeInterval
    let streamInfo: AudioStreamInfo

    init(url: URL, detectedFormat: AudioContainerFormat) throws {
        var fmt: UnsafeMutablePointer<AVFormatContext>?
        guard avformat_open_input(&fmt, url.path, nil, nil) >= 0, let openFmt = fmt else {
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }
        self.formatCtx = openFmt

        guard avformat_find_stream_info(openFmt, nil) >= 0 else {
            avformat_close_input(&self.formatCtx)
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }

        let streamIdx = av_find_best_stream(openFmt, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
        guard streamIdx >= 0, let stream = openFmt.pointee.streams[Int(streamIdx)] else {
            avformat_close_input(&self.formatCtx)
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }
        self.audioStreamIndex = streamIdx
        self.timeBase = stream.pointee.time_base

        let codecpar = stream.pointee.codecpar.pointee
        guard let codec = avcodec_find_decoder(codecpar.codec_id) else {
            avformat_close_input(&self.formatCtx)
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }

        guard let cCtx = avcodec_alloc_context3(codec) else {
            avformat_close_input(&self.formatCtx)
            throw AudioDecoderError.decodingFailed("Unable to allocate codec context.")
        }
        self.codecCtx = cCtx

        guard avcodec_parameters_to_context(cCtx, stream.pointee.codecpar) >= 0,
              avcodec_open2(cCtx, codec, nil) >= 0
        else {
            avcodec_free_context(&self.codecCtx)
            avformat_close_input(&self.formatCtx)
            throw AudioDecoderError.unsupportedOrCorrupt(url.lastPathComponent)
        }

        let rawSampleRate = cCtx.pointee.sample_rate > 0 ? Double(cCtx.pointee.sample_rate) : 44100
        let sampleRate = min(max(rawSampleRate, 44100), 192000)
        let channels = max(AVAudioChannelCount(cCtx.pointee.ch_layout.nb_channels), 1)
        let outputChannels = min(channels, 2)
        guard let avFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: outputChannels,
            interleaved: false
        ) else {
            avcodec_free_context(&self.codecCtx)
            avformat_close_input(&self.formatCtx)
            throw AudioDecoderError.decodingFailed("Unsupported PCM output format.")
        }
        self.processingFormat = avFormat

        var outLayout = AVChannelLayout()
        av_channel_layout_default(&outLayout, Int32(outputChannels))
        var inLayout = cCtx.pointee.ch_layout
        if inLayout.order == AV_CHANNEL_ORDER_UNSPEC || inLayout.nb_channels <= 0 {
            av_channel_layout_default(&inLayout, max(cCtx.pointee.ch_layout.nb_channels, 1))
        }
        var swr: OpaquePointer?
        swr_alloc_set_opts2(
            &swr,
            &outLayout,
            AV_SAMPLE_FMT_FLTP,
            Int32(sampleRate),
            &inLayout,
            cCtx.pointee.sample_fmt,
            cCtx.pointee.sample_rate,
            0,
            nil
        )
        av_channel_layout_uninit(&outLayout)
        guard let swr, swr_init(swr) >= 0 else {
            var s: OpaquePointer? = swr
            swr_free(&s)
            avcodec_free_context(&self.codecCtx)
            avformat_close_input(&self.formatCtx)
            throw AudioDecoderError.decodingFailed("Unable to initialize resampler.")
        }
        self.swrCtx = swr
        self.packet = av_packet_alloc()
        self.frame = av_frame_alloc()

        let dur: TimeInterval = if openFmt.pointee.duration > 0 {
            Double(openFmt.pointee.duration) / Double(AV_TIME_BASE)
        } else if stream.pointee.duration > 0, stream.pointee.time_base.den > 0 {
            Double(stream.pointee.duration) * av_q2d(stream.pointee.time_base)
        } else {
            0
        }
        self.duration = max(0, dur)

        let codecNameRaw = String(cString: avcodec_get_name(codecpar.codec_id))
        let bitDepthRaw = Int(codecpar.bits_per_raw_sample)
        self.streamInfo = AudioStreamInfo(
            codecName: detectedFormat == .unknown ? codecNameRaw.uppercased() : detectedFormat.rawValue,
            bitDepth: bitDepthRaw > 0 ? bitDepthRaw : (detectedFormat.isLikelyLossless ? 16 : nil),
            sampleRate: Int(sampleRate),
            channels: Int(outputChannels),
            bitrateKbps: codecpar.bit_rate > 0 ? Int(codecpar.bit_rate / 1000) : nil,
            isLossless: detectedFormat.isLikelyLossless || codecNameRaw.contains("lossless")
        )
    }

    deinit {
        var pkt: UnsafeMutablePointer<AVPacket>? = self.packet
        av_packet_free(&pkt)
        var frm: UnsafeMutablePointer<AVFrame>? = self.frame
        av_frame_free(&frm)
        var swr: OpaquePointer? = self.swrCtx
        swr_free(&swr)
        var cCtx: UnsafeMutablePointer<AVCodecContext>? = self.codecCtx
        avcodec_free_context(&cCtx)
        var fCtx: UnsafeMutablePointer<AVFormatContext>? = self.formatCtx
        avformat_close_input(&fCtx)
    }

    func readNextBuffer(frameCount: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        self.lock.lock()
        defer { self.lock.unlock() }

        guard let formatCtx = self.formatCtx,
              let codecCtx = self.codecCtx,
              let swrCtx = self.swrCtx,
              let packet = self.packet,
              let frame = self.frame
        else { return nil }

        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: self.processingFormat, frameCapacity: frameCount) else {
            return nil
        }
        var totalFrames: AVAudioFrameCount = 0
        let channelCount = Int(self.processingFormat.channelCount)

        while totalFrames < frameCount {
            let receiveResult = avcodec_receive_frame(codecCtx, frame)
            if receiveResult == 0 {
                let remaining = Int32(frameCount - totalFrames)
                let outSamples = min(
                    remaining,
                    swr_get_out_samples(swrCtx, frame.pointee.nb_samples)
                )
                if outSamples > 0, let floatChannelData = pcmBuffer.floatChannelData {
                    var outPointers: [UnsafeMutablePointer<UInt8>?] = (0 ..< channelCount).map { ch in
                        let ptr = floatChannelData[ch].advanced(by: Int(totalFrames))
                        return UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: UInt8.self)
                    }
                    let converted = outPointers.withUnsafeMutableBufferPointer { buf in
                        frame.pointee.withExtendedData { inData in
                            swr_convert(swrCtx, buf.baseAddress, outSamples, inData, frame.pointee.nb_samples)
                        }
                    }
                    if converted > 0 {
                        totalFrames += AVAudioFrameCount(converted)
                    }
                }
                av_frame_unref(frame)
                continue
            }

            if self.isEOF {
                let remaining = Int32(frameCount - totalFrames)
                if remaining > 0, let floatChannelData = pcmBuffer.floatChannelData {
                    var outPointers: [UnsafeMutablePointer<UInt8>?] = (0 ..< channelCount).map { ch in
                        let ptr = floatChannelData[ch].advanced(by: Int(totalFrames))
                        return UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: UInt8.self)
                    }
                    let flushed = outPointers.withUnsafeMutableBufferPointer { buf in
                        swr_convert(swrCtx, buf.baseAddress, remaining, nil, 0)
                    }
                    if flushed > 0 {
                        totalFrames += AVAudioFrameCount(flushed)
                    }
                }
                break
            }

            let readResult = av_read_frame(formatCtx, packet)
            if readResult < 0 {
                self.isEOF = true
                avcodec_send_packet(codecCtx, nil)
                continue
            }

            defer { av_packet_unref(packet) }
            if packet.pointee.stream_index == self.audioStreamIndex {
                avcodec_send_packet(codecCtx, packet)
            }
        }

        pcmBuffer.frameLength = totalFrames
        return totalFrames > 0 ? pcmBuffer : nil
    }

    func seek(to time: TimeInterval) throws {
        self.lock.lock()
        defer { self.lock.unlock() }

        guard let formatCtx = self.formatCtx, let codecCtx = self.codecCtx else { return }
        let clamped = max(0, time)
        let targetTS = Int64(clamped / av_q2d(self.timeBase))
        av_seek_frame(formatCtx, self.audioStreamIndex, targetTS, AVSEEK_FLAG_BACKWARD)
        avcodec_flush_buffers(codecCtx)
        self.isEOF = false
    }
}

private extension AVFrame {
    mutating func withExtendedData<R>(_ body: (UnsafeMutablePointer<UnsafePointer<UInt8>?>?) -> R) -> R {
        self.extended_data.withMemoryRebound(to: UnsafePointer<UInt8>?.self, capacity: 8) { ptr in
            body(ptr)
        }
    }
}

#endif
