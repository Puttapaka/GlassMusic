import Foundation
import Observation

enum EQPreset: String, CaseIterable, Identifiable, Sendable {
    case flat = "Flat"
    case bassBoost = "Bass Boost"
    case vocal = "Vocal"
    case rock = "Rock"
    case pop = "Pop"
    case jazz = "Jazz"
    case acoustic = "Acoustic"
    case electronic = "Electronic"
    case custom = "Custom"

    var id: String { self.rawValue }

    var gains: [Float] {
        switch self {
        case .flat: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bassBoost: [6, 5, 4, 2, 0, 0, 0, 0, 1, 1]
        case .vocal: [-2, -2, -1, 1, 4, 5, 4, 2, 0, -1]
        case .rock: [4, 3, 1, -1, -2, 0, 2, 4, 5, 5]
        case .pop: [-1, 1, 3, 4, 3, 0, -1, -1, 1, 2]
        case .jazz: [3, 2, 1, 2, -2, -2, 0, 2, 3, 4]
        case .acoustic: [4, 3, 1, 1, 2, 1, 2, 3, 3, 2]
        case .electronic: [5, 4, 2, 0, -2, 1, 0, 2, 4, 5]
        case .custom: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        }
    }
}

@MainActor
@Observable
final class AudioEffectsController {
    static let shared = AudioEffectsController()

    static let bandFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let bandLabels: [String] = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]

    var isEQEnabled: Bool {
        didSet {
            UserDefaults.standard.set(self.isEQEnabled, forKey: "glassmusic.eq.enabled")
            self.onEQChanged?()
        }
    }

    var selectedPreset: EQPreset {
        didSet {
            UserDefaults.standard.set(self.selectedPreset.rawValue, forKey: "glassmusic.eq.preset")
        }
    }

    var bandGains: [Float] {
        didSet {
            if let data = try? JSONEncoder().encode(self.bandGains) {
                UserDefaults.standard.set(data, forKey: "glassmusic.eq.gains")
            }
            self.onEQChanged?()
        }
    }

    var preampDB: Float {
        didSet {
            UserDefaults.standard.set(self.preampDB, forKey: "glassmusic.eq.preamp")
            self.onEQChanged?()
        }
    }

    var crossfadeDuration: TimeInterval {
        didSet {
            UserDefaults.standard.set(self.crossfadeDuration, forKey: "glassmusic.audio.crossfade")
        }
    }

    var loudnessNormalizationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(self.loudnessNormalizationEnabled, forKey: "glassmusic.audio.normalization")
            self.onEQChanged?()
        }
    }

    var playbackRate: Double {
        didSet {
            let clamped = max(0.5, min(2.0, self.playbackRate))
            if self.playbackRate != clamped {
                self.playbackRate = clamped
                return
            }
            UserDefaults.standard.set(self.playbackRate, forKey: "glassmusic.audio.playbackRate")
            self.onRateChanged?(self.playbackRate)
        }
    }

    var lyricsOffsetSeconds: TimeInterval {
        didSet {
            let clamped = max(-5.0, min(5.0, self.lyricsOffsetSeconds))
            if self.lyricsOffsetSeconds != clamped {
                self.lyricsOffsetSeconds = clamped
                return
            }
            UserDefaults.standard.set(self.lyricsOffsetSeconds, forKey: "glassmusic.lyrics.offset")
        }
    }

    // Sleep Timer state (zero background work when inactive)
    private(set) var sleepRemainingSeconds: Int?
    private(set) var sleepAtEndOfTrack = false
    var onSleepTimerExpired: (() -> Void)?
    var onEQChanged: (() -> Void)?
    var onRateChanged: ((Double) -> Void)?

    private var sleepTask: Task<Void, Never>?

    var isSleepTimerActive: Bool {
        self.sleepRemainingSeconds != nil || self.sleepAtEndOfTrack
    }

    var sleepDisplayString: String? {
        if self.sleepAtEndOfTrack {
            return "End of Track"
        }
        guard let secs = self.sleepRemainingSeconds else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    init() {
        self.isEQEnabled = UserDefaults.standard.bool(forKey: "glassmusic.eq.enabled")
        let presetRaw = UserDefaults.standard.string(forKey: "glassmusic.eq.preset") ?? ""
        self.selectedPreset = EQPreset(rawValue: presetRaw) ?? .flat
        if let data = UserDefaults.standard.data(forKey: "glassmusic.eq.gains"),
           let decoded = try? JSONDecoder().decode([Float].self, from: data),
           decoded.count == Self.bandFrequencies.count
        {
            self.bandGains = decoded
        } else {
            self.bandGains = EQPreset.flat.gains
        }
        self.preampDB = UserDefaults.standard.float(forKey: "glassmusic.eq.preamp")
        self.crossfadeDuration = UserDefaults.standard.double(forKey: "glassmusic.audio.crossfade")
        self.loudnessNormalizationEnabled = UserDefaults.standard.bool(forKey: "glassmusic.audio.normalization")
        let savedRate = UserDefaults.standard.double(forKey: "glassmusic.audio.playbackRate")
        self.playbackRate = savedRate > 0 ? max(0.5, min(2.0, savedRate)) : 1.0
        self.lyricsOffsetSeconds = max(-5.0, min(5.0, UserDefaults.standard.double(forKey: "glassmusic.lyrics.offset")))
    }

    func nudgeLyricsOffset(by delta: TimeInterval) {
        self.lyricsOffsetSeconds = max(-5.0, min(5.0, (self.lyricsOffsetSeconds + delta * 10.0 / 10.0)))
    }

    func applyPreset(_ preset: EQPreset) {
        self.selectedPreset = preset
        if preset != .custom {
            self.bandGains = preset.gains
        }
        if !self.isEQEnabled && preset != .flat {
            self.isEQEnabled = true
        }
    }

    func setBandGain(index: Int, gain: Float) {
        guard index >= 0, index < self.bandGains.count else { return }
        self.selectedPreset = .custom
        self.bandGains[index] = max(-12, min(12, gain))
    }

    func resetEQ() {
        self.selectedPreset = .flat
        self.bandGains = EQPreset.flat.gains
        self.preampDB = 0
    }

    // MARK: - Sleep Timer

    func startSleepTimer(minutes: Int) {
        startCountdown(seconds: max(0, min(minutes, Int.max / 60)) * 60)
    }

    func startCountdown(seconds: Int) {
        self.cancelSleepTimer()
        guard seconds > 0 else { return }
        let end = Date().addingTimeInterval(Double(seconds))
        self.sleepRemainingSeconds = seconds
        self.sleepTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let remaining = end.timeIntervalSinceNow
                if remaining <= 0 {
                    self.sleepRemainingSeconds = nil
                    self.sleepTask = nil
                    self.onSleepTimerExpired?()
                    return
                }
                self.sleepRemainingSeconds = Int(remaining.rounded(.up))
            }
        }
    }

    func startSleepAtEndOfTrack() {
        self.cancelSleepTimer()
        self.sleepAtEndOfTrack = true
    }

    func handleTrackEndedForSleepTimer() -> Bool {
        guard self.sleepAtEndOfTrack else { return false }
        self.sleepAtEndOfTrack = false
        self.onSleepTimerExpired?()
        return true
    }

    func cancelSleepTimer() {
        self.sleepTask?.cancel()
        self.sleepTask = nil
        self.sleepRemainingSeconds = nil
        self.sleepAtEndOfTrack = false
    }
}
