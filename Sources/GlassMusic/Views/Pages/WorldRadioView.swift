import SwiftUI

struct WorldRadioView: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Bindable private var radio = WorldRadioService.shared

    @State private var search = ""
    @State private var tag = ""
    @State private var hasLoaded = false
    @State private var appleStations: [Song] = []
    @State private var genres: [AppleMusicService.Genre] = []
    @State private var genre: AppleMusicService.Genre?
    private let apple = AppleMusicService.shared

    private let tags: [(value: String, title: String)] = [
        ("", "All"), ("pop", "Pop"), ("rock", "Rock"), ("jazz", "Jazz"), ("classical", "Classical"), ("electronic", "Electronic"),
        ("lo-fi", "Lo-fi"), ("chill", "Chill"), ("news", "News"), ("bollywood", "Bollywood"), ("hiphop", "Hip-hop"),
    ]

    private var country: String {
        let code = self.radio.selectedCountryCode
        if code == "ALL" { return "Anywhere" }
        return Locale.current.localizedString(forRegionCode: code) ?? self.radio.countries.first { $0.isoCode == code }?.name ?? code
    }

    var body: some View {
        Page("") {
            VStack(alignment: .leading, spacing: 16) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        self.title.fixedSize()
                        Spacer(minLength: 16)
                        self.field
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        self.title
                        self.field
                    }
                }
                TabScroll { TextTabs(items: self.tags, selection: self.$tag) }
            }
            if let error = self.radio.errorMessage {
                Notice("Couldn't reach the station directory", error) { Button("Try Again") { self.load() }.buttonStyle(.primary) }
            }
            if !self.radio.favoriteStations.isEmpty {
                Shelf(title: "Your stations") { self.grid(self.radio.favoriteStations) }
            }
            if self.radio.stations.isEmpty, self.radio.isLoadingStations || !self.hasLoaded, self.radio.errorMessage == nil {
                Text("Tuning in…").foregroundStyle(self.surface.dim)
            } else if !self.radio.stations.isEmpty {
                if self.radio.favoriteStations.isEmpty { self.grid(self.radio.stations) }
                else { Shelf(title: "On air") { self.grid(self.radio.stations) } }
            } else if self.radio.errorMessage == nil, !self.radio.isLoadingStations {
                Notice("No stations here", "Try another country or style, or clear the search.")
            }
            if !self.appleStations.isEmpty || self.genre != nil {
                Shelf(title: "Apple Music stations", note: "Live shows, and stations built around a style.") {
                    VStack(alignment: .leading, spacing: 16) {
                        if !self.genres.isEmpty {
                            TabScroll { TextTabs(items: [(nil, "Live and yours")] + self.genres.map { ($0, $0.name) }, selection: self.$genre, size: 12) }
                        }
                        CoverRow(items: self.appleStations.map { .song($0) })
                    }
                }
            }
        }
        .onChange(of: self.tag) { _, _ in self.load() }
        .task(id: "\(self.apple.isAuthorized)-\(self.genre?.id ?? "")") {
            guard self.apple.isAuthorized else { return }
            let found = if let genre { await self.apple.stations(in: genre) } else { await self.apple.liveStations() }
            if !Task.isCancelled { self.appleStations = found }
            if self.genres.isEmpty { self.genres = await self.apple.stationGenres() }
        }
        .task {
            await self.radio.loadCountriesIfNeeded()
            if self.radio.stations.isEmpty, !self.radio.isLoadingStations { self.load() }
        }
    }

    private var field: some View {
        InkField(prompt: "Find a station", text: self.$search).frame(width: 190)
            .onSubmit { self.load() }
            .onChange(of: self.search) { _, text in if text.isEmpty { self.load() } }
    }

    /// The title is the control: “Radio from [country]”.
    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Radio from").foregroundStyle(self.surface.dim)
            Menu {
                Picker("Country", selection: Binding(get: { self.radio.selectedCountryCode }, set: { code in
                    self.radio.selectedCountryCode = code
                    self.load()
                })) {
                    Text("Anywhere").tag("ALL")
                    ForEach(self.radio.countries) { Text(Locale.current.localizedString(forRegionCode: $0.isoCode) ?? $0.name).tag($0.isoCode) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(self.country).foregroundStyle(self.surface.text)
                    Image(systemName: "chevron.down").font(.system(size: 16, weight: .bold)).foregroundStyle(self.surface.dim)
                }
                .contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Country: \(self.country)")
        }
        .font(.display(52)).lineLimit(1).minimumScaleFactor(0.5)
    }

    private func grid(_ stations: [RadioStation]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 24)], alignment: .leading, spacing: 2) {
            ForEach(stations) { station in
                StationRow(station: station,
                           isCurrent: self.player.activeSource == .radio && self.player.currentRadioStation?.id == station.id,
                           isFavorite: self.radio.isFavorite(station),
                           play: { self.player.playRadio(station) }, favorite: { self.radio.toggleFavorite(station) })
            }
        }
        .padding(.horizontal, -8)
    }

    private func load() {
        Task {
            await self.radio.loadStations(countryCode: self.radio.selectedCountryCode, query: self.search, tag: self.tag)
            self.hasLoaded = true
        }
    }
}

private struct StationRow: View {
    let station: RadioStation
    let isCurrent: Bool
    let isFavorite: Bool
    let play: () -> Void
    let favorite: () -> Void
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @State private var hovering = false

    private var detail: String {
        let styles = self.station.tags.prefix(2).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        return [styles.isEmpty ? self.station.country : styles.prefix(1).uppercased() + styles.dropFirst(),
                self.station.bitrate > 0 ? "\(self.station.bitrate) kbps" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: self.play) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(self.station.name.trimmingCharacters(in: .whitespacesAndNewlines)).font(.display(21)).foregroundStyle(self.isCurrent ? self.surface.spot : self.surface.text)
                        Text(self.detail)
                            .font(.system(size: 12)).foregroundStyle(self.surface.dim)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    if self.isCurrent { PlayingMark(isPlaying: self.player.isPlaying).foregroundStyle(self.surface.spot) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Listen to \(self.station.name)")
            if self.hovering || self.isFavorite {
                Button(self.isFavorite ? "Remove from your stations" : "Add to your stations", systemImage: self.isFavorite ? "star.fill" : "star", action: self.favorite)
                    .buttonStyle(.icon(size: 26, symbol: 12, isOn: false))
            }
        }
        .padding(.horizontal, 8).frame(height: 52)
        .background(self.hovering ? self.surface.hover : .clear, in: .rect(cornerRadius: 12))
        .onHover { self.hovering = $0 }
    }
}
