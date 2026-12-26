import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class LocalLibraryStore {
    static let shared = LocalLibraryStore()

    private(set) var tracks: [LocalTrack] = []
    private(set) var folders: [LocalFolderBookmark] = []
    private(set) var missingTrackIDs: Set<UUID> = []
    private(set) var isScanning = false
    var lastError: String?

    private struct PersistedState: Codable {
        let tracks: [LocalTrack]
        let folders: [LocalFolderBookmark]
    }

    nonisolated static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("GlassMusic", isDirectory: true)
            .appendingPathComponent("local_library.json")
    }

    nonisolated private static var artworkCacheDir: URL {
        Self.storeURL.deletingLastPathComponent().appendingPathComponent("ArtworkCache", isDirectory: true)
    }

    private let memoryArtworkCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 120
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    #if APP_STORE
    // AVFoundation-only formats (no FFmpeg in the App Store edition).
    nonisolated private static let supportedExtensions: Set<String> = [
        "mp3", "aac", "m4a", "mp4", "alac", "flac", "wav", "wave",
        "aif", "aiff", "aifc", "caf", "ac3", "eac3",
    ]
    #else
    nonisolated private static let supportedExtensions: Set<String> = [
        "mp3", "aac", "m4a", "mp4", "alac", "flac", "wav", "wave",
        "aif", "aiff", "aifc", "wma", "ape", "ogg", "oga", "opus",
        "wv", "mpc", "mpp", "mp+", "tta", "dsf", "dff", "dsdiff",
        "ac3", "eac3", "dts", "caf", "mka",
    ]
    #endif

    private let stateURL: URL

    init(stateURL: URL = LocalLibraryStore.storeURL) {
        self.stateURL = stateURL
        self.loadPersistedState()
    }

    // MARK: - Open Panels

    func openFilesPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Audio Files"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .data]

        if panel.runModal() == .OK {
            Task { await self.importURLs(panel.urls) }
        }
    }

    func addFolderPanel() {
        let panel = NSOpenPanel()
        panel.title = "Add Music Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        if panel.runModal() == .OK {
            Task { await self.importURLs(panel.urls) }
        }
    }

    // MARK: - Import & Recursive Scanning

    func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        self.isScanning = true
        self.lastError = nil
        defer { self.isScanning = false }

        let originalFolderCount = folders.count
        var newTracks: [LocalTrack] = []
        var failedFiles: [String] = []

        for url in urls {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess { url.stopAccessingSecurityScopedResource() }
            }

            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                failedFiles.append(url.lastPathComponent)
                continue
            }

            if isDir.boolValue {
                self.saveFolderBookmark(for: url)
                let scanned = await self.scanFolder(url)
                newTracks.append(contentsOf: scanned)
            } else {
                if let track = await self.probeTrack(at: url) {
                    newTracks.append(track)
                } else {
                    failedFiles.append(url.lastPathComponent)
                }
            }
        }

        if !newTracks.isEmpty {
            var indexByPath: [String: Int] = [:]
            for (idx, existing) in self.tracks.enumerated() {
                indexByPath[existing.fileURL.standardizedFileURL.path] = idx
            }
            for track in newTracks {
                let path = track.fileURL.standardizedFileURL.path
                if let existingIdx = indexByPath[path] {
                    // Refresh bookmark & metadata when the user re-opens an already-listed track.
                    var updated = track
                    updated = LocalTrack(
                        id: self.tracks[existingIdx].id,
                        fileURL: track.fileURL,
                        bookmarkData: track.bookmarkData ?? self.tracks[existingIdx].bookmarkData,
                        title: track.title,
                        artist: track.artist,
                        album: track.album,
                        duration: track.duration,
                        artworkData: track.artworkData ?? self.tracks[existingIdx].artworkData,
                        streamInfo: track.streamInfo ?? self.tracks[existingIdx].streamInfo,
                        dateAdded: self.tracks[existingIdx].dateAdded
                    )
                    self.tracks[existingIdx] = updated
                    self.missingTrackIDs.remove(updated.id)
                } else {
                    indexByPath[path] = self.tracks.count
                    self.tracks.append(track)
                    self.missingTrackIDs.remove(track.id)
                }
            }
        }
        if folders.count != originalFolderCount || !newTracks.isEmpty {
            self.persistState()
        }

        if !failedFiles.isEmpty {
            self.lastError = "Could not open: \(failedFiles.joined(separator: ", "))"
        }
    }

    enum URLResolutionResult {
        case accessible(URL)
        case permissionDenied(URL)
        case missing
    }

    func resolveURLWithStatus(for track: LocalTrack) -> URLResolutionResult {
        if let bookmarkData = track.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let didStart = resolved.startAccessingSecurityScopedResource()
                let readable = FileManager.default.isReadableFile(atPath: resolved.path)
                if didStart { resolved.stopAccessingSecurityScopedResource() }
                if readable {
                    self.missingTrackIDs.remove(track.id)
                    return .accessible(resolved)
                }
            }
        }

        if FileManager.default.isReadableFile(atPath: track.fileURL.path) {
            self.missingTrackIDs.remove(track.id)
            return .accessible(track.fileURL)
        }

        if FileManager.default.fileExists(atPath: track.fileURL.path) {
            self.missingTrackIDs.remove(track.id)
            return .permissionDenied(track.fileURL)
        }

        self.missingTrackIDs.insert(track.id)
        return .missing
    }

    func resolveAccessibleURL(for track: LocalTrack) -> URL? {
        switch self.resolveURLWithStatus(for: track) {
        case let .accessible(url):
            url
        case .permissionDenied, .missing:
            nil
        }
    }

    func refreshAvailability() {
        var missing = Set<UUID>()
        for track in self.tracks {
            if !FileManager.default.fileExists(atPath: track.fileURL.path) {
                missing.insert(track.id)
            }
        }
        self.missingTrackIDs = missing
    }

    func removeTrack(_ track: LocalTrack) {
        self.tracks.removeAll { $0.id == track.id }
        self.missingTrackIDs.remove(track.id)
        self.persistState()
    }

    func clearAll() {
        self.tracks.removeAll()
        self.folders.removeAll()
        self.missingTrackIDs.removeAll()
        self.persistState()
    }

    func rescanWatchedFolders() async {
        guard !self.folders.isEmpty, !self.isScanning else { return }
        self.isScanning = true
        defer { self.isScanning = false }

        var existingPaths = Set(self.tracks.map { $0.fileURL.standardizedFileURL.path })
        var addedTracks: [LocalTrack] = []

        for folder in self.folders {
            var isStale = false
            guard let resolved = try? URL(
                resolvingBookmarkData: folder.bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else { continue }

            let didAccess = resolved.startAccessingSecurityScopedResource()
            defer { if didAccess { resolved.stopAccessingSecurityScopedResource() } }

            let fileURLs: [URL] = await Task.detached(priority: .utility) {
                Self.enumerateAudioFiles(in: resolved)
            }.value

            for fileURL in fileURLs where existingPaths.insert(fileURL.standardizedFileURL.path).inserted {
                if let track = await self.probeTrack(at: fileURL) {
                    addedTracks.append(track)
                }
            }
        }

        self.refreshAvailability()
        if !addedTracks.isEmpty {
            self.tracks.append(contentsOf: addedTracks)
            self.persistState()
        }
    }

    // MARK: - Helpers

    private func scanFolder(_ folderURL: URL) async -> [LocalTrack] {
        let fileURLs: [URL] = await Task.detached(priority: .utility) {
            Self.enumerateAudioFiles(in: folderURL)
        }.value

        var tracks: [LocalTrack] = []
        for fileURL in fileURLs {
            if let track = await self.probeTrack(at: fileURL) {
                tracks.append(track)
            }
        }
        return tracks
    }

    nonisolated private static func enumerateAudioFiles(in folderURL: URL) -> [URL] {
        var collected: [URL] = []
        if let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let ext = fileURL.pathExtension.lowercased()
                if Self.supportedExtensions.contains(ext) {
                    collected.append(fileURL)
                } else if ext.isEmpty {
                    let detected = AudioFormatDetector.detect(url: fileURL)
                    if detected != .unknown {
                        collected.append(fileURL)
                    }
                }
            }
        }
        return collected.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func probeTrack(at url: URL) async -> LocalTrack? {
        let bookmark = try? url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        let metadata = try? await LayeredAudioDecoder.probeMetadata(for: url)

        guard let metadata else { return nil }
        let trackID = UUID()
        if let rawArt = metadata.artworkData {
            Self.saveCompressedThumbnail(rawArt, for: trackID)
        }
        return LocalTrack(
            id: trackID,
            fileURL: url,
            bookmarkData: bookmark,
            title: metadata.title,
            artist: metadata.artist,
            album: metadata.album,
            duration: metadata.duration,
            artworkData: nil,
            streamInfo: metadata.streamInfo
        )
    }

    func artworkData(for track: LocalTrack) -> Data? {
        if let inline = track.artworkData {
            return inline
        }
        let key = track.id.uuidString as NSString
        if let cached = self.memoryArtworkCache.object(forKey: key) {
            return cached as Data
        }
        let fileURL = Self.artworkCacheDir.appendingPathComponent("\(track.id.uuidString).jpg")
        if let data = try? Data(contentsOf: fileURL) {
            self.memoryArtworkCache.setObject(data as NSData, forKey: key, cost: data.count)
            return data
        }
        return nil
    }

    nonisolated private static func saveCompressedThumbnail(_ rawData: Data, for trackID: UUID) {
        let dir = Self.artworkCacheDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(trackID.uuidString).jpg")

        if let image = NSImage(data: rawData) {
            let maxSide: CGFloat = 256
            let origSize = image.size
            let scale = min(1.0, maxSide / max(origSize.width, origSize.height, 1))
            let targetSize = NSSize(width: max(1, (origSize.width * scale).rounded()), height: max(1, (origSize.height * scale).rounded()))
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(targetSize.width),
                pixelsHigh: Int(targetSize.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
            if let rep {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
                NSGraphicsContext.restoreGraphicsState()
                if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78]) {
                    try? jpeg.write(to: dest, options: .atomic)
                    return
                }
            }
        }
        try? rawData.write(to: dest, options: .atomic)
    }

    private func saveFolderBookmark(for url: URL) {
        guard let data = try? url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }

        if !self.folders.contains(where: { $0.lastPath == url.path }) {
            self.folders.append(LocalFolderBookmark(
                name: url.lastPathComponent,
                bookmarkData: data,
                lastPath: url.path
            ))
        }
    }

    private func loadPersistedState() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data)
        else { return }

        self.tracks = state.tracks.map { track in
            if let inline = track.artworkData {
                Self.saveCompressedThumbnail(inline, for: track.id)
                var migrated = track
                migrated.artworkData = nil
                return migrated
            }
            return track
        }
        self.folders = state.folders
        if state.tracks.contains(where: { $0.artworkData != nil }) {
            self.persistState()
        }

        for folder in self.folders {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: folder.bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                _ = resolved.startAccessingSecurityScopedResource()
            }
        }
        self.refreshAvailability()
    }

    private func persistState() {
        let url = stateURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let state = PersistedState(tracks: self.tracks, folders: self.folders)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
