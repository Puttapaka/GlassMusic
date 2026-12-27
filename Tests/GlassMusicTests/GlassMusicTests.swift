import SwiftUI
import AVFAudio
import Foundation
@preconcurrency import Libavcodec
import Testing
import WebKit
@testable import GlassMusic

@Suite("GlassMusic Core Tests")
struct GlassMusicTests {
    @Test("SAPISIDHASH generation matches deterministic SHA1 format")
    func sapisidHashFormat() {
        let header = YTMusicClient.makeSAPISIDHashHeader(
            sapisid: "test-sapisid",
            origin: "https://music.youtube.com",
            timestamp: 1_700_000_000
        )
        #expect(header.hasPrefix("SAPISIDHASH 1700000000_"))
        let parts = header.split(separator: "_")
        #expect(parts.count == 2)
        #expect(parts[1].count == 40)
    }

    @Test("Duration parser handles MM:SS and HH:MM:SS")
    func durationParsing() {
        #expect(InnerTubeParsers.parseDuration("3:45") == 225)
        #expect(InnerTubeParsers.parseDuration("1:02:03") == 3723)
        #expect(InnerTubeParsers.parseDuration("invalid") == nil)
    }

    @Test("Thumbnail URL upscaler rewrites googleusercontent dimensions")
    func thumbnailUpscale() {
        let original = URL(string: "https://lh3.googleusercontent.com/abc=w120-h120-l90-rj")
        let upscaled = ThumbnailURLHelper.upscale(original, size: 544)
        #expect(upscaled?.absoluteString == "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj")
    }

    @Test("Home parser extracts carousel sections and continuation token")
    func parseHomePayload() throws {
        let payload: [String: Any] = [
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicCarouselShelfRenderer": [
                                            "header": [
                                                "musicCarouselShelfBasicHeaderRenderer": [
                                                    "title": ["runs": [["text": "Quick picks"]]],
                                                ],
                                            ],
                                            "contents": [[
                                                "musicResponsiveListItemRenderer": [
                                                    "playlistItemData": ["videoId": "dQw4w9WgXcQ"],
                                                    "flexColumns": [
                                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Test Track"]]]]],
                                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Test Artist"], ["text": " • "], ["text": "3:33"]]]]],
                                                    ],
                                                ],
                                            ]],
                                        ],
                                    ]],
                                    "continuations": [[
                                        "nextContinuationData": ["continuation": "token-123"],
                                    ]],
                                ],
                            ],
                        ],
                    ]],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let response = InnerTubeParsers.parseHome(data)
        #expect(response.sections.count == 1)
        #expect(response.sections.first?.title == "Quick picks")
        #expect(response.sections.first?.isQuickPicks == true)
        #expect(response.continuationToken == "token-123")
        if case let .song(song) = response.sections.first?.items.first {
            #expect(song.videoId == "dQw4w9WgXcQ")
            #expect(song.title == "Test Track")
            #expect(song.artistsDisplay == "Test Artist")
            #expect(song.duration == 213)
        } else {
            Issue.record("Expected parsed song item")
        }
    }

    @Test("Search parser handles direct sectionListRenderer and suggestions")
    func parseSearchAndSuggestions() throws {
        let searchPayload: [String: Any] = [
            "contents": [
                "sectionListRenderer": [
                    "contents": [[
                        "musicShelfRenderer": [
                            "contents": [[
                                "musicResponsiveListItemRenderer": [
                                    "playlistItemData": ["videoId": "abc123"],
                                    "flexColumns": [
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Neeve"]]]]],
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "G.V. Prakash"], ["text": " • "], ["text": "4:12"]]]]],
                                    ],
                                ],
                            ]],
                        ],
                    ]],
                ],
            ],
        ]
        let searchData = try JSONSerialization.data(withJSONObject: searchPayload)
        let searchResult = InnerTubeParsers.parseSearch(searchData)
        #expect(searchResult.songs.count == 1)
        #expect(searchResult.songs.first?.title == "Neeve")

        let sugPayload: [String: Any] = [
            "contents": [[
                "searchSuggestionsSectionRenderer": [
                    "contents": [
                        ["searchSuggestionRenderer": ["suggestion": ["runs": [["text": "neeve song"]]]]],
                        ["historySuggestionRenderer": ["suggestion": ["runs": [["text": "neeve"]]]]],
                    ],
                ],
            ]],
        ]
        let sugData = try JSONSerialization.data(withJSONObject: sugPayload)
        let suggestions = InnerTubeParsers.parseSearchSuggestions(sugData)
        #expect(suggestions == ["neeve song", "neeve"])
    }

    @Test("Library playlists parser finds nested playlists and deduplicates")
    func parseLibraryPlaylists() throws {
        let payload: [String: Any] = [
            "contents": [
                "gridRenderer": [
                    "items": [
                        [
                            "musicTwoRowItemRenderer": [
                                "title": ["runs": [["text": "Road Trip"]]],
                                "subtitle": ["runs": [["text": "Playlist"]]],
                                "navigationEndpoint": [
                                    "browseEndpoint": [
                                        "browseId": "VLPL123",
                                        "browseEndpointContextSupportedConfigs": [
                                            "browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_PLAYLIST"],
                                        ],
                                    ],
                                ],
                            ],
                        ],
                        [
                            "musicTwoRowItemRenderer": [
                                "title": ["runs": [["text": "Road Trip"]]],
                                "navigationEndpoint": ["browseEndpoint": ["browseId": "VLPL123"]],
                            ],
                        ],
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let playlists = InnerTubeParsers.parseLibraryPlaylists(data)
        #expect(playlists.count == 1)
        #expect(playlists.first?.id == "VLPL123")
        #expect(playlists.first?.title == "Road Trip")
    }

    @Test("PlayerService manages queue, shuffle, repeat, and history")
    @MainActor
    func playerQueueAndRepeat() {
        let player = PlayerService()
        let songs = [
            Song(videoId: "v1", title: "One"),
            Song(videoId: "v2", title: "Two"),
            Song(videoId: "v3", title: "Three"),
        ]
        player.playQueue(songs, startingAt: 0)
        #expect(player.currentTrack?.videoId == "v1")
        #expect(player.queue.count == 3)
        #expect(player.recentHistory.first?.videoId == "v1")

        player.playNext(Song(videoId: "v4", title: "Four"))
        #expect(player.queue[1].videoId == "v4")

        player.next()
        #expect(player.currentTrack?.videoId == "v4")

        player.cycleRepeatMode()
        #expect(player.repeatMode == .all)
        player.cycleRepeatMode()
        #expect(player.repeatMode == .one)

        _ = player.consumePendingVideoLoad()
        player.next()
        #expect(player.currentTrack?.videoId == "v4")
        #expect(player.consumePendingCommand() == .seek(0))
        #expect(player.consumePendingVideoLoad() == nil)
    }

    @Test("AudioFormatDetector identifies formats from magic bytes and routes decoder fallback")
    func formatDetectionAndFallbackRouting() {
        #expect(AudioFormatDetector.detect(headerData: Data("fLaC\u{00}\u{00}\u{00}\u{22}".utf8)) == .flac)
        #expect(AudioFormatDetector.detect(headerData: Data("ID3\u{03}\u{00}".utf8)) == .mp3)
        #expect(AudioFormatDetector.detect(headerData: Data("MAC \u{90}\u{0F}".utf8)) == .ape)
        #expect(AudioFormatDetector.detect(headerData: Data("wvpk\u{10}\u{00}".utf8)) == .wavPack)
        #expect(AudioFormatDetector.detect(headerData: Data("MPCK\u{00}".utf8)) == .musepack)
        #expect(AudioFormatDetector.detect(headerData: Data("TTA1\u{01}\u{00}".utf8)) == .tta)
        #expect(AudioFormatDetector.detect(headerData: Data("DSD \u{1C}".utf8)) == .dsf)
        #expect(AudioFormatDetector.detect(headerData: Data("FRM8\u{00}\u{00}\u{00}\u{00}DSD ".utf8)) == .dff)
        #expect(AudioFormatDetector.detect(headerData: Data("OggS\u{00}\u{02}\u{00}\u{00}OpusHead".utf8)) == .opus)
        #expect(AudioFormatDetector.detect(headerData: Data("OggS\u{00}\u{02}\u{00}\u{00}\u{01}vorbis".utf8)) == .oggVorbis)

        var wmaLosslessBytes: [UInt8] = [
            0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
            0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
            0x00, 0x00, 0x63, 0x01,
        ]
        #expect(AudioFormatDetector.detect(headerData: Data(wmaLosslessBytes)) == .wmaLossless)
        wmaLosslessBytes[18] = 0x61
        #expect(AudioFormatDetector.detect(headerData: Data(wmaLosslessBytes)) == .wma)

        #expect(AudioContainerFormat.flac.prefersNativeAVFoundation == true)
        #expect(AudioContainerFormat.mp3.prefersNativeAVFoundation == true)
        #expect(AudioContainerFormat.wmaLossless.prefersNativeAVFoundation == false)
        #expect(AudioContainerFormat.ape.prefersNativeAVFoundation == false)
        #expect(AudioContainerFormat.dsf.prefersNativeAVFoundation == false)
        #expect(AudioContainerFormat.opus.prefersNativeAVFoundation == false)
    }

    @Test("LayeredAudioDecoder reports friendly fileNotFound error for missing files")
    func missingFileHandling() async {
        let missingURL = URL(fileURLWithPath: "/nonexistent/glassmusic_missing_track.flac")
        await #expect(throws: AudioDecoderError.self) {
            _ = try await LayeredAudioDecoder.probeMetadata(for: missingURL)
        }
        #expect(throws: AudioDecoderError.self) {
            _ = try LayeredAudioDecoder.openSession(for: missingURL)
        }
    }

    @Test("FFmpegKit registers decoders for WMA Lossless, APE, MP3, FLAC, Vorbis, Opus, WavPack, DSD, AC3, DTS")
    func ffmpegCodecsAvailable() {
        let requiredCodecs: [AVCodecID] = [
            AV_CODEC_ID_FLAC,
            AV_CODEC_ID_MP3,
            AV_CODEC_ID_WMAV2,
            AV_CODEC_ID_WMAPRO,
            AV_CODEC_ID_WMALOSSLESS,
            AV_CODEC_ID_APE,
            AV_CODEC_ID_VORBIS,
            AV_CODEC_ID_OPUS,
            AV_CODEC_ID_WAVPACK,
            AV_CODEC_ID_MUSEPACK8,
            AV_CODEC_ID_TTA,
            AV_CODEC_ID_DSD_LSBF,
            AV_CODEC_ID_AC3,
            AV_CODEC_ID_DTS,
        ]
        for codecID in requiredCodecs {
            #expect(avcodec_find_decoder(codecID) != nil)
        }
    }

    @Test("LayeredAudioDecoder decodes real WAV and FLAC files via native and FFmpeg layers")
    func decodeRealWAVAndFLAC() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("glassmusic-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appendingPathComponent("tone.wav")
        let flacURL = tempDir.appendingPathComponent("tone.flac")
        let corruptURL = tempDir.appendingPathComponent("corrupt.wma")

        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44100, channels: 2, interleaved: true)!
        let frameCount: AVAudioFrameCount = 22050
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        if let samples = buffer.int16ChannelData?[0] {
            for i in 0 ..< Int(frameCount) {
                let val = Int16(sinf(2.0 * .pi * 440.0 * Float(i) / 44100.0) * 8000.0)
                samples[i * 2] = val
                samples[i * 2 + 1] = val
            }
        }
        do {
            let wavFile = try AVAudioFile(
                forWriting: wavURL,
                settings: format.settings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
            try wavFile.write(from: buffer)

            let flacSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 2,
            ]
            let flacFile = try AVAudioFile(
                forWriting: flacURL,
                settings: flacSettings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
            try flacFile.write(from: buffer)
        }

        #expect(AudioFormatDetector.detect(url: wavURL) == .wav)
        #expect(AudioFormatDetector.detect(url: flacURL) == .flac)

        let meta = try await LayeredAudioDecoder.probeMetadata(for: flacURL)
        #expect(meta.streamInfo.codecName == "FLAC")
        #expect(meta.streamInfo.sampleRate == 44100)
        #expect(meta.duration > 0.2)

        let nativeSession = try LayeredAudioDecoder.openSession(for: flacURL)
        let decodedNative = try nativeSession.readNextBuffer(frameCount: 4096)
        #expect((decodedNative?.frameLength ?? 0) > 0)

        let ffmpegSession = try FFmpegAudioSession(url: flacURL, detectedFormat: .flac)
        let decodedFFmpeg = try ffmpegSession.readNextBuffer(frameCount: 4096)
        #expect((decodedFFmpeg?.frameLength ?? 0) > 0)

        try Data("not-a-valid-wma-file".utf8).write(to: corruptURL)
        #expect(throws: AudioDecoderError.self) {
            _ = try FFmpegAudioSession(url: corruptURL, detectedFormat: .wma)
        }
    }

    @Test("PlayerService syncs WebView auto-advance metadata and backfills track duration in history")
    @MainActor
    func webViewSyncAndDurationBackfill() {
        let player = PlayerService()
        let initial = Song(videoId: "weeknd1", title: "Blinding Lights", duration: nil)
        player.play(song: initial, inQueue: [initial])
        _ = player.consumePendingVideoLoad()

        player.updateFromWebView(isPlaying: true, progress: 5, duration: 210, ended: false)
        #expect(player.currentTrack?.duration == 210)
        #expect(player.recentHistory.first?.duration == 210)
        #expect(player.playEvents.last?.song.duration == 210)

        player.updateFromWebView(
            isPlaying: true,
            progress: 1,
            duration: 245,
            ended: false,
            webVideoId: "tame1",
            webTitle: "Dracula",
            webArtist: "Tame Impala",
            webArtworkURL: "https://example.com/dracula.jpg"
        )
        #expect(player.currentTrack?.videoId == "tame1")
        #expect(player.currentTrack?.title == "Dracula")
        #expect(player.currentTrack?.artistsDisplay == "Tame Impala")
        #expect(player.recentHistory.first?.videoId == "tame1")
    }

    @Test("LyricsService parses standard and word-level LRC timestamps")
    func syncedLyricsParsing() {
        let lrc = """
        [00:12.50] Blinding lights in the night
        [00:16.00] <00:16.00> I <00:16.40> said <00:16.90> ooh
        """
        let lines = LyricsService.parseLRC(lrc)
        #expect(lines.count == 2)
        #expect(lines[0].startTimeMs == 12500)
        #expect(lines[0].words.count == 5)
        #expect(lines[0].words[0].startTime == 12.5)
        #expect(lines[1].startTimeMs == 16000)
        #expect(lines[1].words.map(\.text) == ["I", "said", "ooh"])
        #expect(lines[1].words[1].startTime == 16.4)
    }

    @Test("Search parser extracts flexColumn watchEndpoint songs, albums, and card contents")
    func parseFlexColumnSearchResults() throws {
        let payload: [String: Any] = [
            "contents": [
                "tabbedSearchResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [
                                        [
                                            "musicCardShelfRenderer": [
                                                "title": ["runs": [["text": "Bruno Mars"]]],
                                                "onTap": ["browseEndpoint": ["browseId": "UC123"]],
                                                "contents": [[
                                                    "musicResponsiveListItemRenderer": [
                                                        "flexColumns": [
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Count on Me", "navigationEndpoint": ["watchEndpoint": ["videoId": "vid1"]]]]]]],
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Bruno Mars"]]]]],
                                                        ],
                                                    ],
                                                ]],
                                            ],
                                        ],
                                        [
                                            "musicShelfRenderer": [
                                                "contents": [[
                                                    "musicResponsiveListItemRenderer": [
                                                        "flexColumns": [
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Doo-Wops & Hooligans", "navigationEndpoint": ["browseEndpoint": ["browseId": "MPRE456"]]]]]]],
                                                            ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Album • Bruno Mars"]]]]],
                                                        ],
                                                    ],
                                                ]],
                                            ],
                                        ],
                                    ],
                                ],
                            ],
                        ],
                    ]],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let response = InnerTubeParsers.parseSearch(data)
        #expect(response.artists.count == 1)
        #expect(response.songs.count == 1)
        #expect(response.songs.first?.videoId == "vid1")
        #expect(response.albums.count == 1)
        #expect(response.albums.first?.id == "MPRE456")
    }

    @Test("Listen Together protobuf codec round-trips envelope, playback action, and invite codes")
    @MainActor
    func listenTogetherCodecAndInviteParsing() {
        let track = LTTrackInfo(
            id: "dQw4w9WgXcQ",
            title: "Never Gonna Give You Up",
            artist: "Rick Astley",
            album: "Whenever You Need Somebody",
            durationMs: 213_000,
            thumbnail: "https://example.com/art.jpg"
        )
        let actionBytes = LTCodec.encodePlaybackAction(
            action: LTPlaybackAction.changeTrack,
            trackId: track.id,
            positionMs: 12_500,
            trackInfo: track,
            queue: [track],
            replaceQueue: true,
            hostSequence: 7
        )
        let frame = LTCodec.encodeEnvelope(type: LTMessageType.playbackAction, payload: actionBytes, requestId: 42)
        let envelope = LTCodec.decodeEnvelope(frame)
        #expect(envelope?.type == LTMessageType.playbackAction)
        #expect(envelope?.requestId == 42)

        let decoded = LTCodec.decodePlaybackAction(envelope?.payload ?? Data())
        #expect(decoded.action == LTPlaybackAction.changeTrack)
        #expect(decoded.trackId == "dQw4w9WgXcQ")
        #expect(decoded.positionMs == 12_500)
        #expect(decoded.trackInfo?.title == "Never Gonna Give You Up")
        #expect(decoded.queue.count == 1)
        #expect(decoded.replaceQueue == true)
        #expect(decoded.hostSequence == 7)

        #expect(ListenTogetherService.extractRoomCode(from: "glassmusic://listen?code=abcd1234") == "ABCD1234")
        #expect(ListenTogetherService.extractRoomCode(from: "https://glassmusic.app/party?r=xyz98765") == "XYZ98765")
        #expect(ListenTogetherService.extractRoomCode(from: "glassmusic://listen-together/room4242") == "ROOM4242")
        #expect(ListenTogetherService.extractRoomCode(from: "  ab12cd34  ") == "AB12CD34")
    }

    @Test("LyricsTranslationService detects non-Latin scripts and performs offline romanization")
    func lyricsRomanizationHelpers() {
        #expect(LyricsTranslationService.isPurelyLatinScript("Hello world!") == true)
        #expect(LyricsTranslationService.isPurelyLatinScript("こんにちは") == false)
        #expect(LyricsTranslationService.isPurelyLatinScript("안녕하세요") == false)

        let romJa = LyricsTranslationService.offlineRomanize("こんにちは")
        #expect(!romJa.isEmpty)
        #expect(LyricsTranslationService.isPurelyLatinScript(romJa) == true)

        let romKo = LyricsTranslationService.offlineRomanize("안녕")
        #expect(!romKo.isEmpty)
        #expect(LyricsTranslationService.isPurelyLatinScript(romKo) == true)
    }

    @Test("WorldRadioService parses valid stations, deduplicates stream URLs, and skips invalid entries")
    func worldRadioStationParsing() {
        let raw: [[String: Any]] = [
            [
                "stationuuid": "st-1",
                "name": "BBC Radio 1",
                "url_resolved": "https://stream.example.com/bbc1.mp3",
                "country": "United Kingdom",
                "countrycode": "GB",
                "tags": "pop,rock,uk",
                "codec": "MP3",
                "bitrate": 128,
                "votes": 500,
            ],
            [
                "stationuuid": "st-dup",
                "name": "BBC Radio 1 Duplicate",
                "url_resolved": "https://stream.example.com/bbc1.mp3",
            ],
            [
                "stationuuid": "st-bad",
                "name": "Invalid Scheme",
                "url_resolved": "ftp://stream.example.com/bad",
            ],
        ]
        let stations = WorldRadioService.parseStations(raw)
        #expect(stations.count == 1)
        #expect(stations.first?.name == "BBC Radio 1")
        #expect(stations.first?.countryCode == "GB")
        #expect(stations.first?.tags == ["pop", "rock", "uk"])
        #expect(stations.first?.streamBadge == "MP3 • 128 kbps • GB")
    }

    @Test("AudioEffectsController applies EQ presets, clamps band gains, and manages sleep timer")
    @MainActor
    func audioEffectsAndSleepTimer() {
        let fx = AudioEffectsController.shared
        fx.applyPreset(.bassBoost)
        #expect(fx.isEQEnabled == true)
        #expect(fx.bandGains[0] == 6)

        fx.setBandGain(index: 0, gain: 25)
        #expect(fx.selectedPreset == .custom)
        #expect(fx.bandGains[0] == 12)

        fx.resetEQ()
        #expect(fx.selectedPreset == .flat)
        #expect(fx.preampDB == 0)

        fx.startSleepAtEndOfTrack()
        #expect(fx.isSleepTimerActive == true)
        #expect(fx.sleepDisplayString == "End of Track")
        fx.cancelSleepTimer()
        #expect(fx.isSleepTimerActive == false)
    }

    @Test("PlayerService reorders, removes, and clears queue items safely")
    @MainActor
    func queueEditingOperations() {
        let player = PlayerService()
        let songs = [
            Song(videoId: "q1", title: "One"),
            Song(videoId: "q2", title: "Two"),
            Song(videoId: "q3", title: "Three"),
        ]
        player.play(song: songs[0], inQueue: songs)
        #expect(player.queue.count == 3)

        player.moveQueueItem(from: 2, to: 1)
        #expect(player.queue.map(\.videoId) == ["q1", "q3", "q2"])
        #expect(player.currentIndex == 0)

        player.removeFromQueue(at: 1)
        #expect(player.queue.map(\.videoId) == ["q1", "q2"])

        player.clearUpcomingQueue()
        #expect(player.queue.map(\.videoId) == ["q1"])
    }

    @Test("AudioEffectsController clamps playback rate and lyrics sync offset")
    @MainActor
    func playbackRateAndLyricsOffsetClamping() {
        let fx = AudioEffectsController.shared
        let prevRate = fx.playbackRate
        let prevOffset = fx.lyricsOffsetSeconds
        defer {
            fx.playbackRate = prevRate
            fx.lyricsOffsetSeconds = prevOffset
        }

        fx.playbackRate = 3.5
        #expect(fx.playbackRate == 2.0)
        fx.playbackRate = 0.2
        #expect(fx.playbackRate == 0.5)
        fx.playbackRate = 1.25
        #expect(fx.playbackRate == 1.25)

        fx.lyricsOffsetSeconds = 0
        fx.nudgeLyricsOffset(by: 0.5)
        #expect(fx.lyricsOffsetSeconds == 0.5)
        fx.lyricsOffsetSeconds = 10.0
        #expect(fx.lyricsOffsetSeconds == 5.0)
        fx.lyricsOffsetSeconds = -10.0
        #expect(fx.lyricsOffsetSeconds == -5.0)
    }

    @Test("PlayerService unloads YouTube Music WebView when switching to radio")
    @MainActor
    func webViewUnloadsOnSourceSwitch() {
        let player = PlayerService()
        player.play(song: Song(videoId: "yt-test", title: "YT Track"))
        _ = player.consumePendingCommand()
        let station = RadioStation(
            id: "r1",
            name: "Test FM",
            streamURL: "https://stream.example.com/live.mp3",
            homepage: nil,
            favicon: nil,
            country: "US",
            countryCode: "US",
            language: "english",
            tags: ["pop"],
            codec: "MP3",
            bitrate: 128,
            votes: 1
        )
        player.playRadio(station)
        #expect(player.consumePendingCommand() == .unload)
        player.stop()
    }

    @Test("Playlist video IDs are de-duplicated and malformed IDs dropped before saving")
    func sanitizeVideoIds() {
        let ids = ["dQw4w9WgXcQ", "dQw4w9WgXcQ", "", "local://abc", "radio://x", " kJQP7kiw5Fk ", "bad id!!xx_"]
        #expect(YTMusicClient.sanitizedVideoIds(ids) == ["dQw4w9WgXcQ", "kJQP7kiw5Fk"])
    }

    @Test("Saving the queue reports a reason instead of failing silently")
    @MainActor
    func saveQueueReportsReason() async {
        let player = PlayerService()
        let result = await player.saveQueueAsPlaylist(title: "Mix")
        if case .failed = result {} else { Issue.record("expected failure without a client") }
    }

    @Test("WebView commands queue up instead of overwriting each other")
    @MainActor
    func commandsAreQueued() {
        let player = PlayerService()
        player.play(song: Song(videoId: "dQw4w9WgXcQ", title: "A"))
        _ = player.consumePendingVideoLoad()
        player.seek(to: 10)
        player.togglePlayPause()
        player.setVolume(0.5)
        let commands = player.consumePendingCommands()
        #expect(commands.contains(.seek(10)))
        #expect(commands.contains(.pause))
        #expect(commands.contains(.setVolume(0.5)))
    }

    @Test("Start Radio resets the queue to the seed song")
    @MainActor
    func startRadioResetsQueue() {
        let player = PlayerService()
        player.playQueue([Song(videoId: "aaaaaaaaaaa", title: "A"), Song(videoId: "bbbbbbbbbbb", title: "B")])
        player.startRadio(from: Song(videoId: "ccccccccccc", title: "C"))
        #expect(player.queue.map(\.videoId) == ["ccccccccccc"])
        #expect(player.currentTrack?.videoId == "ccccccccccc")
    }

    @Test("Smart playlists filter, sort, and limit local tracks by rules and play counts")
    func smartPlaylistEvaluation() {
        let now = Date()
        let flac = AudioStreamInfo(codecName: "FLAC", bitDepth: 24, sampleRate: 96000, channels: 2, bitrateKbps: nil, isLossless: true)
        let mp3 = AudioStreamInfo(codecName: "MP3", bitDepth: nil, sampleRate: 44100, channels: 2, bitrateKbps: 320, isLossless: false)
        let a = LocalTrack(fileURL: URL(fileURLWithPath: "/a.flac"), title: "Alpha", artist: "Radiohead", duration: 300, streamInfo: flac, dateAdded: now.addingTimeInterval(-86400 * 2))
        let b = LocalTrack(fileURL: URL(fileURLWithPath: "/b.mp3"), title: "Beta", artist: "Radiohead", duration: 120, streamInfo: mp3, dateAdded: now.addingTimeInterval(-86400 * 60))
        let c = LocalTrack(fileURL: URL(fileURLWithPath: "/c.flac"), title: "Gamma", artist: "Bjork", duration: 200, streamInfo: flac, dateAdded: now)
        let library = [a, b, c]
        let stats = LocalPlayStats.build(from: [
            PlayEvent(song: b.toSong(), date: now), PlayEvent(song: b.toSong(), date: now), PlayEvent(song: a.toSong(), date: now),
        ])

        let radioheadLossless = SmartPlaylist(name: "RL", rules: [
            SmartRule(field: .artist, op: .is, text: "radiohead"), SmartRule(field: .lossless, op: .isTrue),
        ])
        #expect(SmartPlaylistEvaluator.tracks(for: radioheadLossless, in: library, stats: stats, now: now).map(\.title) == ["Alpha"])

        var anyRule = radioheadLossless
        anyRule.matchAll = false
        anyRule.sort = .title
        #expect(SmartPlaylistEvaluator.tracks(for: anyRule, in: library, stats: stats, now: now).map(\.title) == ["Alpha", "Beta", "Gamma"])

        let mostPlayed = SmartPlaylist(name: "MP", rules: [SmartRule(field: .playCount, op: .greaterThan, number: 0)], sort: .mostPlayed, limit: 1)
        #expect(SmartPlaylistEvaluator.tracks(for: mostPlayed, in: library, stats: stats, now: now).map(\.title) == ["Beta"])

        let recent = SmartPlaylist(name: "R", rules: [
            SmartRule(field: .addedWithinDays, op: .within, number: 30), SmartRule(field: .durationMinutes, op: .lessThan, number: 4),
        ])
        #expect(SmartPlaylistEvaluator.tracks(for: recent, in: library, stats: stats, now: now).map(\.title) == ["Gamma"])

        let neverPlayed = SmartPlaylist(name: "N", rules: [SmartRule(field: .playCount, op: .equals, number: 0)])
        #expect(SmartPlaylistEvaluator.tracks(for: neverPlayed, in: library, stats: stats, now: now).map(\.title) == ["Gamma"])
    }

    @Test("Only user playlists are offered for deletion")
    func deletablePlaylistIds() {
        #expect(YTMusicClient.isDeletablePlaylistId("VLPLabc123"))
        #expect(YTMusicClient.isDeletablePlaylistId("PLabc123"))
        #expect(!YTMusicClient.isDeletablePlaylistId("VLLM"))
        #expect(!YTMusicClient.isDeletablePlaylistId("VLSE"))
        #expect(!YTMusicClient.isDeletablePlaylistId("RDCLAK5uy"))
    }
}

@Suite("Listening recap")
struct RecapTests {
    private let now = Date(timeIntervalSince1970: 1_735_732_800)
    private func event(_ id: String, _ artist: String, _ offset: Double, _ duration: Double? = nil) -> PlayEvent {
        PlayEvent(song: Song(videoId: id, title: id, artists: [ArtistRef(id: nil, name: artist)], duration: duration),
                  date: now.addingTimeInterval(offset))
    }

    @Test func calendarBoundaries() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let log = [event("today", "A", 0), event("early", "B", -6.5 * 86400),
                   event("previous", "A", -6.5 * 86400 - 1), event("last year", "C", -31 * 86400),
                   event("future", "C", 100)]
        let totals = ListeningPeriod.allCases.map { ListeningSummary(log, period: $0, now: now, calendar: calendar).plays }
        #expect(totals == [2, 3, 1, 4])
    }

    @Test func tiedRanksAndDurations() {
        let log = [event("a", "One", -1, 120), event("b", "Two", -2), event("a", "One", -3, 60),
                   event("c", "Three", 0, -1), event("radio://abc", "Station", -1, 120)]
        let summary = ListeningSummary(log, period: .all, now: now)
        #expect(summary.artists.map(\.rank) == [1, 2, 2])
        #expect(summary.songs.map(\.id) == ["a", "c", "b"])
        #expect(summary.songs.last?.plays == "1 play")
        #expect(summary.plays == 4)
        #expect(summary.knownDurations == 2)
        #expect(summary.seconds == 180)
        #expect(summary.peakCount == 4)
        #expect(summary.hours.count == 24)
        #expect(summary.hours.reduce(0, +) == 4)
    }

    @Test func noHistory() {
        let summary = ListeningSummary([], period: .week)
        #expect(summary.peak == nil)
        #expect(summary.days == 0)
        #expect(summary.minutes == "—")
    }

    @MainActor @Test func queueEntryKeepsSource() {
        let player = PlayerService()
        let songs = [Song(videoId: "one", title: "First"), Song(videoId: "two", title: "Second")]
        player.playQueue(songs)
        player.playQueueEntry(at: 1)
        #expect(player.currentTrack == songs[1])
        player.playQueueEntry(at: 99)
        #expect(player.currentTrack == songs[1])
    }

    @MainActor @Test func oneQueueAcrossServices() {
        let player = PlayerService(), apple = FakeAppleMusic()
        player.appleMusicTransport = apple
        let songs = ["fixture0001", "applemusic://1", "applemusic://2", "fixture0002"].map { Song(videoId: $0, title: $0, duration: 100) }
        let plays = player.playEvents.count
        player.playQueue(songs)
        #expect(player.activeSource == .youtubeMusic)
        _ = player.consumePendingVideoLoad()
        player.updateFromWebView(isPlaying: true, progress: 1, duration: 100, ended: false)
        player.updateFromWebView(isPlaying: false, progress: 100, duration: 100, ended: true)
        #expect(player.activeSource == .appleMusic && apple.played == ["applemusic://1"])
        #expect(player.consumePendingCommands().contains(.unload))
        // A late message from the web player must not disturb the Apple Music song.
        player.updateFromWebView(isPlaying: true, progress: 3, duration: 9, ended: false, webVideoId: "other")
        #expect(player.queue == songs && player.currentTrack == songs[1])
        for playing in [true, false, true] { player.updateFromAppleMusic(isPlaying: playing, progress: 1) }
        player.appleMusicSongEnded()
        #expect(apple.played == ["applemusic://1", "applemusic://2"] && apple.stops == 0)
        player.playNext(Song(videoId: "fixture0003", title: "Added"))
        player.appleMusicSongEnded()
        #expect(player.activeSource == .youtubeMusic && player.consumePendingVideoLoad() == "fixture0003" && apple.stops == 1)
        #expect(!player.consumePendingCommands().contains(.unload))
        player.previous()
        #expect(player.currentTrack == songs[2])
        #expect(player.playEvents.count == plays + 5)
        player.toggleShuffle()
        #expect(Set(player.queue).count == 5 && player.queue.first == songs[2])
        player.toggleShuffle()
        #expect(player.queue.count == 5 && player.currentTrack == songs[2])
    }

    @MainActor @Test func queueEndsAndReplays() {
        let player = PlayerService(), apple = FakeAppleMusic()
        player.appleMusicTransport = apple
        player.playQueue([Song(videoId: "applemusic://1", title: "Last", duration: 100)])
        player.updateFromAppleMusic(isPlaying: true, progress: 99)
        player.appleMusicSongEnded()
        #expect(!player.isPlaying && player.progress == 0)
        player.togglePlayPause()
        #expect(player.isPlaying && apple.played.count == 2)
        player.reportAppleMusicError("No connection")
        #expect(player.localPlaybackError != nil && !player.isPlaying)
        player.togglePlayPause()
        #expect(player.localPlaybackError == nil && apple.played.count == 3)
    }

    @Test func appleSongEnding() {
        #expect(AppleMusicPlayback.isOver(isPlaying: false, time: 0, lastTime: 199, duration: 200))
        #expect(!AppleMusicPlayback.isOver(isPlaying: false, time: 80, lastTime: 80, duration: 200))
        #expect(!AppleMusicPlayback.isOver(isPlaying: true, time: 199.5, lastTime: 199, duration: 200))
        #expect(!AppleMusicPlayback.isOver(isPlaying: false, time: 0, lastTime: 0, duration: 0))
    }

    @Test func sameSongOnSeveralServices() {
        func song(_ id: String, _ title: String, _ artist: String, _ length: Double? = nil) -> Song {
            Song(videoId: id, title: title, artists: [ArtistRef(id: nil, name: artist)], duration: length)
        }
        let apple = [song("applemusic://1", "Halo", "Beyoncé", 261), song("applemusic://2", "Halo (Live)", "Beyoncé", 300)]
        let youtube = [song("yt1", "Halo (Official Video)", "Beyonce", 262), song("yt2", "Halo", "Beyoncé", 400)]
        let merged = SongMatch.merge([apple, youtube], preferred: [.files, .youtubeMusic, .appleMusic])
        #expect(merged.map { $0.versions.map(\.videoId) } == [["yt1", "applemusic://1"], ["applemusic://2"], ["yt2"]])
        #expect(SongMatch.key(song("x", "Halo", "Unknown Artist")) == nil)
        #expect(SongMatch.key(song("x", "夜に駆ける", "YOASOBI")) != nil)
    }

    @Test func appleMusicItems() throws {
        let json = """
        {"data":[{"id":"1","type":"songs","attributes":{"name":"Song","artistName":"Artist","albumName":"Album","durationInMillis":1500,"artwork":{"url":"https://a.example/{w}x{h}bb.{f}"}}},
        {"id":"l.2","type":"library-albums","attributes":{"name":"Album","artistName":"Artist","releaseDate":"2024-05-01"}},
        {"id":"p.3","type":"library-playlists","attributes":{"name":"Mix"}},
        {"id":"r.4","type":"library-artists","attributes":{"name":"Artist"},"relationships":{"catalog":{"data":[{"id":"4","type":"artists","attributes":{"name":"Artist","artwork":{"url":"https://a.example/{w}x{h}.jpg"}}}]}}},
        {"id":"ra.5","type":"stations","attributes":{"name":"Station"}},{"id":"6","type":"music-videos","attributes":{"name":"Video"}}],"next":null}
        """
        let items = try JSONDecoder().decode(AMPage.self, from: Data(json.utf8)).data.compactMap(\.item)
        #expect(items.count == 5 && items.allSatisfy { $0.source == .appleMusic })
        guard case let .song(song) = items[0], case let .artist(artist) = items[3], case let .song(station) = items[4] else { throw CancellationError() }
        #expect(song.duration == 1.5 && song.thumbnailURL?.absoluteString == "https://a.example/600x600bb.jpg")
        #expect(artist.thumbnailURL != nil && station.isLive && !song.isLive)
    }
}

@MainActor private final class FakeAppleMusic: AppleMusicTransport {
    var played: [String] = []
    var stops = 0
    func play(_ song: Song, at position: TimeInterval) { self.played.append(song.videoId) }
    func pause() {}
    func resume() {}
    func skipInStation() {}
    func seek(to time: TimeInterval) {}
    func stop() { self.stops += 1 }
}

@Suite("YouTube playback shield")
struct AdShieldTests {
    @MainActor @Test func filtersBeforePlayback() async throws {
        let web = WKWebView()
        let script = PlayerWebView.filterScript(enabled: true)
        web.loadHTMLString("<html></html>", baseURL: URL(string: "https://music.youtube.com/"))
        for _ in 0..<200 {
            if !web.isLoading { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let result = try await web.callAsyncJavaScript("""
            \(script)
            const checks = [];
            const fixture = () => ({
                playabilityStatus:{status:'OK'}, videoDetails:{videoId:'fixture'},
                streamingData:{formats:[1]}, captions:{text:'keep'},
                adPlacements:[1], playerAds:[2], adSlots:[3], adBreakHeartbeatParams:'ad'
            });
            function schedule(p) {
                checks.push(!p.adPlacements && !p.playerAds && !p.adSlots && !p.adBreakHeartbeatParams,
                    p.streamingData.formats[0] === 1 && p.captions.text === 'keep');
            }
            window.ytInitialPlayerResponse = fixture();
            schedule(window.ytInitialPlayerResponse);
            const text = JSON.stringify(fixture());
            schedule(JSON.parse(text));
            schedule(await new Response(text).json());
            schedule(JSON.parse(JSON.stringify({playerResponse:fixture()})).playerResponse);
            const xhr = new XMLHttpRequest();
            xhr.open('GET', 'data:application/json,' + encodeURIComponent(text));
            xhr.responseType = 'json';
            await new Promise((resolve,reject) => { xhr.onload=resolve; xhr.onerror=reject; xhr.send(); });
            schedule(xhr.response);
            checks.push(JSON.parse('{"adSlots":[1]}').adSlots.length === 1);
            window.gmSetAdFilter(false);
            checks.push(JSON.parse(text).adPlacements.length === 1);
            window.gmSetAdFilter(true);
            schedule(JSON.parse(text));
            return checks;
            """, arguments: [:], in: nil, contentWorld: .page)
        let checks = try #require(result as? [Bool])
        #expect(checks == Array(repeating: true, count: 14))
    }

    @MainActor @Test func skipWithoutMuting() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let result = try await web.callAsyncJavaScript("""
            const player = document.createElement('div');
            document.documentElement.append(player);
            player.innerHTML = '<video></video><button class="ytp-skip-ad-button" disabled>Skip</button>';
            const video = player.querySelector('video');
            const button = player.querySelector('button');
            let clicks = 0;
            button.onclick = () => clicks++;
            const tick = () => new Promise(resolve => setTimeout(resolve, 12));
            \(PlayerWebView.adScript(enabled: true))
            player.className = 'ad-showing';
            await tick();
            const checks = [!video.muted, clicks === 0];
            button.disabled = false;
            await tick();
            checks.push(clicks === 1, !video.muted);
            window.gmSetAdSkip(false);
            player.className = '';
            await tick();
            player.className = 'ad-interrupting';
            await tick();
            checks.push(clicks === 1);
            window.gmSetAdSkip(true);
            checks.push(clicks === 2, !video.muted);
            return checks;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let checks = try #require(result as? [Bool])
        #expect(checks == Array(repeating: true, count: 7))
    }
}

@Suite("Artist photos and room sessions")
struct ProfileAndRoomTests {
    @MainActor @Test func profileIdentity() {
        let photo = URL(string: "https://example.org/photo")
        let choices = [Artist(id: "UC1", name: "Artist Radio"), Artist(id: "UC2", name: "Artist", thumbnailURL: photo)]
        #expect(ArtistPhotos.match(choices, name: "ARTIST", channel: nil) == photo)
        #expect(ArtistPhotos.match(choices, name: "Artist", channel: "UC3") == nil)
        #expect(ArtistPhotos.match(choices, name: "Alias", channel: "UC2") == photo)
        for id in ["local://test", "applemusic://123", "radio://test"] {
            let entry = ListeningSummary.Entry(id: "Artist", song: Song(videoId: id, title: "Song"), count: 1, rank: 1)
            #expect(ArtistPhotos.key(entry) == nil)
        }
    }

    @MainActor @Test func roomSession() {
        let host = ListenTogetherService(username: "Host", server: "ws://localhost")
        let guest = ListenTogetherService(username: "Listener", server: "ws://localhost")
        func event(_ type: String, _ first: String, _ second: String) -> Data {
            var writer = ProtobufWriter()
            writer.writeString(first, field: 1)
            writer.writeString(second, field: 2)
            return LTCodec.encodeEnvelope(type: type, payload: writer.data)
        }
        host.handleIncomingData(event(LTMessageType.roomCreated, "ABC123", "owner"))
        #expect(host.isHost && host.isInRoom)
        for _ in 0..<2 { host.handleIncomingData(event(LTMessageType.joinRequest, "guest", "Listener")) }
        #expect(host.pendingJoinRequests.count == 1)
        host.approveJoin(userId: "guest")
        #expect(host.pendingJoinRequests.isEmpty)
        guest.handleIncomingData(event(LTMessageType.joinApproved, "ABC123", "guest"))
        host.handleIncomingData(event(LTMessageType.userJoined, "guest", "Listener"))
        #expect(guest.roomCode == host.roomCode && !guest.isHost && host.users.count == 2)
        var playing = false
        var position = 0.0
        guest.onSetPlayingRemote = { playing = $0 }
        guest.onSeekRemote = { position = $0 }
        for action in [LTPlaybackAction.play, LTPlaybackAction.pause] {
            let payload = LTCodec.encodePlaybackAction(action: action, positionMs: 2345)
            guest.handleIncomingData(LTCodec.encodeEnvelope(type: LTMessageType.syncPlayback, payload: payload))
            #expect(playing == (action == LTPlaybackAction.play))
            #expect(position == 2.345)
        }
        guest.leaveRoom()
        host.handleIncomingData(event(LTMessageType.userLeft, "guest", "Listener"))
        #expect(host.users.count == 1 && !guest.isInRoom)
        host.leaveRoom()
        #expect(!host.isHost && host.users.isEmpty)
    }
}

#if DEBUG
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["GLASSMUSIC_LIVE_ROOM"] == "1"))
func liveRoomRoundTrip() async throws {
    let server = ListenTogetherService.defaultServerURL
    let host = ListenTogetherService(username: "TestHost", server: server)
    let guest = ListenTogetherService(username: "TestListener", server: server)
    defer { guest.leaveRoom(); host.leaveRoom() }
    func waitFor(_ stage: String, _ ready: () -> Bool) async throws {
        for _ in 0..<120 {
            if ready() { return }
            if host.lastError != nil || guest.lastError != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(ready(), "Failed at \(stage): \(host.lastError ?? guest.lastError ?? "timeout")")
    }
    host.createRoom()
    try await waitFor("create") { host.isHost && host.isInRoom }
    guest.joinRoom(input: try #require(host.roomCode))
    try await waitFor("request") { host.pendingJoinRequests.contains { $0.username == "TestListener" } }
    let request = try #require(host.pendingJoinRequests.first(where: { $0.username == "TestListener" }))
    host.approveJoin(userId: request.userId)
    try await waitFor("join") { guest.isInRoom && host.users.count == 2 }
    guest.interruptConnectionForTesting()
    try await waitFor("reconnect") { guest.statusMessage?.hasPrefix("Reconnected to room") == true }
    #expect(guest.userId == request.userId && guest.roomCode == host.roomCode)
    let track = Song(videoId: "testSong001", title: "Test fixture")
    host.broadcastTrackChange(song: track, queue: [track])
    try await waitFor("sync track") { guest.currentSyncedTrack?.id == track.videoId }
    var position: TimeInterval?
    guest.onSeekRemote = { position = $0 }
    host.broadcastSeek(positionMs: 3500)
    try await waitFor("seek") { position == 3.5 }
    var playing: Bool?
    guest.onSetPlayingRemote = { playing = $0 }
    host.broadcastPlay(positionMs: 3500)
    try await waitFor("play") { playing == true }
    host.broadcastPause(positionMs: 4000)
    try await waitFor("pause") { playing == false }
    let suggestion = Song(videoId: "testSong002", title: "Second fixture")
    guest.suggestTrack(suggestion)
    try await waitFor("suggest") { host.pendingSuggestions.first?.trackInfo.id == suggestion.videoId }
    var appended: Song?
    host.onAppendSuggestedTrack = { appended = $0 }
    host.approveSuggestion(try #require(host.pendingSuggestions.first))
    #expect(appended?.videoId == suggestion.videoId)
    host.transferHost(to: try #require(guest.userId))
    try await waitFor("host transfer") { guest.isHost && !host.isHost }
    host.leaveRoom()
    try await waitFor("leave") { guest.users.count == 1 }
}
#endif

@Suite("Debug feature regression checks")
@MainActor
struct FeatureRegressionTests {
    @Test func folderRescan() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Audio")
        let child = folder.appendingPathComponent("Nested")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let state = root.appendingPathComponent("library.json")
        let initial = LocalLibraryStore(stateURL: state)
        await initial.importURLs([folder, child])
        let library = LocalLibraryStore(stateURL: state)
        #expect(library.folders.count == 2)
        let file = child.appendingPathComponent("silence.wav")
        do {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410))
            buffer.frameLength = 4410
            buffer.floatChannelData?[0].update(repeating: 0, count: 4410)
            let wav = try AVAudioFile(forWriting: file, settings: format.settings)
            try wav.write(from: buffer)
        }
        await library.rescanWatchedFolders()
        #expect(library.tracks.count == 1)
        let first = try #require(library.tracks.first)
        await library.importURLs([file])
        #expect(library.tracks.map(\.id) == [first.id])
        let local = LocalPlayer()
        defer { local.stop() }
        var finished = false
        local.onTrackFinished = { finished = true }
        _ = try local.play(url: file, volume: 0)
        local.pause()
        local.seek(to: 0)
        local.resume()
        for _ in 0..<50 where !finished { try await Task.sleep(for: .milliseconds(50)) }
        #expect(finished)
        local.stop()
        try fm.removeItem(at: file)
        await library.rescanWatchedFolders()
        #expect(library.missingTrackIDs.contains(first.id))
    }

    @Test func radioFavorites() throws {
        let key = "GlassMusicTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let station = try #require(WorldRadioService.parseStations([
            ["stationuuid":"s1", "name":"Test", "url_resolved":"https://example.org/test"]
        ]).first)
        WorldRadioService(defaults: defaults).toggleFavorite(station)
        let reloaded = WorldRadioService(defaults: defaults)
        #expect(reloaded.isFavorite(station))
        reloaded.toggleFavorite(station)
        #expect(WorldRadioService(defaults: defaults).favoriteStations.isEmpty)
    }

    @Test func countdown() async throws {
        let effects = AudioEffectsController()
        var calls = 0
        effects.onSleepTimerExpired = { calls += 1 }
        effects.startCountdown(seconds: 1)
        effects.cancelSleepTimer()
        effects.startCountdown(seconds: 1)
        try await Task.sleep(for: .milliseconds(1400))
        #expect(!effects.isSleepTimerActive && calls == 1)
    }

    @Test func autoAdvance() {
        let player = PlayerService()
        let songs = [Song(videoId: "fixture0001", title: "First"), Song(videoId: "fixture0002", title: "Second")]
        player.playQueue(songs, startingAt: 0)
        _ = player.consumePendingVideoLoad()
        player.updateFromWebView(isPlaying: true, progress: 0, duration: 2, ended: false)
        player.updateFromWebView(isPlaying: false, progress: 2, duration: 2, ended: true)
        #expect(player.currentTrack?.videoId == "fixture0002")
        #expect(player.consumePendingVideoLoad() == "fixture0002")
    }

    @Test func mixedRoomQueue() {
        let host = ListenTogetherService(username: "Test", server: "ws://localhost")
        host.roomCode = "ROOM"
        host.isHost = true
        host.connectionState = .connected
        let queue = ["fixture0001", "local://test", "applemusic://123", "radio://test"].map { Song(videoId: $0, title: "Test") }
        host.broadcastTrackChange(song: queue[0], queue: queue)
        #expect(host.syncedQueue.map(\.id) == ["fixture0001"])
        host.broadcastTrackChange(song: queue[2], queue: queue)
        #expect(host.currentSyncedTrack?.id == "fixture0001")
    }
}

@MainActor @Test func lyricsImageRendering() throws {
    let card = LyricsShareCard(song: Song(videoId: "test", title: "Preview"),
                               lines: ["Test line", "日本語", "తెలుగు"], artwork: nil, ink: .neutral)
    let renderer = ImageRenderer(content: card)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width == 1280 && image.height > 0)
    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    #expect(png?.isEmpty == false)
}

#if DEBUG
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["GLASSMUSIC_LIVE_METADATA"] == "1"))
func guestMetadata() async throws {
    let client = YTMusicClient(authService: AuthService(), session: URLSession(configuration: .ephemeral))
    let first = try await client.getHome()
    #expect(!first.sections.isEmpty)
    var token = first.continuationToken
    var seen = Set<String>()
    while let next = token, seen.count < 5 {
        try #require(seen.insert(next).inserted)
        let result = try await client.getHomeContinuation(token: next)
        #expect(!result.sections.isEmpty)
        token = result.continuationToken
    }
    #expect(first.continuationToken == nil || !seen.isEmpty)
    print("Guest Home continuation pages checked: \(seen.count)")
    let results = try await client.search(query: "jazz", params: SearchView.Filter.songs.searchParam)
    #expect(!results.songs.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["GLASSMUSIC_LIVE_METADATA"] == "1"))
func translationRoundTrip() async throws {
    let service = LyricsTranslationService()
    let result = try await service.translateLines(["Buenos días", "Gracias"], cacheKey: "fixture", targetLanguage: "en")
    #expect(result.translated.count == 2)
    #expect(result.translated.last?.lowercased().contains("thank") == true)
}
#endif

@MainActor @Test func homePageMerge() {
    let first = HomeItem.song(Song(videoId: "first", title: "One"))
    let second = HomeItem.song(Song(videoId: "second", title: "Two"))
    var sections = [HomeSection(id: "original", title: "Picks", items: [first])]
    HomeView.mergePage([HomeSection(title: "Picks", items: [first, second, second]),
                        HomeSection(title: "Picks", subtitle: "More", items: [second])], into: &sections)
    #expect(sections.count == 2)
    #expect(sections.first?.id == "original")
    #expect(sections.first?.items == [first, second])
}

@MainActor @Test func sungRangesLeaveBreaks() {
    func line(_ id: Int, _ seconds: Int, _ text: String) -> TimedLyricLine {
        TimedLyricLine(id: id, startTimeMs: seconds * 1000, text: text, words: [])
    }
    let ranges = LyricsModel.sungRanges([line(0, 10, "one two three four"), line(1, 13, "five six seven eight"), line(2, 16, ""), line(3, 60, "after the break now")])
    #expect(ranges.count == 2)
    #expect(ranges.first?.lowerBound == 10 && ranges.first?.upperBound == 16)
    #expect(ranges.last?.lowerBound == 60 && (ranges.last?.upperBound ?? 0) <= 69)
    #expect(LyricsModel.sungRanges([]).isEmpty)
}

@Test func inkKeepsTextReadable() throws {
    func luminance(_ color: Color) throws -> Double {
        let c = try #require(NSColor(color).usingColorSpace(.sRGB))
        func f(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c.redComponent) + 0.7152 * f(c.greenComponent) + 0.0722 * f(c.blueComponent)
    }
    func contrast(_ a: Color, _ b: Color) throws -> Double {
        let (x, y) = (try luminance(a), try luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    for dark in [true, false] {
        for hue in stride(from: 0.0, to: 360, by: 15) {
            for lightness in [0.2, 0.45, 0.65, 0.9] {
                for chroma in [0.004, 0.1, 0.25] {
                    let ink = Ink(hue: hue, chroma: chroma, lightness: lightness, isDark: dark)
                    #expect(try contrast(ink.text, ink.ground) >= 7, "text \(ink)")
                    #expect(try contrast(ink.dim, ink.ground) >= 4.5, "dim \(ink)")
                    #expect(try contrast(ink.spot, ink.ground) >= 4.5, "spot \(ink)")
                    #expect(try contrast(ink.onSpot, ink.spot) >= 4.5, "onSpot \(ink)")
                    #expect(try contrast(ink.onField, ink.field) >= 4.5, "onField \(ink)")
                    #expect(try contrast(ink.onFieldDim, ink.field) >= 4.5, "onFieldDim \(ink)")
                }
            }
        }
    }
}

/// Text sits straight on the backdrop, so every colour a sleeve can turn into must carry it.
@Test func backdropKeepsTextReadable() throws {
    func luminance(_ c: (Double, Double, Double)) -> Double {
        func f(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c.0) + 0.7152 * f(c.1) + 0.0722 * f(c.2)
    }
    for dark in [true, false] {
        for hue in stride(from: 0.0, to: 360, by: 30) {
            let ink = Ink(hue: hue, chroma: 0.2, lightness: 0.5, isDark: dark)
            let texts = try [ink.text, ink.dim, ink.spot].map { color -> Double in
                let c = try #require(NSColor(color).usingColorSpace(.sRGB))
                return luminance((c.redComponent, c.greenComponent, c.blueComponent))
            }
            for r in stride(from: 0.0, through: 1, by: 0.25) {
                for g in stride(from: 0.0, through: 1, by: 0.25) {
                    for b in stride(from: 0.0, through: 1, by: 0.25) {
                        let back = luminance(ArtScene.squeeze(r, g, b, dark: dark).components)
                        for text in texts {
                            #expect((max(text, back) + 0.05) / (min(text, back) + 0.05) >= 4.5, "hue \(hue) dark \(dark) on \(r) \(g) \(b)")
                        }
                    }
                }
            }
        }
    }
}

@Test func backdropKeepsTheSleevesColour() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let square = try #require(context.makeImage())
    let scene = try #require(ArtScene(square))
    for image in [scene.dark, scene.light] {
        let color = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > color.blueComponent + 0.03 && color.alphaComponent == 1)
    }
}

@MainActor @Test func statsTimelineAndCredits() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let now = Date(timeIntervalSince1970: 1_798_286_400) // 26 December 2026, noon
    func event(_ id: String, _ artist: String, daysAgo: Double) -> PlayEvent {
        PlayEvent(song: Song(videoId: id, title: id, artists: [ArtistRef(id: nil, name: artist)], duration: 60), date: now.addingTimeInterval(-daysAgo * 86400))
    }
    let log = [event("applemusic://1", "The Chainsmokers & Coldplay", daysAgo: 0), event("applemusic://2", "The Chainsmokers", daysAgo: 1),
               event("applemusic://3", "Jakes Bejoy, Ajaey Shravan & Neha", daysAgo: 1), event("yt", "Tyler, The Creator", daysAgo: 1)]
    let week = ListeningSummary(log, period: .week, now: now, calendar: calendar)
    #expect(week.timeline.count == 7 && week.timeline.map(\.count).suffix(2) == [3, 1] && !week.isMonthly)
    #expect(week.artists.map(\.id).contains("Jakes Bejoy") && week.artists.map(\.id).contains("Tyler, The Creator"))
    #expect(week.sources.map(\.source) == [.appleMusic, .youtubeMusic] && week.sources.map(\.count) == [3, 1])
    #expect(ListeningSummary(log, period: .year, now: now, calendar: calendar).timeline.count == 14)
    let long = ListeningSummary(log + [event("old", "Old", daysAgo: 100)], period: .all, now: now, calendar: calendar)
    #expect(long.isMonthly && long.timeline.count == 4 && long.timeline.map(\.count).reduce(0, +) == 5)
    let known = ListeningSummary(log, period: .week, now: now, calendar: calendar) { $0.videoId == "applemusic://1" ? "The Chainsmokers" : ArtistCredits.written($0) }
    #expect(known.artists.first?.id == "The Chainsmokers" && known.artists.first?.count == 2)
    #expect(ListeningSummary([], period: .all, now: now, calendar: calendar).timeline.map(\.count).reduce(0, +) == 0)
}

@MainActor @Test func recordClockHours() {
    #expect(RecordClock.hour(at: CGPoint(x: 100, y: 20), in: 200) == 0)
    #expect(RecordClock.hour(at: CGPoint(x: 180, y: 100), in: 200) == 6)
    #expect(RecordClock.hour(at: CGPoint(x: 100, y: 180), in: 200) == 12)
    #expect(RecordClock.hour(at: CGPoint(x: 20, y: 100), in: 200) == 18)
    #expect(RecordClock.hour(at: CGPoint(x: 100, y: 100), in: 200) == nil)
}

/// The shared picture draws with and without photos. GLASSMUSIC_CARD_OUT saves it for a look.
@MainActor @Test func statsCardRendering() throws {
    func swatch(_ hue: CGFloat) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor(hue: hue, saturation: 0.6, brightness: 0.9, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        return try #require(context.makeImage())
    }
    let names = ["Shreya Ghoshal", "The Chainsmokers", "Sonu Nigam", "Madhubanti Bagchi", "Karan Aujla"]
    let log = names.enumerated().flatMap { index, name in
        (0 ..< 6 - index).map { PlayEvent(song: Song(videoId: "\(index)", title: name, artists: [ArtistRef(id: nil, name: name)], duration: 300), date: Date().addingTimeInterval(-Double($0) * 60)) }
    }
    let stats = ListeningSummary(log, period: .all)
    let sleeves = try [0.1, 0.35, 0.6, 0.85].map { try swatch($0) }
    for (photo, art) in [(try swatch(0.05), sleeves), (nil, [])] as [(CGImage?, [CGImage])] {
        let card = StatsCard(stats: stats, caption: "2026", photo: photo, sleeves: art, ink: Ink(hue: 30, chroma: 0.15, lightness: 0.4))
        let image = try #require(ImageRenderer(content: card).cgImage)
        #expect(image.width == 1080 && image.height == 1350)
        if photo != nil, let out = ProcessInfo.processInfo.environment["GLASSMUSIC_CARD_OUT"] {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
    }
}

/// The globe has land and lights, finds the country under the pointer, and turns the short way.
@MainActor @Test func radioGlobe() throws {
    let map = GlobeMap.shared
    #expect(map.land.count > 2000 && map.lights.count > 1500)
    for code in ["US", "IN", "BR", "AU", "JP"] {
        let centre = try #require(map.centre(of: code))
        let facing = GlobeView(longitude: centre.longitude, latitude: centre.latitude)
        #expect(map.country(at: .zero, in: facing) != nil)
        // The opposite side of the world is out of sight.
        #expect(map.country(at: .zero, in: GlobeView(longitude: centre.longitude + 180, latitude: -centre.latitude)) != code)
    }
    let india = try #require(map.centre(of: "IN"))
    #expect((68 ... 90).contains(india.longitude) && (10 ... 30).contains(india.latitude))
    #expect(map.country(at: CGPoint(x: 1.2, y: 0), in: GlobeView()) == nil)
    #expect(abs(GlobeView(longitude: 170, latitude: 0).turned(to: (-170, 0)).longitude - 190) < 0.001)
    #expect(abs(GlobeView(longitude: 0, latitude: 0).turned(to: (-10, 0), laps: 1).longitude - 350) < 0.001)
    // Noon in London at the June solstice: the sun is over the Tropic of Cancer at longitude 0.
    let sun = GlobeDrawing.sun(at: Date(timeIntervalSince1970: 1_781_956_800))
    #expect(abs(sun.x) < 0.02 && sun.z > 0.9 && abs(asin(sun.y) * 180 / .pi - 23.4) < 0.5)
}

@Test func stationPrints() {
    #expect(Print.frequency(in: "Pulse 102.7 FM (The Hits)") == "102.7")
    #expect(Print.frequency(in: "BIG 92.7 FM") == "92.7")
    #expect(Print.frequency(in: "Radio 98,5") == "98.5")
    #expect(Print.frequency(in: "Radio Paradise 320k") == nil)
    #expect(Print.frequency(in: "Hits 2024.5") == nil)
    let raw: [[String: Any]] = [["stationuuid": "a", "name": "A", "url": "https://a.example/s", "favicon": "null", "clickcount": 12, "geo_lat": 1.5, "geo_long": 2.5]]
    let station = WorldRadioService.parseStations(raw).first
    #expect(station?.faviconURL == nil && station?.listeners == 12 && station?.longitude == 2.5)
}

/// Stations saved before they carried a place still load.
@Test func oldFavoriteStationsDecode() throws {
    let old = #"{"id":"a","name":"A","streamURL":"https://a.example","country":"","countryCode":"US","language":"","tags":[],"codec":"","bitrate":0,"votes":0}"#
    #expect(try JSONDecoder().decode(RadioStation.self, from: Data(old.utf8)).latitude == nil)
}

@MainActor @Test func roomCodesAndSeats() {
    #expect(CodeSlots.clean("ab-cd 12 34") == "ABCD1234")
    #expect(CodeSlots.clean("glassmusic://listen?code=wxyz9876") == "WXYZ9876")
    #expect(RoundTable.fill([.init(id: "me", name: "Me")], to: 6).filter { $0.kind == .empty }.count == 5)
    #expect(RoundTable.fill((0 ..< 9).map { .init(id: "\($0)") }, to: 6).count == 9)
    let near = RoundTable.place(0, of: 6)
    #expect(abs(near.x) < 0.001 && near.y > 0.99)
}

/// Draws a busy room and a printed station sleeve. GLASSMUSIC_ROOM_OUT saves it for a look.
@MainActor @Test func roomDrawing() throws {
    let people = ["Sai", "Priya", "Jonas", "Maximiliana", "Lee"].enumerated().map { index, name in
        RoundTable.Seat(id: name, name: name, note: index == 0 ? "Host" : index == 3 ? "Away" : nil, isAway: index == 3)
    }
    let seats = RoundTable.fill(people + [.init(id: "x", name: "Omar", note: "Wants in", kind: .asking)], to: 7)
    func station(_ name: String) -> RadioStation {
        RadioStation(id: name, name: name, streamURL: "https://a.example", homepage: nil, favicon: nil, country: "", countryCode: "US", language: "", tags: [], codec: "", bitrate: 0, votes: 0)
    }
    let view = HStack(alignment: .top, spacing: 24) {
        RoundTable(seats: seats, song: nil).frame(width: 300)
        RoundTable(seats: RoundTable.fill((0 ..< 12).map { .init(id: "\($0)", name: "Guest \($0)") }, to: 6), song: nil).frame(width: 300)
        VStack { ForEach(["Pulse 102.7 FM", "Your Classical - Relax", "MSNBC"], id: \.self) { StationSleeve(station: station($0)).frame(width: 140, height: 140) } }
    }
    .padding(30).background(Ink.neutral.ground).page(.neutral)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width > 1200)
    if let out = ProcessInfo.processInfo.environment["GLASSMUSIC_ROOM_OUT"] {
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }
}

@Test func searchHistoryAndBestMatch() {
    #expect(SearchHistory.adding("weeknd", to: ["week", "jazz"]) == ["weeknd", "jazz"])
    #expect(SearchHistory.adding("Jazz ", to: ["weeknd", "jazz"]) == ["Jazz", "weeknd"])
    #expect(SearchHistory.adding(" a ", to: ["jazz"]) == ["jazz"])
    #expect(SearchHistory.adding("new", to: (0 ..< 8).map { "term \($0)" }).count == 8)

    let artists = [Artist(id: "1", name: "The Weeknd"), Artist(id: "2", name: "Beyoncé")]
    let songs = [Song(videoId: "a", title: "Blinding Lights"), Song(videoId: "b", title: "Halo")]
    let albums = [Album(id: "x", title: "Starboy", artists: [])]
    #expect(BestMatch.find("beyonce", artists: artists, songs: songs, albums: albums) == .artist(artists[1]))
    #expect(BestMatch.find("weeknd", artists: artists, songs: songs, albums: albums) == .artist(artists[0]))
    let everywhere = [Artist(id: "applemusic://1", name: "The Weeknd"), Artist(id: "UC1", name: "the weeknd"), Artist(id: "UC2", name: "Halo"), Artist(id: "UC3", name: "Halo")]
    #expect(BestMatch.once(everywhere).map(\.id) == ["applemusic://1", "UC2", "UC3"])
    #expect(BestMatch.find("halo", artists: artists, songs: songs, albums: albums) == .song(songs[1]))
    #expect(BestMatch.find("starboy", artists: artists, songs: songs, albums: albums) == .album(albums[0]))
    #expect(BestMatch.find("the wee", artists: artists, songs: songs, albums: albums) == .artist(artists[0]))
    #expect(BestMatch.find("lights", artists: artists, songs: songs, albums: albums) == .song(songs[0]))
    let hit = Song(videoId: "c", title: "Starboy (feat. Daft Punk)")
    #expect(BestMatch.find("starboy", artists: [Artist(id: "3", name: "Starboy")], songs: [hit], albums: albums) == .song(hit))
    #expect(BestMatch.find("x", artists: [], songs: [], albums: []) == nil)
}

/// YouTube leaves the artist off songs inside an artist's own card.
@Test func artistCardSongsKeepTheirArtist() throws {
    func text(_ words: String) -> [String: Any] { ["runs": [["text": words]]] }
    func row(_ id: String, _ columns: [[String: Any]]) -> [String: Any] {
        ["musicResponsiveListItemRenderer": ["playlistItemData": ["videoId": id],
                                             "flexColumns": columns.map { ["musicResponsiveListItemFlexColumnRenderer": ["text": $0]] }]]
    }
    let card: [String: Any] = ["title": text("The Weeknd"), "subtitle": text("Artist"), "onTap": ["browseEndpoint": ["browseId": "UC123"]],
                               "contents": [row("aaaaaaaaaaa", [text("After Hours"), ["runs": [["text": "Song"], ["text": " • "], ["text": "6:02"]]]])]]
    let json: [String: Any] = ["contents": ["sectionListRenderer": ["contents": [["musicCardShelfRenderer": card]]]]]
    let found = InnerTubeParsers.parseSearch(try JSONSerialization.data(withJSONObject: json))
    #expect(found.artists.first?.name == "The Weeknd")
    #expect(found.songs.first?.title == "After Hours" && found.songs.first?.artistName == "The Weeknd")
}

/// Specks and hairline gaps don't reach the timeline.
@Test func timelineBarsAreLegible() {
    let sung: [ClosedRange<TimeInterval>] = [2 ... 6, 12 ... 13, 30 ... 60, 62 ... 90, 150 ... 200]
    #expect(PlayerTimeline.legible(sung, duration: 280, width: 280) == [30 ... 90, 150 ... 200])
    #expect(PlayerTimeline.legible(sung, duration: 0, width: 280).isEmpty)
}

@Test func songCardsKnowTheirArtist() throws {
    let card: [String: Any] = [
        "title": ["runs": [["text": "Starboy"]]], "onTap": ["watchEndpoint": ["videoId": "aaaaaaaaaaa"]],
        "subtitle": ["runs": [["text": "Song"], ["text": " • "], ["text": "The Weeknd", "navigationEndpoint": ["browseEndpoint": ["browseId": "UC123"]]], ["text": " • "], ["text": "3:51"]]],
    ]
    let json: [String: Any] = ["contents": ["sectionListRenderer": ["contents": [["musicCardShelfRenderer": card]]]]]
    let song = try #require(InnerTubeParsers.parseSearch(try JSONSerialization.data(withJSONObject: json)).songs.first)
    #expect(song.artistsDisplay == "The Weeknd" && song.duration == 231)
}

@Test func displayTypeFitsTheLongestWord() {
    #expect("Karan Aujla".displaySize(25, fitting: 200) == 25)
    #expect("Madhubanti Bagchi".displaySize(25, fitting: 70) < 17)
}
