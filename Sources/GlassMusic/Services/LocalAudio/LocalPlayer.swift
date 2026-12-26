@preconcurrency import AVFAudio
import Foundation
import os

@MainActor
final class LocalPlayer {
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onTrackFinished: (() -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitchNode = AVAudioUnitTimePitch()
    private let eqNode = AVAudioUnitEQ(numberOfBands: AudioEffectsController.bandFrequencies.count)
    private let decodeQueue = DispatchQueue(label: "com.glassmusic.localplayer.decode", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.glassmusic.app", category: "LocalPlayer")

    private var activeSession: (any AudioDecoderSession)?
    private var activeURL: URL?
    private var activeFormat: AVAudioFormat?
    private var isSecurityScopedActive = false

    private var isPlayingState = false
    private var baseTimeOffset: TimeInterval = 0
    /// Position captured on pause. AVAudioPlayerNode's sampleTime keeps counting from the
    /// last play()/stop(), not from the last pause, so adding it to an updated base offset
    /// double-counted time after every pause/resume.
    private var pausedPosition: TimeInterval?
    private var fadeTask: Task<Void, Never>?
    private var progressTimer: Task<Void, Never>?
    private var decodeGeneration: UInt64 = 0
    private var scheduledBuffersCount = 0
    private var reachedEOF = false

    private let bufferFrameCount: AVAudioFrameCount = 16384
    private let maxQueuedBuffers = 3

    init() {
        self.engine.attach(self.playerNode)
        self.engine.attach(self.timePitchNode)
        self.engine.attach(self.eqNode)
        for (idx, freq) in AudioEffectsController.bandFrequencies.enumerated() {
            let band = self.eqNode.bands[idx]
            band.filterType = .parametric
            band.frequency = freq
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
        self.applyAudioEffects()
        self.applyPlaybackRate(AudioEffectsController.shared.playbackRate)
    }

    func applyPlaybackRate(_ rate: Double) {
        self.timePitchNode.rate = Float(max(0.5, min(2.0, rate)))
    }

    func applyAudioEffects() {
        let fx = AudioEffectsController.shared
        self.eqNode.bypass = !fx.isEQEnabled && !fx.loudnessNormalizationEnabled
        let normBoost: Float = fx.loudnessNormalizationEnabled ? 2.5 : 0
        self.eqNode.globalGain = (fx.isEQEnabled ? fx.preampDB : 0) + normBoost
        for (idx, band) in self.eqNode.bands.enumerated() {
            band.gain = fx.isEQEnabled && idx < fx.bandGains.count ? fx.bandGains[idx] : 0
        }
    }

    func play(url: URL, volume: Double) throws -> AudioStreamInfo {
        self.stopInternal(clearCallbacks: false)

        if url.startAccessingSecurityScopedResource() {
            self.isSecurityScopedActive = true
            self.activeURL = url
        } else {
            self.isSecurityScopedActive = false
            self.activeURL = url
        }

        var started = false
        defer { if !started { stopInternal(clearCallbacks: false) } }
        let session = try LayeredAudioDecoder.openSession(for: url)
        self.activeSession = session
        self.baseTimeOffset = 0
        self.reachedEOF = false
        self.scheduledBuffersCount = 0
        self.decodeGeneration &+= 1
        let generation = self.decodeGeneration

        self.configureEngine(for: session.processingFormat, volume: volume)
        try self.engine.start()
        self.playerNode.play()
        self.isPlayingState = true

        self.enqueueNextBuffers(generation: generation)
        self.startProgressTimer()
        started = true
        return session.streamInfo
    }

    func pause() {
        guard self.isPlayingState else { return }
        self.pausedPosition = self.currentTime()
        self.playerNode.pause()
        self.isPlayingState = false
        self.progressTimer?.cancel()
    }

    func resume() {
        guard self.activeSession != nil, !self.isPlayingState else { return }
        if !self.engine.isRunning {
            try? self.engine.start()
        }
        self.playerNode.play()
        self.isPlayingState = true
        self.pausedPosition = nil
        self.startProgressTimer()
    }

    func stop() {
        self.stopInternal(clearCallbacks: false)
    }

    func seek(to time: TimeInterval) {
        guard let session = self.activeSession else { return }
        let clamped = max(0, min(time, session.duration))

        self.decodeGeneration &+= 1
        let generation = self.decodeGeneration

        self.playerNode.stop()
        self.scheduledBuffersCount = 0
        self.reachedEOF = false
        self.baseTimeOffset = clamped
        self.pausedPosition = nil

        self.decodeQueue.async { [weak self] in
            do {
                try session.seek(to: clamped)
            } catch {
                Task { @MainActor in
                    self?.onError?(error.localizedDescription)
                }
                return
            }

            Task { @MainActor in
                guard let self, self.decodeGeneration == generation else { return }
                if self.isPlayingState {
                    if !self.engine.isRunning {
                        try? self.engine.start()
                    }
                    self.playerNode.play()
                    self.isPlayingState = true
                }
                self.enqueueNextBuffers(generation: generation)
                self.onProgress?(clamped, session.duration)
            }
        }
    }

    func setVolume(_ volume: Double) {
        fadeTask?.cancel()
        fadeTask = nil
        self.engine.mainMixerNode.outputVolume = Float(max(0, min(1, volume)))
    }

    func currentTime() -> TimeInterval {
        guard let session = self.activeSession else { return 0 }
        guard self.isPlayingState,
              let nodeTime = self.playerNode.lastRenderTime,
              let playerTime = self.playerNode.playerTime(forNodeTime: nodeTime)
        else {
            return min(self.pausedPosition ?? self.baseTimeOffset, session.duration)
        }
        let elapsed = Double(playerTime.sampleTime) / playerTime.sampleRate
        return max(0, min(self.baseTimeOffset + elapsed, session.duration))
    }

    private func configureEngine(for format: AVAudioFormat, volume: Double) {
        if self.activeFormat != format {
            if self.engine.isRunning {
                self.engine.stop()
            }
            self.engine.disconnectNodeOutput(self.playerNode)
            self.engine.disconnectNodeOutput(self.timePitchNode)
            self.engine.disconnectNodeOutput(self.eqNode)
            self.engine.connect(self.playerNode, to: self.timePitchNode, format: format)
            self.engine.connect(self.timePitchNode, to: self.eqNode, format: format)
            self.engine.connect(self.eqNode, to: self.engine.mainMixerNode, format: format)
            self.activeFormat = format
        }
        self.applyAudioEffects()
        let targetVol = Float(max(0, min(1, volume)))
        let fade = AudioEffectsController.shared.crossfadeDuration
        if fade > 0 {
            self.engine.mainMixerNode.outputVolume = 0
            fadeTask = Task { @MainActor [weak self] in
                let steps = 12
                let stepDelay = fade / Double(steps)
                for step in 1 ... steps {
                    try? await Task.sleep(for: .seconds(stepDelay))
                    guard !Task.isCancelled, let self else { return }
                    self.engine.mainMixerNode.outputVolume = targetVol * (Float(step) / Float(steps))
                }
            }
        } else {
            self.engine.mainMixerNode.outputVolume = targetVol
        }
    }

    private func enqueueNextBuffers(generation: UInt64) {
        guard let session = self.activeSession,
              self.decodeGeneration == generation,
              !self.reachedEOF
        else { return }

        let needed = self.maxQueuedBuffers - self.scheduledBuffersCount
        guard needed > 0 else { return }

        let frameCount = self.bufferFrameCount
        for _ in 0 ..< needed {
            self.scheduledBuffersCount += 1
            self.decodeQueue.async { [weak self] in
                do {
                    let buffer = try session.readNextBuffer(frameCount: frameCount)
                    Task { @MainActor in
                        guard let self, self.decodeGeneration == generation else { return }
                        guard let buffer, buffer.frameLength > 0 else {
                            self.scheduledBuffersCount = max(0, self.scheduledBuffersCount - 1)
                            self.reachedEOF = true
                            if self.scheduledBuffersCount == 0 {
                                self.handlePlaybackCompleted(generation: generation)
                            }
                            return
                        }

                        self.playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                            Task { @MainActor in
                                guard let self, self.decodeGeneration == generation else { return }
                                self.scheduledBuffersCount = max(0, self.scheduledBuffersCount - 1)
                                if self.reachedEOF, self.scheduledBuffersCount == 0 {
                                    self.handlePlaybackCompleted(generation: generation)
                                } else {
                                    self.enqueueNextBuffers(generation: generation)
                                }
                            }
                        }
                    }
                } catch {
                    Task { @MainActor in
                        guard let self, self.decodeGeneration == generation else { return }
                        self.scheduledBuffersCount = max(0, self.scheduledBuffersCount - 1)
                        self.logger.error("Decode error: \(error.localizedDescription)")
                        self.onError?(error.localizedDescription)
                        self.stopInternal(clearCallbacks: false)
                    }
                }
            }
        }
    }

    private func handlePlaybackCompleted(generation: UInt64) {
        guard self.decodeGeneration == generation, self.isPlayingState else { return }
        self.isPlayingState = false
        self.progressTimer?.cancel()
        self.onTrackFinished?()
    }

    private func startProgressTimer() {
        self.progressTimer?.cancel()
        self.progressTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, self.isPlayingState, let session = self.activeSession else { break }
                self.onProgress?(self.currentTime(), session.duration)
            }
        }
    }

    private func stopInternal(clearCallbacks: Bool) {
        fadeTask?.cancel()
        fadeTask = nil
        self.decodeGeneration &+= 1
        self.progressTimer?.cancel()
        self.progressTimer = nil
        self.playerNode.stop()
        self.isPlayingState = false
        self.scheduledBuffersCount = 0
        self.reachedEOF = false
        self.baseTimeOffset = 0
        self.pausedPosition = nil
        self.activeSession = nil

        if self.isSecurityScopedActive, let url = self.activeURL {
            url.stopAccessingSecurityScopedResource()
        }
        self.isSecurityScopedActive = false
        self.activeURL = nil

        if clearCallbacks {
            self.onProgress = nil
            self.onTrackFinished = nil
            self.onError = nil
        }
    }
}
