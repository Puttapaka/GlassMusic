import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Library › Files: music on this Mac.
struct LocalFilesView: View {
    @Binding var tab: NavigationItem
    @Environment(\.surface) private var surface
    @Environment(PlayerService.self) private var playerService
    private var library = LocalLibraryStore.shared

    @State private var isDropTargeted = false
    @State private var searchQuery = ""
    @State private var sortOption: LocalSortOption = .dateAdded
    @State private var selectedSmartPlaylistID: UUID?
    @State private var editingSmartPlaylist: SmartPlaylist?
    @State private var confirmsClear = false
    private var smartStore = SmartPlaylistStore.shared

    init(tab: Binding<NavigationItem>) { _tab = tab }

    private var selectedSmartPlaylist: SmartPlaylist? {
        self.smartStore.playlists.first { $0.id == self.selectedSmartPlaylistID }
    }

    private var playStats: [String: LocalPlayStats] {
        _ = self.playerService.playEventsVersion
        return LocalPlayStats.build(from: self.playerService.playEvents)
    }

    private func smartTracks(_ playlist: SmartPlaylist, stats: [String: LocalPlayStats]) -> [LocalTrack] {
        SmartPlaylistEvaluator.tracks(for: playlist, in: self.library.tracks, stats: stats)
    }

    enum LocalSortOption: String, CaseIterable, Identifiable {
        case dateAdded = "Date Added"
        case title = "Title"
        case artist = "Artist"
        case album = "Album"
        case format = "Format"

        var id: String { self.rawValue }
    }

    private var filteredTracks: [LocalTrack] {
        let q = self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let source = self.selectedSmartPlaylist.map { self.smartTracks($0, stats: self.playStats) } ?? self.library.tracks
        let base = q.isEmpty
            ? source
            : source.filter {
                $0.title.lowercased().contains(q)
                    || $0.artist.lowercased().contains(q)
                    || $0.album.lowercased().contains(q)
                    || ($0.streamInfo?.codecName.lowercased().contains(q) ?? false)
            }

        switch self.sortOption {
        case .dateAdded:
            return base // smart playlists keep their own rule-defined order
        case .title:
            return base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist:
            return base.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        case .album:
            return base.sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .format:
            return base.sorted { ($0.streamInfo?.codecName ?? "").localizedStandardCompare($1.streamInfo?.codecName ?? "") == .orderedAscending }
        }
    }

    var body: some View {
        Page("Library") {
            if !self.library.tracks.isEmpty {
                InkField(prompt: "Find in files", text: self.$searchQuery).frame(width: 190)
            }
            self.manageMenu
        } content: {
            VStack(alignment: .leading, spacing: 24) {
                TabScroll { TextTabs(items: NavigationItem.libraryTabs, selection: self.$tab) }
                if let error = self.library.lastError { self.errorLine(error) }
                if self.library.isScanning {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading your files…").foregroundStyle(self.surface.dim) }
                        .font(.system(size: 13))
                }
                if self.library.tracks.isEmpty {
                    if !self.library.isScanning { self.empty }
                } else {
                    self.smartTabs
                    self.listing
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: self.$isDropTargeted) { self.handleDrop(providers: $0) }
        .overlay {
            if self.isDropTargeted {
                ZStack {
                    self.surface.spot
                    Text("Drop to add").font(.display(64)).foregroundStyle(self.surface.onSpot)
                }
                .allowsHitTesting(false)
            }
        }
        .onAppear { self.library.refreshAvailability() }
        .confirmationDialog("Remove all files from the library?", isPresented: self.$confirmsClear, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) { self.library.clearAll() }
        } message: { Text("The audio files stay where they are on your Mac.") }
        .sheet(item: self.$editingSmartPlaylist) { playlist in
            SmartPlaylistEditor(
                playlist: playlist,
                isNew: !self.smartStore.playlists.contains { $0.id == playlist.id },
                previewCount: { SmartPlaylistEvaluator.tracks(for: $0, in: self.library.tracks, stats: self.playStats).count },
                onSave: { saved in
                    self.smartStore.save(saved)
                    self.selectedSmartPlaylistID = saved.id
                }
            )
        }
    }

    private var manageMenu: some View {
        Menu {
            Button("Open Files…", systemImage: "doc.badge.plus") { self.library.openFilesPanel() }
            Button("Add Folder…", systemImage: "folder.badge.plus") { self.library.addFolderPanel() }
            Button("Rescan Folders", systemImage: "arrow.clockwise") { Task { await self.library.rescanWatchedFolders() } }
                .disabled(self.library.folders.isEmpty)
            Divider()
            Button("New Smart Playlist…", systemImage: "sparkles") { self.newSmartPlaylist() }
            if !self.library.tracks.isEmpty {
                Picker("Sort By", selection: self.$sortOption) {
                    ForEach(LocalSortOption.allCases) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Button("Remove All Files…", systemImage: "trash", role: .destructive) { self.confirmsClear = true }
            }
        } label: {
            Label("Add and manage files", systemImage: "plus").labelStyle(.iconOnly).font(.system(size: 14, weight: .bold))
                .foregroundStyle(self.surface.dim).frame(width: 30, height: 30).contentShape(.circle)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Add files, folders and smart playlists")
    }

    private func newSmartPlaylist() {
        self.editingSmartPlaylist = SmartPlaylist(name: "New Smart Playlist", rules: [SmartRule(field: .artist, op: .contains)])
    }

    private func errorLine(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(self.surface.spot)
            Text(message)
            Spacer()
            Button("Dismiss") {
                self.library.lastError = nil
            }
            .buttonStyle(.quietSmall)
        }
        .font(.system(size: 13))
    }

    private var empty: some View {
        Notice(self.library.folders.isEmpty ? "Bring your own records" : "No music in those folders",
               "Drop files or folders anywhere on this page. " + (AppEdition.isAppStore ? "MP3, AAC, ALAC, FLAC, WAV and AIFF all play." : "FLAC, ALAC, WAV, MP3, AAC, Ogg, Opus and DSD all play.")) {
            Button("Add Folder…") { self.library.addFolderPanel() }.buttonStyle(.primary)
            Button("Open Files…") { self.library.openFilesPanel() }.buttonStyle(.quiet)
        }
    }

    private var smartTabs: some View {
        let stats = self.playStats
        return EdgeScroll {
            HStack(spacing: 8) {
                self.smartTab("All", count: self.library.tracks.count, id: nil)
                ForEach(self.smartStore.playlists) { playlist in
                    self.smartTab(playlist.name, count: self.smartTracks(playlist, stats: stats).count, id: playlist.id)
                        .contextMenu {
                            Button("Play") {
                                let tracks = self.smartTracks(playlist, stats: stats)
                                if let first = tracks.first { self.playerService.playLocal(track: first, inQueue: tracks) }
                            }
                            Button("Edit Rules…") { self.editingSmartPlaylist = playlist }
                            Button("Duplicate") {
                                var copy = playlist
                                copy.id = UUID()
                                copy.name += " Copy"
                                self.smartStore.save(copy)
                            }
                            Divider()
                            Button("Delete", role: .destructive) {
                                if self.selectedSmartPlaylistID == playlist.id { self.selectedSmartPlaylistID = nil }
                                self.smartStore.delete(playlist)
                            }
                        }
                }
                Button("New smart playlist", systemImage: "plus") { self.newSmartPlaylist() }.buttonStyle(.icon(size: 27, symbol: 11))
                    .help("New smart playlist: fills itself from rules")
            }
        }
    }

    private func smartTab(_ title: String, count: Int, id: UUID?) -> some View {
        let isOn = self.selectedSmartPlaylistID == id
        return Button { self.selectedSmartPlaylistID = id } label: {
            HStack(spacing: 5) { Text(title); Text(count.formatted()).monospacedDigit().opacity(0.65) }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn ? self.surface.onSpot : self.surface.text)
                .padding(.horizontal, 12).frame(height: 27)
                .background(isOn ? self.surface.spot : self.surface.hover, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private var listing: some View {
        let items = self.filteredTracks
        if items.isEmpty {
            Notice("No matches", self.searchQuery.isEmpty ? "Nothing in your files fits these rules yet." : "Nothing in this list matches “\(self.searchQuery)”.") {
                if let playlist = self.selectedSmartPlaylist, self.searchQuery.isEmpty {
                    Button("Edit Rules…") { self.editingSmartPlaylist = playlist }.buttonStyle(.quiet)
                }
            }
        } else {
            HStack(spacing: 10) {
                Button("Play", systemImage: "play.fill") { self.play(items) }.buttonStyle(.primary)
                Button("Shuffle", systemImage: "shuffle") { self.play(items.shuffled()) }.buttonStyle(.quiet)
                if let playlist = self.selectedSmartPlaylist {
                    Button("Edit Rules…") { self.editingSmartPlaylist = playlist }.buttonStyle(.quiet)
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, track in
                    let missing = self.library.missingTrackIDs.contains(track.id)
                    SongRow(song: track.toSong(), number: index + 1,
                            isCurrent: self.playerService.activeSource == .local && self.playerService.currentLocalTrack?.id == track.id,
                            trailing: missing ? "File missing" : [track.streamInfo?.displayBadge, track.formattedDuration].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "   ")) {
                        self.playerService.playLocal(track: track, inQueue: items)
                    }
                    .opacity(missing ? 0.5 : 1)
                    .contextMenu {
                        Button("Play") { self.playerService.playLocal(track: track, inQueue: items) }
                        Button("Play Next") { self.playerService.playNext(track.toSong()) }
                        Button("Add to Queue") { self.playerService.addToQueue(track.toSong()) }
                        Divider()
                        Button("Remove from Library", role: .destructive) { self.library.removeTrack(track) }
                    }
                }
            }
            .padding(.horizontal, -8)
        }
    }

    private func play(_ tracks: [LocalTrack]) {
        if let first = tracks.first { self.playerService.playLocal(track: first, inQueue: tracks) }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var foundAny = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            foundAny = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil)
                else { return }
                Task { @MainActor in
                    await self.library.importURLs([url])
                }
            }
        }
        return foundAny
    }
}
