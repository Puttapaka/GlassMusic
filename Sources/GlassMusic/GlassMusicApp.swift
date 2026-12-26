import SwiftUI

@main
struct GlassMusicApp: App {
    @State private var authService: AuthService
    @State private var playerService: PlayerService
    private let client: YTMusicClient

    init() {
        #if SWIFT_PACKAGE
        if Bundle.main.url(forResource: "AppIcon", withExtension: "icns") == nil,
           let url = Bundle.module.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApplication.shared.applicationIconImage = image
        }
        #endif
        let auth = AuthService()
        let player = PlayerService()
        let ytClient = YTMusicClient(authService: auth)
        _authService = State(initialValue: auth)
        _playerService = State(initialValue: player)
        self.client = ytClient
    }

    var body: some Scene {
        WindowGroup {
            MainWindow(client: self.client)
                .environment(self.authService)
                .environment(self.playerService)
                .frame(minWidth: 960, minHeight: 620)
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "glassmusic", AppEdition.includesYouTube {
                        ListenTogetherService.shared.joinRoom(input: url.absoluteString)
                    } else if url.isFileURL {
                        Task {
                            await LocalLibraryStore.shared.importURLs([url])
                            if let track = LocalLibraryStore.shared.tracks.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
                                self.playerService.playLocal(track: track, inQueue: LocalLibraryStore.shared.tracks)
                            }
                        }
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .windowBackgroundDragBehavior(.enabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Audio Files…") {
                    LocalLibraryStore.shared.openFilesPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Add Folder…") {
                    LocalLibraryStore.shared.addFolderPanel()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            PlaybackCommands(playerService: self.playerService)
        }

        MenuBarExtra("GlassMusic", systemImage: "opticaldisc.fill") {
            MenuBarControlView()
                .environment(self.playerService)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(self.authService)
        }

        Window("Mini Player", id: "mini-player") {
            MiniPlayerView()
                .environment(self.playerService)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowLevel(.floating)
        .windowBackgroundDragBehavior(.enabled)
    }
}

private struct PlaybackCommands: Commands {
    let playerService: PlayerService
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Playback") {
            // Space is handled by HotkeyController so it never steals spaces from text fields.
            Button(self.playerService.isPlaying ? "Pause (Space)" : "Play (Space)") {
                self.playerService.togglePlayPause()
            }

            Button("Next Track") { self.playerService.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)

            Button("Previous Track") { self.playerService.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)

            Divider()

            Button("Volume Up") { self.playerService.setVolume(self.playerService.volume + 0.1) }
                .keyboardShortcut(.upArrow, modifiers: .command)

            Button("Volume Down") { self.playerService.setVolume(self.playerService.volume - 0.1) }
                .keyboardShortcut(.downArrow, modifiers: .command)

            Divider()

            if AppEdition.includesYouTube {
            Button("Like / Unlike Current Song") {
                Task { await self.playerService.toggleLike() }
            }
            .keyboardShortcut("l", modifiers: .command)

            Button("Dislike & Skip") {
                Task { await self.playerService.dislikeCurrentAndSkip() }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])

            Button("Start Radio from Current Song") {
                if let song = self.playerService.currentTrack {
                    self.playerService.startRadio(from: song)
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            }

            Divider()

            Button("Toggle Shuffle") { self.playerService.toggleShuffle() }
                .keyboardShortcut("s", modifiers: [.command, .shift])

            Button("Cycle Repeat") { self.playerService.cycleRepeatMode() }
                .keyboardShortcut("r", modifiers: [.command, .shift])

            Divider()

            Button(self.playerService.isExpandedPlayerPresented ? "Close Full Player" : "Open Full Player") {
                self.playerService.isExpandedPlayerPresented.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(self.playerService.currentTrack == nil)

            Button("Show Mini Player") { self.openWindow(id: "mini-player") }
                .keyboardShortcut("m", modifiers: [.command, .shift])
        }
    }
}
