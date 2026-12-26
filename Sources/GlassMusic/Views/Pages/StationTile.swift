import SwiftUI

/// Colours for things that come without artwork. The same name always prints the same.
enum Print {
    static func hue(_ name: String) -> Double {
        Double(name.lowercased().utf8.reduce(UInt32(7)) { $0 &* 31 &+ UInt32($1) } % 360)
    }

    static func paper(_ name: String) -> Color { OKLCH(l: 0.40, c: 0.105, h: self.hue(name)).color }
    static func ink(_ name: String) -> Color { OKLCH(l: 0.95, c: 0.03, h: self.hue(name)).color }

    /// The place on the dial, when a station has it in its name: “Pulse 102.7 FM” is 102.7.
    static func frequency(in name: String) -> String? {
        guard let match = name.firstMatch(of: /(?:^|[^\d.,])(\d{2,3})[.,](\d{1,2})(?!\d)/), let whole = Int(match.1), (87 ... 108).contains(whole) else { return nil }
        return "\(match.1).\(match.2)"
    }
}

/// A station logo with the background it needs. Tiny icons are turned down.
struct StationLogo: @unchecked Sendable {
    let image: CGImage
    /// Square and solid, so it can fill the sleeve like a cover.
    let fills: Bool
    let isLight: Bool

    init?(_ image: CGImage) {
        guard min(image.width, image.height) >= 72 else { return nil }
        let side = 24
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let memory = context.data
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = [UInt8](UnsafeRawBufferPointer(start: memory, count: side * side * 4))
        var alpha = 0.0, light = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            alpha += Double(pixels[i + 3]) / 255
            light += (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) / 255
        }
        guard alpha > 4 else { return nil }
        let shape = Double(image.width) / Double(image.height)
        self.image = image
        self.fills = alpha / Double(side * side) > 0.97 && (0.88 ... 1.14).contains(shape)
        self.isLight = light / alpha > 0.62
    }
}

/// The station's own logo as a sleeve. Without a usable one, a sleeve is printed from its name.
struct StationSleeve: View {
    let station: RadioStation
    @State private var logo: StationLogo?

    var body: some View {
        Color.clear.overlay {
            if let logo {
                if logo.fills {
                    Image(decorative: logo.image, scale: 1).resizable().interpolation(.high).scaledToFill()
                } else {
                    // Solid logos sit on the shade they were drawn for, cut-out ones on the opposite.
                    (logo.isLight ? Color(white: 0.13) : .white)
                        .overlay { Image(decorative: logo.image, scale: 1).resizable().interpolation(.high).scaledToFit().padding(16) }
                }
            } else {
                PrintedSleeve(name: self.station.name)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(.rect(cornerRadius: Metrics.sleeveRadius))
        .task(id: self.station.faviconURL) {
            guard let url = self.station.faviconURL, let image = await ImageStore.shared.image(for: url) else { return }
            let made = await Task.detached(priority: .utility) { StationLogo(image) }.value
            if !Task.isCancelled { self.logo = made }
        }
        .accessibilityHidden(true)
    }
}

/// A sleeve printed from a name: the place on the dial if it has one, or the words.
struct PrintedSleeve: View {
    let name: String

    var body: some View {
        let name = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Sized by the longest word, so none is broken across lines.
        let longest = CGFloat(name.split(separator: " ").map(\.count).max() ?? 1)
        GeometryReader { geo in
            let isSmall = geo.size.width < 60
            let dial = isSmall ? nil : Print.frequency(in: name)
            Text(dial ?? (isSmall ? String(name.prefix(1)).uppercased() : name))
                .font(.display(geo.size.width * (isSmall ? 0.62 : dial != nil ? 0.5 : min(0.27, 0.84 / (longest * 0.42))))).lineHeight(.multiple(factor: 0.95))
                .lineLimit(dial == nil ? 4 : 1).minimumScaleFactor(0.4).multilineTextAlignment(.leading)
                .foregroundStyle(Print.ink(name))
                .padding(isSmall ? 0 : geo.size.width * 0.08)
                .frame(width: geo.size.width, height: geo.size.height, alignment: isSmall ? .center : dial == nil ? .topLeading : .bottomLeading)
                .background(Print.paper(name))
        }
    }
}

struct StationTile: View {
    let station: RadioStation
    let isCurrent: Bool
    let isFavorite: Bool
    let play: () -> Void
    let favorite: () -> Void
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @State private var hovering = false

    private var detail: String {
        let styles = self.station.tags.prefix(2).joined(separator: ", ")
        return styles.isEmpty ? self.station.country : styles.prefix(1).uppercased() + styles.dropFirst()
    }

    private var help: String {
        [self.station.name, self.station.listeners.map { "\($0.formatted()) tuned in today" }, self.station.bitrate > 0 ? "\(self.station.bitrate) kbps" : nil]
            .compactMap { $0 }.joined(separator: "\n")
    }

    var body: some View {
        Button(action: self.play) {
            VStack(alignment: .leading, spacing: 8) {
                StationSleeve(station: self.station)
                    .overlay {
                        if self.isCurrent || self.hovering {
                            RoundedRectangle(cornerRadius: Metrics.sleeveRadius).strokeBorder(self.isCurrent ? self.surface.spot : .white.opacity(0.35), lineWidth: self.isCurrent ? 3 : 1)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if self.isCurrent || self.hovering {
                            Group {
                                if self.isCurrent { PlayingMark(isPlaying: self.player.isPlaying) } else { Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)) }
                            }
                            .frame(width: 38, height: 38).floatingGlass(in: .circle, interactive: false).padding(8)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(self.station.name.trimmingCharacters(in: .whitespacesAndNewlines)).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(self.isCurrent ? self.surface.spot : self.surface.text)
                    Text(self.detail).font(.system(size: 12)).foregroundStyle(self.surface.dim)
                }
                .lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if self.hovering || self.isFavorite {
                Button(self.isFavorite ? "Remove from your stations" : "Add to your stations", systemImage: self.isFavorite ? "star.fill" : "star", action: self.favorite)
                    .buttonStyle(.icon(size: 30, symbol: 12, isOn: self.isFavorite))
                    .floatingGlass(in: .circle).padding(8)
            }
        }
        .onHover { self.hovering = $0 }
        .help(self.help)
        .contextMenu {
            Button("Play", systemImage: "play.fill", action: self.play)
            Button(self.isFavorite ? "Remove from Your Stations" : "Add to Your Stations", systemImage: "star", action: self.favorite)
        }
        .accessibilityAddTraits(self.isCurrent ? .isSelected : [])
    }
}
