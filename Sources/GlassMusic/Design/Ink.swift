import AppKit
import Observation
import SwiftUI

/// One hue mixed from a record sleeve, with fixed lightness steps so text always reads.
/// Lightness and chroma are OKLCH, where equal steps look equal across hues.
struct Ink: Equatable, Sendable {
    var hue: Double
    var chroma: Double
    /// Lightness of the artwork colour itself; decides whether the bold field is deep or bright.
    var lightness: Double
    var isDark = true

    static let neutral = Ink(hue: 260, chroma: 0.004, lightness: 0.3)

    func scheme(_ scheme: ColorScheme) -> Ink {
        var copy = self
        copy.isDark = scheme == .dark
        return copy
    }

    // MARK: On the page

    var ground: Color { self.isDark ? self.tone(0.185, 0.020) : self.tone(0.965, 0.010) }
    var rail: Color { self.isDark ? self.tone(0.155, 0.020) : self.tone(0.935, 0.016) }
    var raised: Color { self.isDark ? self.tone(0.245, 0.028) : self.tone(0.925, 0.018) }
    var text: Color { self.isDark ? self.tone(0.965, 0.008) : self.tone(0.215, 0.030) }
    var dim: Color { self.isDark ? self.tone(0.735, 0.022) : self.tone(0.475, 0.030) }
    var faint: Color { self.isDark ? self.tone(0.400, 0.026) : self.tone(0.795, 0.022) }
    var spot: Color { self.isDark ? self.tone(0.745, 0.170) : self.tone(0.480, 0.150) }
    var onSpot: Color { self.isDark ? self.tone(0.200, 0.040) : self.tone(0.985, 0.006) }

    /// The record's colour as it sits in the glass.
    var glass: Color { self.isDark ? self.tone(0.25, 0.065) : self.tone(0.955, 0.030) }

    // MARK: On the bold field

    /// Yellows and greens turn to mud when they are dark, so those records print bright instead.
    private var fieldIsBright: Bool {
        guard self.chroma > 0.03 else { return !self.isDark }
        return (48 ... 135).contains(self.hue) || self.lightness > 0.70
    }

    private var fieldLightness: Double {
        if self.fieldIsBright { return min(0.84, max(0.76, self.lightness)) }
        // Orange turns brown sooner than other hues, so it stops higher.
        return min(0.455, max((26 ..< 48).contains(self.hue) ? 0.44 : 0.33, self.lightness))
    }

    var field: Color {
        if self.chroma <= 0.03 { return self.isDark ? self.tone(0.27, 0.01) : self.tone(0.88, 0.01) }
        return self.tone(self.fieldLightness, self.fieldIsBright ? 0.145 : 0.140)
    }

    var onField: Color { self.fieldIsBright ? self.tone(0.19, 0.04) : self.tone(0.975, 0.012) }
    var onFieldDim: Color { self.fieldIsBright ? self.tone(0.36, 0.05) : self.tone(0.885, 0.045) }
    var onFieldFaint: Color { self.onField.opacity(0.26) }
    /// Glass and system controls sitting on the field need the matching appearance.
    var fieldScheme: ColorScheme { self.fieldIsBright ? .light : .dark }

    private func tone(_ lightness: Double, _ maxChroma: Double) -> Color {
        OKLCH(l: lightness, c: min(self.chroma, maxChroma), h: self.hue).color
    }
}

/// Colours a shared component needs, whichever surface it is on.
struct Surface: Equatable, Sendable {
    let text: Color
    let dim: Color
    let faint: Color
    let spot: Color
    let onSpot: Color
    let hover: Color

    static func page(_ ink: Ink) -> Surface {
        Surface(text: ink.text, dim: ink.dim, faint: ink.faint, spot: ink.spot, onSpot: ink.onSpot, hover: ink.text.opacity(0.07))
    }

    static func field(_ ink: Ink) -> Surface {
        Surface(text: ink.onField, dim: ink.onFieldDim, faint: ink.onFieldFaint, spot: ink.onField, onSpot: ink.field, hover: ink.onField.opacity(0.11))
    }
}

extension EnvironmentValues {
    @Entry var ink = Ink.neutral
    @Entry var surface = Surface.page(.neutral)
}

extension View {
    /// Prints this subtree on the page in `ink`.
    func page(_ ink: Ink) -> some View {
        self.environment(\.ink, ink)
            .environment(\.surface, .page(ink))
            .foregroundStyle(ink.text)
            .tint(ink.spot)
    }

    /// Prints this subtree on the bold field of `ink`.
    func field(_ ink: Ink) -> some View {
        self.environment(\.ink, ink)
            .environment(\.surface, .field(ink))
            .environment(\.colorScheme, ink.fieldScheme)
            .foregroundStyle(ink.onField)
            .tint(ink.onField)
    }
}

// MARK: - OKLCH

struct OKLCH: Sendable {
    var l: Double
    var c: Double
    var h: Double

    init(l: Double, c: Double, h: Double) {
        self.l = l
        self.c = c
        self.h = h
    }

    init(r: Double, g: Double, b: Double) {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (lr, lg, lb) = (linear(r), linear(g), linear(b))
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        self.l = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        self.c = (a * a + bb * bb).squareRoot()
        let degrees = atan2(bb, a) * 180 / .pi
        self.h = degrees < 0 ? degrees + 360 : degrees
    }

    /// sRGB components, or nil when the colour is outside the gamut.
    private func rgb(chroma: Double) -> (Double, Double, Double)? {
        let a = chroma * cos(self.h * .pi / 180), b = chroma * sin(self.h * .pi / 180)
        let l = pow(self.l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(self.l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(self.l - 0.0894841775 * a - 1.2914855480 * b, 3)
        let linear = (
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
        let range = -0.0005 ... 1.0005
        guard range.contains(linear.0), range.contains(linear.1), range.contains(linear.2) else { return nil }
        func gamma(_ v: Double) -> Double {
            let v = min(1, max(0, v))
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return (gamma(linear.0), gamma(linear.1), gamma(linear.2))
    }

    var color: Color {
        let (r, g, b) = self.components
        return Color(.sRGB, red: r, green: g, blue: b)
    }

    var components: (Double, Double, Double) {
        // Keep hue and lightness, give up chroma until the screen can show it.
        var chroma = self.c
        while chroma > 0.002 {
            if let rgb = self.rgb(chroma: chroma) { return rgb }
            chroma *= 0.94
        }
        return self.rgb(chroma: 0) ?? (self.l, self.l, self.l)
    }
}

// MARK: - Mixing ink from artwork

extension Ink {
    /// Finds the hue that carries the sleeve. Weighting by chroma squared lets a red dress win over
    /// a wall of skin tone and grey. Returns a neutral ink for black and white sleeves.
    static func mix(from image: CGImage) -> Ink? {
        let side = 40
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let memory = context.data
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = [UInt8](UnsafeRawBufferPointer(start: memory, count: side * side * 4))

        let samples = stride(from: 0, to: pixels.count, by: 4).compactMap { i -> OKLCH? in
            guard pixels[i + 3] > 200 else { return nil }
            return OKLCH(r: Double(pixels[i]) / 255, g: Double(pixels[i + 1]) / 255, b: Double(pixels[i + 2]) / 255)
        }
        guard !samples.isEmpty else { return nil }

        let bins = 24
        var weights = [Double](repeating: 0, count: bins)
        for s in samples where s.l > 0.12 && s.l < 0.97 {
            weights[Int(s.h / 360 * Double(bins)) % bins] += s.c * s.c
        }
        let smoothed = weights.indices.map { i in
            weights[i] + 0.5 * (weights[(i + 1) % bins] + weights[(i + bins - 1) % bins])
        }
        let meanLightness = samples.map(\.l).reduce(0, +) / Double(samples.count)
        guard let peak = smoothed.indices.max(by: { smoothed[$0] < smoothed[$1] }),
              smoothed[peak] / Double(samples.count) > 0.00045
        else { return Ink(hue: 260, chroma: 0.004, lightness: meanLightness) }

        let centre = (Double(peak) + 0.5) / Double(bins) * 360
        var x = 0.0, y = 0.0, chroma = 0.0, lightness = 0.0, total = 0.0
        for s in samples where s.l > 0.12 && s.l < 0.97 {
            let distance = abs((s.h - centre + 540).truncatingRemainder(dividingBy: 360) - 180)
            guard distance < 24 else { continue }
            let w = s.c * s.c
            x += cos(s.h * .pi / 180) * w
            y += sin(s.h * .pi / 180) * w
            chroma += s.c * w
            lightness += s.l * w
            total += w
        }
        guard total > 0 else { return nil }
        let hue = (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return Ink(hue: hue, chroma: max(0.07, chroma / total), lightness: lightness / total)
    }
}

/// Holds the ink of the current record, and mixes ink for any other sleeve on request.
@MainActor
@Observable
final class InkStore {
    static let shared = InkStore()

    private(set) var record: Ink?
    private(set) var scene: ArtScene?
    @ObservationIgnored private var cache: [URL: Ink] = [:]
    @ObservationIgnored private var scenes: [URL: ArtScene] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    private let theme = ThemeManager.shared

    private init() {}

    /// Ink for the interface right now.
    func current(_ scheme: ColorScheme) -> Ink {
        (self.theme.colourFromArtwork ? self.record : nil)?.scheme(scheme) ?? self.theme.restingInk.ink.scheme(scheme)
    }

    /// The current artwork as a backdrop, unless colour from artwork is off.
    var backdrop: ArtScene? { self.theme.colourFromArtwork ? self.scene : nil }

    func follow(url: URL?, data: Data?) {
        self.task?.cancel()
        self.task = Task {
            let mixed: Ink?, scene: ArtScene?
            if let data {
                (mixed, scene) = await Self.mix(data)
            } else {
                mixed = await self.ink(for: url)
                scene = await self.scene(for: url)
            }
            guard !Task.isCancelled else { return }
            withAnimation(self.theme.reducedMotion ? nil : .easeInOut(duration: 0.7)) {
                self.record = mixed
                self.scene = scene
            }
        }
    }

    func scene(for url: URL?) async -> ArtScene? {
        guard let url else { return nil }
        if let hit = self.scenes[url] { return hit }
        guard let image = await ImageStore.shared.image(for: url) else { return nil }
        let made = await Task.detached(priority: .utility) { ArtScene(image) }.value
        if self.scenes.count > 60 { self.scenes.removeAll() }
        self.scenes[url] = made
        return made
    }

    func ink(for url: URL?) async -> Ink? {
        guard let url else { return nil }
        if let hit = self.cache[url] { return hit }
        guard let image = await ImageStore.shared.image(for: url) else { return nil }
        let mixed = await Task.detached(priority: .utility) { Ink.mix(from: image) }.value
        if let mixed { self.cache[url] = mixed }
        return mixed
    }

    private nonisolated static func mix(_ data: Data) async -> (Ink?, ArtScene?) {
        guard let image = ImageStore.downsample(data) else { return (nil, nil) }
        return (Ink.mix(from: image), ArtScene(image))
    }
}
