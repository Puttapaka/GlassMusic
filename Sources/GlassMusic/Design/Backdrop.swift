import SwiftUI

/// A sleeve melted down to a few soft shapes, in a dark and a light version. Hue and layout come
/// from the artwork. Lightness is squeezed into a narrow band, so text reads on any record.
struct ArtScene: Equatable, @unchecked Sendable {
    let dark: CGImage
    let light: CGImage

    static let darkBand = 0.15 ... 0.315
    static let lightBand = 0.905 ... 0.975

    init?(_ image: CGImage) {
        guard let dark = Self.render(image, dark: true), let light = Self.render(image, dark: false) else { return nil }
        self.dark = dark
        self.light = light
    }

    static func == (a: ArtScene, b: ArtScene) -> Bool { a.dark === b.dark }

    private static func render(_ image: CGImage, dark: Bool) -> CGImage? {
        let side = 20
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let memory = context.data
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var pixels = [UInt8](UnsafeRawBufferPointer(start: memory, count: side * side * 4))
        for _ in 0 ..< 3 { Self.blur(&pixels, side) }
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = Self.squeeze(Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255, dark: dark).components
            (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]) = (UInt8(r * 255), UInt8(g * 255), UInt8(b * 255), 255)
        }
        memory.copyMemory(from: pixels, byteCount: pixels.count)
        return context.makeImage()
    }

    static func squeeze(_ r: Double, _ g: Double, _ b: Double, dark: Bool) -> OKLCH {
        var tone = OKLCH(r: r, g: g, b: b)
        let band = dark ? Self.darkBand : Self.lightBand
        tone.l = band.lowerBound + min(1, max(0, tone.l)) * (band.upperBound - band.lowerBound)
        tone.c = min(tone.c * 1.1, dark ? 0.105 : 0.042)
        return tone
    }

    private static func blur(_ pixels: inout [UInt8], _ side: Int) {
        let source = pixels
        for y in 0 ..< side {
            for x in 0 ..< side {
                for channel in 0 ..< 3 {
                    var sum = 0, count = 0
                    for dy in -1 ... 1 {
                        for dx in -1 ... 1 where (0 ..< side).contains(x + dx) && (0 ..< side).contains(y + dy) {
                            sum += Int(source[((y + dy) * side + x + dx) * 4 + channel])
                            count += 1
                        }
                    }
                    pixels[(y * side + x) * 4 + channel] = UInt8(sum / count)
                }
            }
        }
    }
}

extension EnvironmentValues {
    /// Artwork behind the glass. Record pages swap in their own.
    @Entry var scene: ArtScene?
    /// How far the floating panels reach over the page from each side.
    @Entry var shell = EdgeInsets()
    /// True inside a glass panel, where controls stay flat: glass never sits on glass.
    @Entry var isOnGlass = false
}

struct Backdrop: View {
    @Environment(\.scene) private var scene
    @Environment(\.ink) private var ink

    var body: some View {
        // An overlay, because a filling image would otherwise stretch whatever holds the backdrop.
        self.ink.ground.overlay { ZStack {
            if let scene {
                Image(decorative: self.ink.isDark ? scene.dark : scene.light, scale: 1)
                    .resizable().interpolation(.high).scaledToFill()
                    .blur(radius: 30, opaque: true)
                    .id(ObjectIdentifier(scene.dark))
                    .transition(.opacity)
            } else {
                LinearGradient(colors: [self.ink.raised, self.ink.ground], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        } }
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Glass

@MainActor
enum GlassMaterial {
    /// nil means solid.
    static func make(_ ink: Ink, tint: Double = 1) -> Glass? {
        let theme = ThemeManager.shared
        let amount = theme.glassTint * tint
        switch theme.glassStyle {
        case .solid: return nil
        case .frosted: return .regular.tint(ink.glass.opacity(0.25 + 0.6 * amount))
        // Clear glass blurs less, so it always holds enough ink to carry text.
        case .clear: return .clear.tint(ink.glass.opacity(0.52 + 0.4 * amount))
        }
    }
}

private struct PanelGlass<S: Shape>: ViewModifier {
    let shape: S
    let isOverArtwork: Bool
    @Environment(\.ink) private var ink

    func body(content: Content) -> some View {
        Group {
            if let glass = GlassMaterial.make(self.ink) {
                content.background(self.ink.ground.opacity(self.isOverArtwork ? 0.6 : 0), in: self.shape).environment(\.isOnGlass, true).glassEffect(glass, in: self.shape)
            } else {
                content.environment(\.isOnGlass, true).background(self.ink.raised, in: self.shape)
                    .overlay { self.shape.stroke(self.ink.text.opacity(0.10), lineWidth: 1) }
            }
        }
    }
}

private struct ControlGlass<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let isInteractive: Bool
    @Environment(\.ink) private var ink

    func body(content: Content) -> some View {
        if let base = GlassMaterial.make(self.ink, tint: 0.4) {
            let glass = self.tint.map { base.tint($0) } ?? base
            content.glassEffect(self.isInteractive ? glass.interactive() : glass, in: self.shape)
        } else {
            content.background(self.tint ?? self.ink.raised, in: self.shape)
        }
    }
}

extension View {
    /// A floating panel that holds text and flat controls.
    /// Sharp artwork can be any colour, so glass over it holds more ink than glass over the backdrop.
    func panelGlass(in shape: some Shape, isOverArtwork: Bool = false) -> some View { self.modifier(PanelGlass(shape: shape, isOverArtwork: isOverArtwork)) }

    /// A single control floating over the page or artwork.
    func floatingGlass(in shape: some Shape, tint: Color? = nil, interactive: Bool = true) -> some View {
        self.modifier(ControlGlass(shape: shape, tint: tint, isInteractive: interactive))
    }
}

/// A sideways scroller that runs under the glass on both sides of the page.
struct EdgeScroll<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.shell) private var shell

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            self.content
                .padding(.leading, self.shell.leading + Metrics.pageInset)
                .padding(.trailing, self.shell.trailing + Metrics.pageInset)
        }
        .scrollClipDisabled()
        // Covers end just under the edge of the glass. Any further and they shine through the
        // player's controls and come out again in the gap beside it.
        .mask {
            HStack(spacing: 0) {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.7), .init(color: .black, location: 1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: self.shell.leading)
                Color.black
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.18), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: self.shell.trailing)
            }
            .padding(.vertical, -30)
        }
        .padding(.leading, -self.shell.leading - Metrics.pageInset)
        .padding(.trailing, -self.shell.trailing - Metrics.pageInset)
    }
}

/// Tabs that may be wider than the page. They fade out at its edge instead of running under the
/// player, where stray words would show in the gap beside it.
struct TabScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { self.content }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) { self.content }.padding(.trailing, 28).padding(.vertical, 4)
            }
            .padding(.vertical, -4)
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.93), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
                    .padding(.vertical, -4)
            }
        }
    }
}
