import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A shareable image of a few lyric lines, printed in the song's ink.
struct LyricsShareCard: View {
    let song: Song
    let lines: [String]
    let artwork: NSImage?
    let ink: Ink

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(self.lines.enumerated()), id: \.offset) { _, line in Text(line).font(.system(size: 34, weight: .bold)) }
            }
            HStack(spacing: 14) {
                if let artwork {
                    Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill).frame(width: 72, height: 72).clipShape(.rect(cornerRadius: 3))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(self.song.title).font(.display(26))
                    Text(self.song.artistsDisplay).font(.system(size: 15)).foregroundStyle(self.ink.onFieldDim)
                }
                Spacer()
                Text("GlassMusic").font(.system(size: 12, weight: .semibold)).foregroundStyle(self.ink.onFieldDim).frame(maxHeight: 72, alignment: .bottom)
            }
        }
        .foregroundStyle(self.ink.onField)
        .padding(40)
        .frame(width: 640, alignment: .leading)
        .background(self.ink.field)
    }

    /// Renders the card, copies it to the clipboard, and offers to save it as PNG.
    @MainActor
    static func export(song: Song, lines: [String], artworkData: Data?, ink: Ink) async -> String {
        var artwork = artworkData.flatMap(NSImage.init(data:))
        if artwork == nil, let url = song.thumbnailURL,
           let (data, _) = try? await URLSession.shared.data(from: url)
        {
            artwork = NSImage(data: data)
        }
        let renderer = ImageRenderer(content: LyricsShareCard(song: song, lines: lines, artwork: artwork, ink: ink))
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return "Couldn't render the lyrics card." }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(song.title) – Lyrics.png"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try png.write(to: url)
                return "Saved and copied to clipboard."
            } catch {
                return "Copied to clipboard (save failed: \(error.localizedDescription))."
            }
        }
        return "Lyrics card copied to clipboard."
    }
}
