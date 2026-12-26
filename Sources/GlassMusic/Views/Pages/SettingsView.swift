import SwiftUI

struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    private let inkStore = InkStore.shared

    var body: some View {
        let ink = self.inkStore.current(self.scheme)
        TabView {
            Tab("Accounts", systemImage: "person.crop.circle") { AccountSettings() }
            Tab("Look", systemImage: "paintbrush") { LookSettings() }
            Tab("Sound", systemImage: "speaker.wave.2") { SoundSettings() }
            Tab("Lyrics", systemImage: "quote.bubble") { LyricsSettings() }
            Tab("Scrobbling", systemImage: "arrow.up.circle") { ScrobblingSettings() }
            Tab("Shortcuts", systemImage: "command") { ShortcutSettings() }
        }
        .frame(width: 580, height: 480)
        .environment(\.ink, ink)
        .environment(\.surface, .page(ink))
        .tint(ink.spot)
    }
}

private struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.ink) private var ink
    var body: some View {
        Form { self.content }.formStyle(.grouped).scrollContentBackground(.hidden).background(self.ink.ground)
    }
}

private struct AccountSettings: View {
    @Environment(AuthService.self) private var auth
    @Bindable private var theme = ThemeManager.shared
    @State private var showLogin = false
    private let apple = AppleMusicService.shared

    private var appleState: String {
        if self.apple.isRefused { return "Switched off in System Settings, under Privacy & Security, then Media & Apple Music" }
        if !self.apple.isAuthorized { return "Not connected" }
        if self.apple.needsPrivacyNotice { return "One step left: open the Music app and accept Apple's privacy notice" }
        if let error = self.apple.lastError { return error }
        return self.apple.subscriptionKnown && !self.apple.canPlayCatalog ? "Connected, but playing songs needs a subscription" : "Connected"
    }

    var body: some View {
        SettingsForm {
            Section {
                self.row(.appleMusic, self.appleState) {
                    if !self.apple.isAuthorized, !self.apple.isRefused { Button("Connect…") { Task { await self.apple.requestAccess() } } }
                }
                if AppEdition.includesYouTube {
                    self.row(.youtubeMusic, self.auth.isLoggedIn ? "Signed in" : "Playing as a guest. Sign in for your playlists and likes.") {
                        if self.auth.isLoggedIn { Button("Sign Out") { Task { await self.auth.signOut() } } } else { Button("Sign In…") { self.showLogin = true } }
                    }
                }
                self.row(.radio, "Nothing to connect") { EmptyView() }
                self.row(.files, "\(LocalLibraryStore.shared.tracks.count.formatted()) songs on this Mac") {
                    Button("Add Folder…") { LocalLibraryStore.shared.addFolderPanel() }
                }
            }
            if AppEdition.includesYouTube {
                Section {
                    Picker("When a song is on both, play it from", selection: self.$theme.preferredSource) {
                        ForEach([MusicSource.appleMusic, .youtubeMusic]) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("Search shows a song once, even if several services have it. Right-click it to pick another. Your own files always come first.").foregroundStyle(.secondary)
                }
            }
        }
        .task { await self.apple.refreshSubscription() }
        .sheet(isPresented: self.$showLogin) { LoginSheetView().environment(self.auth) }
    }

    private func row(_ source: MusicSource, _ detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: source.symbol).frame(width: 22).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            action()
        }
    }
}

private struct LookSettings: View {
    @Bindable private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SettingsForm {
            Section {
                Picker("Appearance", selection: self.$theme.appearance) { ForEach(AppAppearance.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                Toggle("Color from artwork", isOn: self.$theme.colourFromArtwork)
            } footer: {
                Text("GlassMusic takes one color from the sleeve you're playing and prints the whole app in it.").foregroundStyle(.secondary)
            }
            Section(self.theme.colourFromArtwork ? "Color when nothing is playing" : "Color") {
                HStack(spacing: 10) {
                    ForEach(RestingInk.allCases) { choice in
                        let ink = choice.ink.scheme(self.scheme), isOn = self.theme.restingInk == choice
                        Button { self.theme.restingInk = choice } label: {
                            VStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: Metrics.sleeveRadius).fill(ink.field).frame(height: 44)
                                    .overlay { if isOn { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(ink.onField) } }
                                Text(choice.title).font(.system(size: 11, weight: isOn ? .semibold : .regular))
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Picker("Glass", selection: self.$theme.glassStyle) { ForEach(GlassStyle.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                LabeledContent("Color in the glass") {
                    Slider(value: self.$theme.glassTint, in: 0 ... 1).labelsHidden().frame(width: 220).accessibilityLabel("Color in the glass")
                }
                .disabled(self.theme.glassStyle == .solid)
            } footer: {
                Text("Clear shows more of what's behind. Solid uses less power on older Macs. Changes show in the main window as you make them.").foregroundStyle(.secondary)
            }
            Section { Toggle("Reduce motion in GlassMusic", isOn: self.$theme.reducedMotion) }
        }
    }
}

private struct SoundSettings: View {
    @Bindable private var fx = AudioEffectsController.shared
    @AppStorage("glassmusic.muteYouTubeAds") private var blocksAds = true

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Boost local files by 2.5 dB", isOn: self.$fx.loudnessNormalizationEnabled)
                Picker("Fade in local files", selection: self.$fx.crossfadeDuration) {
                    Text("Off").tag(0.0)
                    Text("2 seconds").tag(2.0)
                    Text("4 seconds").tag(4.0)
                    Text("6 seconds").tag(6.0)
                }
            } footer: {
                Text("The equalizer, playback speed and sleep timer are in the player, under the sliders button.").foregroundStyle(.secondary)
            }
            if AppEdition.includesYouTube {
                Section {
                    Toggle("Block YouTube Music ads", isOn: self.$blocksAds)
                } footer: {
                    Text("Filters ad breaks before playback. If one gets through, GlassMusic uses Skip when YouTube offers it. Takes full effect from the next song.").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct LyricsSettings: View {
    @Bindable private var theme = ThemeManager.shared

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Translate lyrics", isOn: self.$theme.lyricsTranslationEnabled)
                Picker("Into", selection: self.$theme.lyricsTargetLanguage) { ForEach(LyricsLanguageOption.supported) { Text($0.name).tag($0.code) } }
                    .disabled(!self.theme.lyricsTranslationEnabled)
            }
            Section {
                Toggle("Romanize lyrics", isOn: self.$theme.lyricsRomanizationEnabled)
                Toggle("Show romanized lines first", isOn: self.$theme.lyricsRomanizedAsMain).disabled(!self.theme.lyricsRomanizationEnabled)
            } footer: {
                Text("Spells lyrics in Latin letters, so you can sing along in a script you don't read.").foregroundStyle(.secondary)
            }
        }
    }
}

private struct ScrobblingSettings: View {
    @Bindable private var scrobbler = ScrobblerService.shared

    var body: some View {
        SettingsForm {
            Section("ListenBrainz") {
                Toggle("Send what I play to ListenBrainz", isOn: self.$scrobbler.listenBrainzEnabled)
                SecureField("User token", text: self.$scrobbler.listenBrainzToken).disabled(!self.scrobbler.listenBrainzEnabled)
            }
            Section {
                if self.scrobbler.isLastFMConnected {
                    Toggle("Send what I play to Last.fm", isOn: self.$scrobbler.lastFMEnabled)
                    LabeledContent("Connected as", value: self.scrobbler.lastFMUsername ?? "Last.fm user")
                    Button("Disconnect", role: .destructive) { self.scrobbler.disconnectLastFM() }
                } else {
                    TextField("API key", text: self.$scrobbler.lastFMAPIKey)
                    SecureField("Shared secret", text: self.$scrobbler.lastFMSharedSecret)
                    Link("Get an API key from Last.fm", destination: URL(string: "https://www.last.fm/api/account/create")!).foregroundStyle(.tint)
                    HStack {
                        Button("Connect…") { Task { await self.scrobbler.beginLastFMAuthorization() } }
                        if self.scrobbler.isAwaitingLastFMApproval {
                            Button("Finish Connecting") { Task { await self.scrobbler.completeLastFMAuthorization() } }
                        }
                    }
                }
                if let status = self.scrobbler.lastScrobbleStatus { Text(status).foregroundStyle(.secondary) }
            } header: {
                Text("Last.fm")
            } footer: {
                Text("Tokens and secrets are kept in your macOS Keychain.").foregroundStyle(.secondary)
            }
        }
    }
}

private struct ShortcutSettings: View {
    @Bindable private var hotkeys = HotkeyController.shared

    var body: some View {
        SettingsForm {
            Section("From any app") {
                Toggle("Control playback from any app", isOn: self.$hotkeys.globalHotkeysEnabled)
                Picker("Hold", selection: self.$hotkeys.modifiers) {
                    ForEach(GlobalHotkeyModifiers.allCases) { Text("\($0.rawValue)  Space / → / ←").tag($0) }
                }
                .disabled(!self.hotkeys.globalHotkeysEnabled)
                if !self.hotkeys.conflictingHotkeys.isEmpty {
                    Label("Another app already uses \(self.hotkeys.conflictingHotkeys.joined(separator: ", ")). Pick different keys to hold.", systemImage: "exclamationmark.triangle.fill")
                }
            }
            Section("In GlassMusic") {
                LabeledContent("Play or pause", value: "Space")
                LabeledContent("Next, previous", value: "⌘→  ⌘←")
                LabeledContent("Volume", value: "⌘↑  ⌘↓")
                LabeledContent("Full player", value: "⌥⌘F")
                LabeledContent("Mini player", value: "⇧⌘M")
                if AppEdition.includesYouTube {
                    LabeledContent("Search", value: "⌘F")
                    LabeledContent("Like", value: "⌘L")
                    LabeledContent("Dislike and skip", value: "⇧⌘L")
                    LabeledContent("Start radio from this song", value: "⌥⌘R")
                }
            }
        }
    }
}
