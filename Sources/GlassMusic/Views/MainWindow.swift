import SwiftUI

struct MainWindow: View {
    let client: YTMusicClient
    @Environment(AuthService.self) private var auth
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme
    private let connectivity = ConnectivityMonitor.shared
    private let inkStore = InkStore.shared
    private let theme = ThemeManager.shared
    private let motion = MotionPreference()

    @State private var selection = NavigationItem.defaultItem
    @State private var path: [RouteDestination] = []
    @State private var lyrics = LyricsModel()
    @State private var showLogin = false
    @State private var query = ""
    @State private var filter: SearchView.Filter = .all
    @State private var source: MusicSource?
    @AppStorage("glassmusic.listenLayout") private var opensFullPlayer = false
    @AppStorage("glassmusic.playerPanel") private var panel = PlayerPanel.queue
    @Namespace private var sleeve

    var body: some View {
        let ink = self.inkStore.current(self.colorScheme)
        let full = self.player.isExpandedPlayerPresented && self.player.currentTrack != nil
        ZStack {
            GeometryReader { geo in
                let column = min(Metrics.columnWidth, geo.size.width * 0.31)
                let shell = EdgeInsets(top: 0, leading: Metrics.railWidth + Metrics.gap, bottom: 0, trailing: column + Metrics.gap)
                ZStack {
                    // The page fills the window, so covers slide under the glass on both sides.
                    self.browser.environment(\.shell, shell)
                        .environment(\.pageWidth, Metrics.pageWidth(in: geo.size.width, shell)).frame(width: geo.size.width, height: geo.size.height)
                    HStack(spacing: 0) {
                        Rail(selection: self.$selection, reselect: { self.path = [] }, signIn: { self.showLogin = true })
                            .frame(width: Metrics.railWidth)
                        Spacer(minLength: 0)
                        PlayerColumn(client: self.client, lyrics: self.lyrics, panel: self.$panel, namespace: self.sleeve)
                            .frame(width: column)
                    }
                    .overlay(alignment: .bottom) {
                        self.status.padding(.horizontal, 16)
                            .padding(.leading, Metrics.railWidth).padding(.trailing, column)
                    }
                    .padding(Metrics.gap)
                }
            }
            .accessibilityHidden(full)
            .allowsHitTesting(!full)
            if full {
                FullPlayer(client: self.client, lyrics: self.lyrics, panel: self.$panel, namespace: self.sleeve) {
                    self.player.isExpandedPlayerPresented = false
                }
                // Covers the page at once. Fading two full windows through each other only looks muddled.
                .transition(.identity)
                .zIndex(1)
            }
            if AppEdition.includesYouTube {
                PlayerWebView(playerService: self.player)
                    .frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .animation(self.motion.animation(.spring(response: 0.42, dampingFraction: 0.88)), value: full)
        .page(ink)
        .environment(\.scene, self.inkStore.backdrop)
        .environment(\.media, self.media)
        .ignoresSafeArea()
        .background(ink.ground.ignoresSafeArea())
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .sheet(isPresented: self.$showLogin) { LoginSheetView().environment(self.auth) }
        .onChange(of: self.selection) { _, _ in self.path = [] }
        .onChange(of: self.player.isLyricsPresented) { _, asked in
            guard asked else { return }
            self.panel = .lyrics
            self.player.isLyricsPresented = false
        }
        .onChange(of: full) { _, value in self.opensFullPlayer = value }
        .onChange(of: self.auth.isLoggedIn) { _, loggedIn in
            if loggedIn { self.connectivity.authExpired = false }
            YTWebSessionBridge.shared.reset()
        }
        .onAppear {
            self.theme.applyAppearance()
            if self.opensFullPlayer { self.player.isExpandedPlayerPresented = true }
        }
        .task {
            self.player.configure(client: self.client)
            NowPlayingController.shared.configure(playerService: self.player)
            WidgetStateBridge.shared.configure(playerService: self.player)
            NotchIslandController.shared.configure(playerService: self.player)
            HotkeyController.shared.configure(playerService: self.player)
            AppleMusicPlayback.shared.configure(playerService: self.player)
            if AppEdition.includesYouTube { await self.auth.refreshSessionFromWebKit() }
        }
        .task(id: self.player.currentTrack?.videoId) { await self.lyrics.load(self.player.currentTrack, client: self.client) }
        .task(id: self.lyrics.enhancementKey(self.theme)) { await self.lyrics.enhance() }
        .onChange(of: self.player.currentTrack?.videoId, initial: true) { _, _ in
            let song = self.player.currentTrack
            self.inkStore.follow(url: song?.highResThumbnailURL ?? song?.thumbnailURL, data: self.player.currentArtworkData)
        }
        .background { NowPlayingSync() }
        .background { TrafficLights() }
    }

    private var media: MediaActions {
        let player = self.player, catalog = MusicCatalog(client: self.client)
        return MediaActions(
            open: { self.path.append($0) },
            play: { item in
                if case let .song(song) = item { return player.play(song: song) }
                Task {
                    do {
                        let songs = try await catalog.songs(in: item)
                        if songs.isEmpty { player.localPlaybackError = "“\(item.title)” has no songs to play." } else { player.playQueue(songs) }
                    } catch { player.localPlaybackError = "Couldn't load “\(item.title)”. \(error.localizedDescription)" }
                }
            },
            openArtist: { song in
                Task {
                    if let artist = await catalog.artist(of: song) { self.path.append(.artist(artist)) }
                    else { player.localPlaybackError = "No artist page for \(song.artistsDisplay)." }
                }
            }
        )
    }

    private var browser: some View {
        NavigationStack(path: self.$path) {
            self.destination
                .navigationDestination(for: RouteDestination.self) { route in
                    switch route {
                    case let .playlist(playlist):
                        RecordPage(playlist: playlist, isAlbum: false, client: self.client)
                    case let .album(album):
                        RecordPage(playlist: Playlist(id: album.id, title: album.title,
                                                      subtitle: [album.artistsDisplay, album.year].compactMap { $0 }.joined(separator: ", "),
                                                      thumbnailURL: album.thumbnailURL), isAlbum: true, client: self.client)
                    case let .artist(artist):
                        ArtistPage(artist: artist, client: self.client)
                    }
                }
        }
    }

    @ViewBuilder
    private var destination: some View {
        switch self.selection {
        case .home: HomeView(mode: .home, client: self.client).id(NavigationItem.home)
        case .explore: HomeView(mode: .explore, client: self.client).id(NavigationItem.explore)
        case .search: SearchView(client: self.client, query: self.$query, filter: self.$filter, source: self.$source)
        case .worldRadio: WorldRadioView()
        case .listenTogether: ListenTogetherView()
        case .library, .likedMusic, .history, .albums, .artists, .songs:
            LibraryView(tab: self.$selection, client: self.client, signIn: { self.showLogin = true })
        case .localFiles: LocalFilesView(tab: self.$selection)
        case .stats: ListeningStatsView(client: self.client)
        }
    }

    /// One message at a time, floating at the foot of the page.
    @ViewBuilder
    private var status: some View {
        if let error = self.player.localPlaybackError {
            self.message(error, "exclamationmark.triangle.fill") {
                Button("Dismiss", systemImage: "xmark") { self.player.localPlaybackError = nil }.buttonStyle(.icon(size: 24, symbol: 10))
            }
        } else if !self.connectivity.isOnline {
            self.message("You're offline. Files on this Mac still play.", "wifi.slash") { EmptyView() }
        } else if self.connectivity.authExpired {
            self.message("Your YouTube Music session has expired.", "person.crop.circle.badge.exclamationmark") {
                Button("Sign In") { self.connectivity.authExpired = false; self.showLogin = true }.buttonStyle(.quietSmall)
                Button("Dismiss", systemImage: "xmark") { self.connectivity.authExpired = false }.buttonStyle(.icon(size: 24, symbol: 10))
            }
        }
    }

    private func message(_ text: String, _ symbol: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
            Text(text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            actions()
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 9)
        .panelGlass(in: .rect(cornerRadius: 20))
        .padding(.bottom, 6)
    }
}

/// Keeps the system Now Playing panel and the widget current. Separate so progress ticks
/// don't redraw the window.
private struct NowPlayingSync: View {
    @Environment(PlayerService.self) private var player

    var body: some View {
        Color.clear
            .onChange(of: self.player.currentTrack?.videoId, initial: true) { _, _ in self.sync(widget: true) }
            .onChange(of: self.player.isPlaying) { _, _ in self.sync(widget: true) }
            .onChange(of: self.player.progress) { _, _ in self.sync(widget: false) }
            .onChange(of: InkStore.shared.record) { _, _ in self.sync(widget: true) }
            .accessibilityHidden(true)
    }

    private func sync(widget: Bool) {
        NowPlayingController.shared.update(track: self.player.currentTrack, isPlaying: self.player.isPlaying,
                                           progress: self.player.progress, duration: self.player.duration,
                                           artworkData: self.player.currentArtworkData)
        if widget {
            WidgetStateBridge.shared.publish(track: self.player.currentTrack, isPlaying: self.player.isPlaying,
                                             progress: self.player.progress, duration: self.player.duration)
        }
    }
}
