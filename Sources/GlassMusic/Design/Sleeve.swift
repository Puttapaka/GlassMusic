import AppKit
import ImageIO
import SwiftUI

/// Loads, downsizes and caches artwork, so covers appear at once when you scroll back to them.
@MainActor
final class ImageStore {
    static let shared = ImageStore()

    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private let cache = NSCache<NSURL, Box>()
    private var loading: [URL: Task<CGImage?, Never>] = [:]

    private init() { self.cache.countLimit = 400 }

    func cached(_ url: URL?) -> CGImage? {
        guard let url else { return nil }
        return self.cache.object(forKey: url as NSURL)?.image
    }

    func image(for url: URL) async -> CGImage? {
        if let hit = self.cached(url) { return hit }
        if let task = self.loading[url] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return Self.downsample(data)
        }
        self.loading[url] = task
        let image = await task.value
        self.loading[url] = nil
        if let image { self.cache.setObject(Box(image), forKey: url as NSURL) }
        return image
    }

    nonisolated static func downsample(_ data: Data, to side: Int = 1200) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }
}

/// Artwork that fills whatever frame it is given. Square corners by default: sleeves are square.
struct Sleeve: View {
    let url: URL?
    var data: Data?
    var radius: CGFloat = Metrics.sleeveRadius
    /// Printed on the sleeve when there is no artwork. Stations use their name.
    var name: String?
    /// A smaller version that may be here already, shown until the real one arrives.
    var preview: URL?

    @State private var image: CGImage?
    @Environment(\.surface) private var surface

    init(url: URL?, data: Data? = nil, radius: CGFloat = Metrics.sleeveRadius, name: String? = nil, preview: URL? = nil) {
        self.preview = preview
        self.name = name
        self.url = url
        self.data = data
        self.radius = radius
        _image = State(initialValue: ImageStore.shared.cached(url))
    }

    /// Local tracks keep their artwork in the library instead of behind a URL.
    @MainActor
    init(song: Song, large: Bool = false, radius: CGFloat = Metrics.sleeveRadius) {
        let track = song.videoId.hasPrefix("local://")
            ? LocalLibraryStore.shared.tracks.first { $0.stableVideoId == song.videoId } : nil
        self.init(
            url: large ? song.highResThumbnailURL ?? song.thumbnailURL : song.thumbnailURL,
            data: track.flatMap { LocalLibraryStore.shared.artworkData(for: $0) },
            radius: radius,
            name: song.source == .radio ? song.title : nil
        )
    }

    private struct Source: Hashable { let url: URL?; let data: Int? }

    var body: some View {
        Color.clear
            .overlay {
                if let image = self.image ?? ImageStore.shared.cached(self.preview) {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                } else if let name {
                    PrintedSleeve(name: name)
                } else {
                    BlankSleeve()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: self.radius, style: .continuous))
            .task(id: Source(url: self.url, data: self.data?.count)) {
                if let data {
                    self.image = await Task.detached { ImageStore.downsample(data) }.value
                } else if let url {
                    if let hit = ImageStore.shared.cached(url) { self.image = hit; return }
                    self.image = nil
                    let loaded = await ImageStore.shared.image(for: url)
                    if !Task.isCancelled { withAnimation(.easeOut(duration: 0.18)) { self.image = loaded } }
                } else {
                    self.image = nil
                }
            }
            .accessibilityHidden(true)
    }
}

/// An unprinted sleeve with the record showing through its centre hole.
struct BlankSleeve: View {
    @Environment(\.surface) private var surface

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                Rectangle().fill(self.surface.text.opacity(0.10))
                Circle().fill(self.surface.text.opacity(0.12)).frame(width: side * 0.36)
                Circle().fill(self.surface.text.opacity(0.30)).frame(width: side * 0.05)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Initial until a photo arrives. Round, because it is a person and not a record.
struct Portrait: View {
    let name: String
    let url: URL?
    @Environment(\.surface) private var surface

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Circle().fill(self.surface.text.opacity(0.10))
                Text(String(self.name.prefix(1)).uppercased())
                    .font(.display(geo.size.width * 0.55))
                    .foregroundStyle(self.surface.dim)
                if let url { Sleeve(url: url, radius: 0).id(url) }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
