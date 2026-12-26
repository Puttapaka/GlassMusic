import SwiftUI

struct SaveToPlaylistSheet: View {
    let song: Song
    let client: YTMusicClient

    @Environment(AuthService.self) private var authService
    @Environment(\.dismiss) private var dismiss

    @State private var playlists: [Playlist] = []
    @State private var isLoading = false
    @State private var addedPlaylistIds: Set<String> = []
    @State private var newPlaylistTitle = ""
    @State private var isCreatingPlaylist = false
    @State private var statusMessage: String?

    var body: some View {
        SheetFrame("Save to playlist") {
            Button("Done") { self.dismiss() }.buttonStyle(.quietSmall).keyboardShortcut(.cancelAction)
        } content: {
            HStack(spacing: 12) {
                Sleeve(song: self.song).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(self.song.title).fontWeight(.semibold)
                    Text(self.song.artistsDisplay).opacity(0.7)
                }
                .lineLimit(1)
            }
            if !self.authService.isLoggedIn {
                Text("Sign in to YouTube Music from the account menu to save songs to your playlists.").fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    InkField(prompt: "New playlist name", text: self.$newPlaylistTitle, icon: nil).onSubmit { Task { await self.createAndAdd() } }
                    Button("Create") { Task { await self.createAndAdd() } }.buttonStyle(.quietSmall)
                        .disabled(self.newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || self.isCreatingPlaylist)
                }
                if let statusMessage { Text(statusMessage).fontWeight(.medium) }
                if self.isLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 160)
                } else if self.playlists.isEmpty {
                    Text("You don't have any playlists yet. Name one above to start.").opacity(0.7)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) { ForEach(self.playlists) { self.row($0) } }
                    }
                    .frame(maxHeight: 300).padding(.horizontal, -8)
                }
            }
        }
        .task { if self.authService.isLoggedIn { await self.loadPlaylists() } }
    }

    private func row(_ playlist: Playlist) -> some View {
        let isAdded = self.addedPlaylistIds.contains(playlist.id)
        return Button { Task { await self.add(to: playlist) } } label: {
            HStack(spacing: 12) {
                Sleeve(url: playlist.thumbnailURL).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.title).fontWeight(.semibold)
                    if let subtitle = playlist.subtitle, !subtitle.isEmpty { Text(subtitle).font(.system(size: 12)).opacity(0.7) }
                }
                .lineLimit(1)
                Spacer()
                Image(systemName: isAdded ? "checkmark" : "plus").font(.system(size: 13, weight: .bold)).contentTransition(.symbolEffect(.replace))
                    .accessibilityLabel(isAdded ? "Added" : "Add")
            }
            .padding(8).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(isAdded)
    }

    private func loadPlaylists() async {
        self.isLoading = true
        defer { self.isLoading = false }
        self.playlists = (try? await self.client.getLibraryPlaylists()) ?? []
    }

    private func add(to playlist: Playlist) async {
        do {
            try await self.client.addSongToPlaylist(videoId: self.song.videoId, playlistId: playlist.id)
            _ = withAnimation(.spring(duration: 0.25)) {
                self.addedPlaylistIds.insert(playlist.id)
            }
            self.statusMessage = "Added to “\(playlist.title)”."
        } catch {
            self.statusMessage = error.localizedDescription
        }
    }

    private func createAndAdd() async {
        let trimmed = self.newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        self.isCreatingPlaylist = true
        defer { self.isCreatingPlaylist = false }

        do {
            try await self.client.createPlaylist(title: trimmed, videoIds: [self.song.videoId])
            self.newPlaylistTitle = ""
            self.statusMessage = "Created “\(trimmed)” with this song in it."
            await self.loadPlaylists()
        } catch {
            self.statusMessage = error.localizedDescription
        }
    }
}
