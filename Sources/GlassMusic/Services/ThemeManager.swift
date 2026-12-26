import AppKit
import Observation
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system = "System"
    case dark = "Dark"
    case light = "Light"

    var id: String { self.rawValue }

}

/// How the panels and controls are made.
enum GlassStyle: String, CaseIterable, Identifiable, Sendable {
    case frosted = "Frosted"
    case clear = "Clear"
    case solid = "Solid"
    var id: String { self.rawValue }
}

/// The ink used when nothing is playing, or when colour from artwork is off.
enum RestingInk: String, CaseIterable, Identifiable, Sendable {
    // Raw values are the names earlier versions saved.
    case red = "Crimson Coral"
    case blue = "Liquid Cyan"
    case violet = "Electric Indigo"
    case green = "Emerald Mint"
    case orange = "Sunset Amber"
    case black = "Black"

    var id: String { self.rawValue }

    var title: String {
        switch self {
        case .red: "Red"
        case .blue: "Blue"
        case .violet: "Violet"
        case .green: "Green"
        case .orange: "Orange"
        case .black: "Black"
        }
    }

    var ink: Ink {
        switch self {
        case .red: Ink(hue: 22, chroma: 0.19, lightness: 0.43)
        case .blue: Ink(hue: 240, chroma: 0.14, lightness: 0.40)
        case .violet: Ink(hue: 290, chroma: 0.18, lightness: 0.38)
        case .green: Ink(hue: 160, chroma: 0.12, lightness: 0.38)
        case .orange: Ink(hue: 58, chroma: 0.16, lightness: 0.78)
        case .black: .neutral
        }
    }
}

@MainActor
@Observable
final class ThemeManager {
    static let shared = ThemeManager()

    var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(self.appearance.rawValue, forKey: "glassmusic.appearance")
            self.applyAppearance()
        }
    }

    var restingInk: RestingInk {
        didSet { UserDefaults.standard.set(self.restingInk.rawValue, forKey: "glassmusic.accentTheme") }
    }

    var colourFromArtwork: Bool {
        didSet { UserDefaults.standard.set(self.colourFromArtwork, forKey: "glassmusic.ambientGlow") }
    }

    var reducedMotion: Bool {
        didSet { UserDefaults.standard.set(self.reducedMotion, forKey: "glassmusic.reducedMotion") }
    }

    var glassStyle: GlassStyle {
        didSet { UserDefaults.standard.set(self.glassStyle.rawValue, forKey: "glassmusic.glassStyle") }
    }

    /// How much of the record's colour the glass holds, 0 to 1.
    var glassTint: Double {
        didSet { UserDefaults.standard.set(self.glassTint, forKey: "glassmusic.glassTint") }
    }

    /// Which service plays a song that is on several.
    var preferredSource: MusicSource {
        didSet { UserDefaults.standard.set(self.preferredSource.rawValue, forKey: "glassmusic.preferredSource") }
    }

    /// Your own files always win; they need no connection and sound the same or better.
    var sourceOrder: [MusicSource] {
        [.files, self.preferredSource] + MusicSource.allCases.filter { $0 != .files && $0 != self.preferredSource }
    }

    var lyricsTranslationEnabled: Bool {
        didSet { UserDefaults.standard.set(self.lyricsTranslationEnabled, forKey: "glassmusic.lyrics.translationEnabled") }
    }

    var lyricsTargetLanguage: String {
        didSet { UserDefaults.standard.set(self.lyricsTargetLanguage, forKey: "glassmusic.lyrics.targetLanguage") }
    }

    var lyricsRomanizationEnabled: Bool {
        didSet { UserDefaults.standard.set(self.lyricsRomanizationEnabled, forKey: "glassmusic.lyrics.romanizationEnabled") }
    }

    var lyricsRomanizedAsMain: Bool {
        didSet { UserDefaults.standard.set(self.lyricsRomanizedAsMain, forKey: "glassmusic.lyrics.romanizedAsMain") }
    }

    /// Set on the app rather than with preferredColorScheme, which keeps a window light or dark
    /// after switching back to System.
    func applyAppearance() {
        NSApp?.appearance = switch self.appearance {
        case .system: nil
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        }
    }

    private init() {
        let savedAppearance = UserDefaults.standard.string(forKey: "glassmusic.appearance") ?? ""
        self.appearance = AppAppearance(rawValue: savedAppearance) ?? .system

        let savedAccent = UserDefaults.standard.string(forKey: "glassmusic.accentTheme") ?? ""
        self.restingInk = RestingInk(rawValue: savedAccent) ?? .red

        if UserDefaults.standard.object(forKey: "glassmusic.ambientGlow") != nil {
            self.colourFromArtwork = UserDefaults.standard.bool(forKey: "glassmusic.ambientGlow")
        } else {
            self.colourFromArtwork = true
        }

        self.reducedMotion = UserDefaults.standard.bool(forKey: "glassmusic.reducedMotion")
        let savedGlass = UserDefaults.standard.string(forKey: "glassmusic.glassStyle").flatMap(GlassStyle.init(rawValue:))
        self.glassStyle = savedGlass ?? (UserDefaults.standard.bool(forKey: "glassmusic.lowPowerGlass") ? .solid : .frosted)
        self.glassTint = UserDefaults.standard.object(forKey: "glassmusic.glassTint") as? Double ?? 0.5
        self.preferredSource = UserDefaults.standard.string(forKey: "glassmusic.preferredSource").flatMap(MusicSource.init(rawValue:)) ?? .appleMusic
        self.lyricsTranslationEnabled = UserDefaults.standard.bool(forKey: "glassmusic.lyrics.translationEnabled")
        self.lyricsTargetLanguage = UserDefaults.standard.string(forKey: "glassmusic.lyrics.targetLanguage") ?? "en"
        self.lyricsRomanizationEnabled = UserDefaults.standard.bool(forKey: "glassmusic.lyrics.romanizationEnabled")
        self.lyricsRomanizedAsMain = UserDefaults.standard.bool(forKey: "glassmusic.lyrics.romanizedAsMain")
    }
}
