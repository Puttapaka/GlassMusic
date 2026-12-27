import SwiftUI

struct WorldRadioView: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.surface) private var surface
    @Environment(\.pageWidth) private var pageWidth
    private let motion = MotionPreference()
    @Bindable private var radio = WorldRadioService.shared

    @State private var search = ""
    @State private var tag = ""
    @State private var hasLoaded = false
    @State private var globeView = GlobeView()
    @State private var hovered: String?
    @State private var isSpinning = false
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
            self.hero
            TabScroll { TextTabs(items: self.tags, selection: self.$tag) }.padding(.top, -16)
            if let error = self.radio.errorMessage {
                Notice("Couldn't reach the station directory", error) { Button("Try Again") { self.load() }.buttonStyle(.primary) }
            }
            if !self.radio.favoriteStations.isEmpty {
                Shelf(title: "Your stations") {
                    EdgeScroll {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(self.radio.favoriteStations) { self.tile($0).frame(width: 132) }
                        }
                    }
                }
            }
            if self.radio.stations.isEmpty, self.radio.isLoadingStations || !self.hasLoaded, self.radio.errorMessage == nil {
                LoadingShelf()
            } else if !self.radio.stations.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Text(self.search.isEmpty ? "Popular today" : "Found").font(.display(27)).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        self.field
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 210), spacing: 16, alignment: .top)], alignment: .leading, spacing: 22) {
                        ForEach(self.radio.stations) { self.tile($0) }
                    }
                }
                .opacity(self.radio.isLoadingStations ? 0.5 : 1)
            } else if self.radio.errorMessage == nil, !self.radio.isLoadingStations {
                Notice("No stations here", "Try another country or style.") {
                    if !self.search.isEmpty { Button("Clear Search") { self.search = "" }.buttonStyle(.quiet) }
                }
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
        .onAppear { if let centre = GlobeMap.shared.centre(of: self.radio.selectedCountryCode) { self.globeView = GlobeView().turned(to: centre) } }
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

    // MARK: Globe

    @ViewBuilder
    private var hero: some View {
        if self.pageWidth > 380 {
            let side = min(440, self.pageWidth * 0.54)
            HStack(alignment: .center, spacing: 20) {
                self.words.frame(maxWidth: .infinity, alignment: .leading)
                self.globe.frame(width: side)
            }
        } else {
            VStack(alignment: .leading, spacing: 20) { self.words; self.globe }
        }
    }

    private var globe: some View {
        VStack(spacing: 8) {
            RadioGlobe(view: self.$globeView, country: self.radio.selectedCountryCode, station: self.playing, hovered: self.$hovered) { self.go(to: $0) }
            Text(self.caption).font(.system(size: 12, weight: .medium)).foregroundStyle(self.surface.dim).monospacedDigit()
                // Two lines are always kept, so the page doesn't jump as the caption changes.
                .lineLimit(2, reservesSpace: self.pageWidth < 480).multilineTextAlignment(.center)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            self.title
            Text(self.count).font(.system(size: 14)).foregroundStyle(self.surface.dim).padding(.top, 6)
            Button(self.isSpinning ? "Spinning…" : "Spin the Globe", systemImage: "globe") { self.spin() }
                .buttonStyle(.primary).disabled(self.isSpinning).padding(.top, 20)
                .help("Lands on a country and plays one of its popular stations")
        }
    }

    private var playing: RadioStation? { self.player.activeSource == .radio ? self.player.currentRadioStation : nil }

    private var count: String {
        let code = self.radio.selectedCountryCode
        let total = code == "ALL" ? self.radio.countries.map(\.stationCount).reduce(0, +) : self.radio.countries.first { $0.isoCode == code }?.stationCount ?? 0
        return total == 0 ? "Live stations, free to play" : "\(total.formatted()) live station\(total == 1 ? "" : "s")"
    }

    /// Follows the pointer over the globe, then falls back to where the station is.
    private var caption: String {
        if let hovered {
            let total = self.radio.countries.first { $0.isoCode == hovered }?.stationCount ?? 0
            return self.name(hovered) + (total > 0 ? ", \(total.formatted()) station\(total == 1 ? "" : "s")" : "")
        }
        if let playing, !playing.country.isEmpty || !playing.countryCode.isEmpty { return "Playing from \(playing.countryCode.isEmpty ? playing.country : self.name(playing.countryCode))" }
        return "Drag to turn, click a light to listen there"
    }

    private func name(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? self.radio.countries.first { $0.isoCode == code }?.name ?? code
    }

    private func go(to code: String) {
        self.radio.selectedCountryCode = code
        self.turn(to: code)
        self.load()
    }

    private func turn(to code: String, laps: Double = 0, seconds: Double = 0.9) {
        guard let target = GlobeMap.shared.centre(of: code) else { return }
        withAnimation(self.motion.animation(.timingCurve(0.2, 0.7, 0.1, 1, duration: seconds))) {
            self.globeView = self.globeView.turned(to: target, laps: self.motion.isReduced ? 0 : laps)
        }
    }

    /// Lands on a country with enough on air, and plays something people there listen to.
    private func spin() {
        let choices = self.radio.countries.filter { $0.stationCount >= 20 && $0.isoCode != self.radio.selectedCountryCode && GlobeMap.shared.centre(of: $0.isoCode) != nil }
        guard let code = choices.randomElement()?.isoCode else { return }
        self.isSpinning = true
        self.search = ""
        self.tag = ""
        self.radio.selectedCountryCode = code
        self.turn(to: code, laps: 1, seconds: 2.2)
        Task {
            defer { self.isSpinning = false }
            async let landed: Void? = try? Task.sleep(for: .seconds(self.motion.isReduced ? 0 : 1.9))
            await self.radio.loadStations(countryCode: code)
            _ = await landed
            // Clearing the search or style above can start a second request. Wait for the last one.
            while self.radio.isLoadingStations { try? await Task.sleep(for: .milliseconds(80)) }
            guard self.radio.selectedCountryCode == code, self.radio.errorMessage == nil else { return }
            if let station = self.radio.stations.filter({ $0.countryCode.uppercased() == code }).prefix(10).randomElement() { self.player.playRadio(station) }
        }
    }

    private func tile(_ station: RadioStation) -> some View {
        StationTile(station: station, isCurrent: self.playing?.id == station.id, isFavorite: self.radio.isFavorite(station),
                    play: { self.player.playRadio(station) }, favorite: { self.radio.toggleFavorite(station) })
    }

    /// The title is the control: “Radio from [country]”.
    private var title: some View {
        VStack(alignment: .leading, spacing: -4) {
            Text("Radio from").font(.display(34)).foregroundStyle(self.surface.dim)
            Menu {
                Picker("Country", selection: Binding(get: { self.radio.selectedCountryCode }, set: { code in
                    self.go(to: code)
                })) {
                    Text("Anywhere").tag("ALL")
                    ForEach(self.radio.countries) { Text(Locale.current.localizedString(forRegionCode: $0.isoCode) ?? $0.name).tag($0.isoCode) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(self.country).foregroundStyle(self.surface.text).multilineTextAlignment(.leading)
                    Image(systemName: "chevron.down").font(.system(size: 16, weight: .bold)).foregroundStyle(self.surface.dim)
                }
                .contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Country: \(self.country)")
        }
        .font(.display(54)).lineLimit(2).minimumScaleFactor(0.5)
    }

    private func load() {
        Task {
            await self.radio.loadStations(countryCode: self.radio.selectedCountryCode, query: self.search, tag: self.tag)
            self.hasLoaded = true
        }
    }
}

