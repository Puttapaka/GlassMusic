import SwiftUI

struct QueueList: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @State private var filter = ""

    private var entries: [(offset: Int, element: Song)] {
        let all = Array(self.player.queue.enumerated())
        let term = self.filter.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return all }
        return all.filter { $0.element.title.localizedCaseInsensitiveContains(term) || $0.element.artistsDisplay.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        if self.player.queue.isEmpty {
            Text(self.player.activeSource == .radio ? "Live radio has no queue." : "Songs you play or add line up here.")
                .font(.system(size: 13)).foregroundStyle(self.surface.dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.top, 10)
        } else {
            VStack(spacing: 8) {
                if self.player.queue.count > 12 { InkField(prompt: "Find in queue", text: self.$filter).padding(.top, 2) }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(self.entries, id: \.offset) { index, song in
                                self.row(index, song).id(index)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .task(id: self.player.currentIndex) {
                        proxy.scrollTo(self.player.currentIndex, anchor: .top)
                        // A list that has just appeared has no rows to scroll to yet.
                        try? await Task.sleep(for: .milliseconds(60))
                        if !Task.isCancelled { proxy.scrollTo(self.player.currentIndex, anchor: .top) }
                    }
                }
            }
            .padding(.horizontal, -8)
        }
    }

    private func row(_ index: Int, _ song: Song) -> some View {
        let last = self.player.queue.count - 1
        let current = index == self.player.currentIndex
        return SongRow(song: song, isCurrent: current, compact: true,
                       remove: current ? nil : { self.player.removeFromQueue(at: index) }) {
            self.player.playQueueEntry(at: index)
        }
        .contextMenu {
            Button("Play") { self.player.playQueueEntry(at: index) }
            Button("Move Up") { self.player.moveQueueItem(from: index, to: index - 1) }.disabled(index == 0)
            Button("Move Down") { self.player.moveQueueItem(from: index, to: index + 1) }.disabled(index == last)
            Divider()
            Button("Remove from Queue", role: .destructive) { self.player.removeFromQueue(at: index) }.disabled(current)
        }
    }
}

struct QueueMenu: View {
    @Environment(PlayerService.self) private var player
    @Environment(AuthService.self) private var auth
    @Environment(\.surface) private var surface
    @State private var naming = false
    @State private var target = MusicSource.youtubeMusic
    @State private var name = ""
    @State private var status: String?

    var body: some View {
        Menu {
            if self.player.queue.contains(where: { $0.source == .appleMusic && !$0.isAppleStation }) {
                Button("Save Apple Music Songs as Playlist…", systemImage: "text.badge.plus") { self.target = .appleMusic; self.naming = true }
            }
            if self.player.queue.contains(where: { $0.source == .youtubeMusic }) {
                Button("Save YouTube Music Songs as Playlist…", systemImage: "text.badge.plus") {
                    self.target = .youtubeMusic
                    if self.auth.isLoggedIn { self.naming = true } else { self.status = "Sign in to YouTube Music to save playlists." }
                }
            }
            Button("Clear Up Next", systemImage: "xmark") { self.player.clearUpcomingQueue() }.disabled(self.player.queue.count < 2)
        } label: {
            Label("Queue options", systemImage: "ellipsis").labelStyle(.iconOnly).font(.system(size: 13, weight: .bold))
                .foregroundStyle(self.surface.dim).frame(width: 28, height: 28).contentShape(.circle)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Queue options")
        .alert("Save queue as playlist", isPresented: self.$naming) {
            TextField("Playlist name", text: self.$name)
            Button("Save") {
                let title = self.name.trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { return }
                Task {
                    switch await self.player.saveQueueAsPlaylist(title: title, on: self.target) {
                    case let .saved(count): self.status = "Saved \(count) songs to “\(title)”."; self.name = ""
                    case let .failed(message): self.status = "Couldn't save the playlist. \(message)"
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Up Next", isPresented: Binding(get: { self.status != nil }, set: { if !$0 { self.status = nil } })) {
            Button("OK") { self.status = nil }
        } message: { Text(self.status ?? "") }
    }
}
