import SwiftUI

struct LyricsPane: View {
    let lyrics: LyricsModel
    var size: CGFloat = 19
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    private let theme = ThemeManager.shared
    private let fx = AudioEffectsController.shared
    private let motion = MotionPreference()

    var body: some View {
        if let result = self.lyrics.result, !result.timedLines.isEmpty {
            self.synced(result)
        } else if let result = self.lyrics.result, !result.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: self.size * 0.5) {
                    ForEach(Array(result.text.components(separatedBy: .newlines).enumerated()), id: \.offset) { index, text in
                        self.words(index, text, line: nil, active: true)
                    }
                    self.source(result)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .textSelection(.enabled)
            }
            .scrollIndicators(.never)
        } else if self.lyrics.isLoading {
            Text("Finding lyrics…").foregroundStyle(self.surface.dim).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 10)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(self.player.currentTrack?.isLive == true ? "No lyrics for live radio" : "No lyrics for this song")
                    .font(.system(size: 14, weight: .semibold))
                if self.player.currentTrack?.isLive != true, self.player.currentTrack != nil {
                    Text("LRCLIB doesn't have them yet.").font(.system(size: 13)).foregroundStyle(self.surface.dim)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 10)
        }
    }

    private func synced(_ result: LyricsResult) -> some View {
        let now = self.player.progress + self.fx.lyricsOffsetSeconds
        let active = self.lyrics.activeLine(at: now)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: self.size * 0.62) {
                    ForEach(Array(result.timedLines.enumerated()), id: \.element.id) { index, line in
                        Button { self.player.seek(to: max(0, line.startTime - self.fx.lyricsOffsetSeconds)) } label: {
                            self.words(index, line.text, line: line, active: line.id == active, now: line.id == active ? now : 0)
                        }
                        .buttonStyle(LyricLineStyle())
                        .id(line.id)
                    }
                    self.source(result)
                }
                .padding(.vertical, self.size * 3)
            }
            .scrollIndicators(.never)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                       .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .onChange(of: active, initial: true) { _, id in
                guard let id else { return }
                withAnimation(self.motion.animation(.easeInOut(duration: 0.35))) { proxy.scrollTo(id, anchor: UnitPoint(x: 0, y: 0.38)) }
            }
        }
    }

    /// `original` is passed in: a row can redraw once after the lyrics it came from are gone.
    @ViewBuilder
    private func words(_ index: Int, _ original: String, line: TimedLyricLine?, active: Bool, now: TimeInterval = 0) -> some View {
        let roman = index < self.lyrics.romanized.count ? self.lyrics.romanized[index] : ""
        let hasRoman = !roman.isEmpty && roman != original
        let romanFirst = hasRoman && self.theme.lyricsRomanizedAsMain
        let translated = index < self.lyrics.translated.count ? self.lyrics.translated[index] : ""
        VStack(alignment: .leading, spacing: self.size * 0.14) {
            Group {
                if active, !romanFirst, let line, !line.words.isEmpty {
                    self.karaoke(line, now: now)
                } else {
                    Text(romanFirst ? roman : original.isEmpty ? " " : original)
                }
            }
            .font(.system(size: self.size, weight: .bold))
            Group {
                if hasRoman { Text(romanFirst ? original : roman) }
                if !translated.isEmpty, translated != original { Text(translated) }
            }
            .font(.system(size: max(12, self.size * 0.58), weight: .medium))
            .opacity(0.85)
        }
        .foregroundStyle(self.surface.text.opacity(active ? 1 : 0.6))
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func karaoke(_ line: TimedLyricLine, now: TimeInterval) -> Text {
        line.words.enumerated().reduce(Text("")) { text, item in
            let sung = now + 0.12 >= item.element.startTime
            let word = Text((item.offset == 0 ? "" : " ") + item.element.text)
                .foregroundStyle(self.surface.text.opacity(sung ? 1 : 0.62))
            return Text("\(text)\(word)")
        }
    }

    @ViewBuilder
    private func source(_ result: LyricsResult) -> some View {
        if let source = result.source {
            Text(source).font(.system(size: 11)).foregroundStyle(self.surface.dim).padding(.top, 14)
        }
    }
}

private struct LyricLineStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .brightness(self.hovering ? 0.12 : 0)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { self.hovering = $0 }
    }
}

/// Share, romanize, translate and timing, gathered in one menu.
struct LyricsMenu: View {
    let lyrics: LyricsModel
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Environment(\.ink) private var ink
    @Bindable private var theme = ThemeManager.shared
    @Bindable private var fx = AudioEffectsController.shared
    @State private var status: String?

    init(lyrics: LyricsModel) { self.lyrics = lyrics }

    var body: some View {
        HStack(spacing: 6) {
            if self.lyrics.isEnhancing { ProgressView().controlSize(.mini) }
            Menu {
                Toggle("Romanize", isOn: self.$theme.lyricsRomanizationEnabled)
                Toggle("Show Romanized First", isOn: self.$theme.lyricsRomanizedAsMain).disabled(!self.theme.lyricsRomanizationEnabled)
                Divider()
                Toggle("Translate", isOn: self.$theme.lyricsTranslationEnabled)
                Picker("Translate Into", selection: self.$theme.lyricsTargetLanguage) {
                    ForEach(LyricsLanguageOption.supported) { Text($0.name).tag($0.code) }
                }
                if self.lyrics.result?.timedLines.isEmpty == false {
                    Divider()
                    Button("Show Lyrics 0.5 s Sooner") { self.fx.nudgeLyricsOffset(by: 0.5) }
                    Button("Show Lyrics 0.5 s Later") { self.fx.nudgeLyricsOffset(by: -0.5) }
                    Button("Reset Timing (\(String(format: "%+.1f s", self.fx.lyricsOffsetSeconds)))") { self.fx.lyricsOffsetSeconds = 0 }
                        .disabled(self.fx.lyricsOffsetSeconds == 0)
                }
                Divider()
                Button("Save Lyrics as Image…", systemImage: "square.and.arrow.up") { self.share() }
            } label: {
                Label("Lyrics options", systemImage: "textformat").labelStyle(.iconOnly).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(self.theme.lyricsTranslationEnabled || self.theme.lyricsRomanizationEnabled ? self.surface.text : self.surface.dim)
                    .frame(width: 28, height: 28).contentShape(.circle)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .disabled(self.lyrics.result == nil)
            .help("Translate, romanize, adjust timing or share")
        }
        .alert("Lyrics image", isPresented: Binding(get: { self.status != nil }, set: { if !$0 { self.status = nil } })) {
            Button("OK") { self.status = nil }
        } message: { Text(self.status ?? "") }
    }

    private func share() {
        guard let song = self.player.currentTrack, let result = self.lyrics.result else { return }
        let all = self.lyrics.lines
        let active = self.lyrics.activeLine(at: self.player.progress + self.fx.lyricsOffsetSeconds)
        let start = result.timedLines.firstIndex { $0.id == active } ?? 0
        let lines = Array(all[min(start, all.count)...].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(4))
        guard !lines.isEmpty else { return }
        let ink = self.ink, data = self.player.currentArtworkData
        Task { self.status = await LyricsShareCard.export(song: song, lines: lines, artworkData: data, ink: ink) }
    }
}
