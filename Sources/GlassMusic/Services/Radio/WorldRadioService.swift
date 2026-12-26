@preconcurrency import AVFoundation
import Foundation
import Observation

struct RadioCountry: Identifiable, Hashable, Codable, Sendable {
    let name: String
    let isoCode: String
    let stationCount: Int

    var id: String { self.isoCode.isEmpty ? self.name : self.isoCode }
}

struct RadioStation: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let streamURL: String
    let homepage: String?
    let favicon: String?
    let country: String
    let countryCode: String
    let language: String
    let tags: [String]
    let codec: String
    let bitrate: Int
    let votes: Int
    /// Tune-ins over the last day, as the directory counts them.
    var listeners: Int?
    var latitude: Double?
    var longitude: Double?

    var stableVideoId: String {
        "radio://\(self.id)"
    }

    var faviconURL: URL? {
        // The directory writes "null" for some stations that have no logo.
        guard let favicon, let url = URL(string: favicon), url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    var streamBadge: String {
        var parts: [String] = []
        if !self.codec.isEmpty { parts.append(self.codec.uppercased()) }
        if self.bitrate > 0 { parts.append("\(self.bitrate) kbps") }
        if !self.countryCode.isEmpty { parts.append(self.countryCode.uppercased()) }
        return parts.joined(separator: " • ")
    }

    func toSong(nowPlayingTitle: String? = nil) -> Song {
        let subtitle = nowPlayingTitle?.isEmpty == false
            ? "\(self.name) — \(nowPlayingTitle!)"
            : (self.country.isEmpty ? "Live Radio" : "\(self.country) • Live Radio")
        return Song(
            id: self.stableVideoId,
            videoId: self.stableVideoId,
            title: self.name,
            artists: [ArtistRef(id: nil, name: subtitle)],
            album: AlbumRef(id: nil, title: self.tags.prefix(2).joined(separator: ", ").capitalized),
            duration: nil,
            thumbnailURL: self.faviconURL,
            likeStatus: nil
        )
    }
}

@MainActor
@Observable
final class WorldRadioService {
    static let shared = WorldRadioService()

    private(set) var countries: [RadioCountry] = []
    private(set) var stations: [RadioStation] = []
    private(set) var favoriteStations: [RadioStation] = []
    private(set) var isLoadingCountries = false
    private(set) var isLoadingStations = false
    private var latestStationRequest = UUID()
    /// Every station seen this session, so one can be played from a mixed list by ID.
    private var known: [String: RadioStation] = [:]
    var errorMessage: String?

    func remember(_ stations: [RadioStation]) {
        for station in stations { self.known[station.stableVideoId] = station }
    }

    func station(for song: Song) -> RadioStation? {
        self.known[song.videoId] ?? self.favoriteStations.first { $0.stableVideoId == song.videoId }
    }

    /// Stations anywhere in the world by name, without changing the Radio page.
    func search(_ name: String) async throws -> [RadioStation] {
        var components = URLComponents()
        components.path = "/json/stations/search"
        components.queryItems = [("name", name), ("limit", "18"), ("order", "clickcount"), ("reverse", "true"), ("hidebroken", "true")]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        let raw = try JSONSerialization.jsonObject(with: await self.fetchJSON(path: components.string ?? "")) as? [[String: Any]] ?? []
        let found = Self.parseStations(raw)
        self.remember(found)
        return found
    }

    var selectedCountryCode: String {
        didSet { defaults.set(self.selectedCountryCode, forKey: "glassmusic.radio.country") }
    }

    private static let favoritesKey = "glassmusic.radio.favorites"
    private static let apiMirrors = [
        "https://de1.api.radio-browser.info",
        "https://nl1.api.radio-browser.info",
        "https://at1.api.radio-browser.info",
    ]
    private var mirrorIndex = 0

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.selectedCountryCode = defaults.string(forKey: "glassmusic.radio.country") ?? "US"
        if let data = defaults.data(forKey: Self.favoritesKey),
           let decoded = try? JSONDecoder().decode([RadioStation].self, from: data)
        {
            self.favoriteStations = decoded
        }
    }

    func isFavorite(_ station: RadioStation) -> Bool {
        self.favoriteStations.contains { $0.id == station.id }
    }

    func toggleFavorite(_ station: RadioStation) {
        if let idx = self.favoriteStations.firstIndex(where: { $0.id == station.id }) {
            self.favoriteStations.remove(at: idx)
        } else {
            self.favoriteStations.insert(station, at: 0)
        }
        if let data = try? JSONEncoder().encode(self.favoriteStations) {
            defaults.set(data, forKey: Self.favoritesKey)
        }
    }

    func loadCountriesIfNeeded() async {
        guard self.countries.isEmpty, !self.isLoadingCountries else { return }
        self.isLoadingCountries = true
        defer { self.isLoadingCountries = false }

        do {
            let data = try await self.fetchJSON(path: "/json/countries?order=stationcount&reverse=true&hidebroken=true")
            let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            var parsed: [RadioCountry] = []
            for item in raw {
                let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let code = (item["iso_3166_1"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let count = item["stationcount"] as? Int ?? 0
                guard !name.isEmpty, !code.isEmpty, count > 0 else { continue }
                parsed.append(RadioCountry(name: name, isoCode: code, stationCount: count))
            }
            self.countries = parsed
        } catch {
            self.errorMessage = "Could not load radio countries: \(error.localizedDescription)"
        }
    }

    func loadStations(countryCode: String? = nil, query: String = "", tag: String = "") async {
        let request = UUID()
        self.latestStationRequest = request
        self.isLoadingStations = true
        self.errorMessage = nil
        defer { if request == self.latestStationRequest { self.isLoadingStations = false } }

        let code = (countryCode ?? self.selectedCountryCode).trimmingCharacters(in: .whitespacesAndNewlines)
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: "60"),
            URLQueryItem(name: "order", value: "clickcount"),
            URLQueryItem(name: "reverse", value: "true"),
            URLQueryItem(name: "hidebroken", value: "true"),
        ]

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmedQuery.isEmpty {
            queryItems.append(URLQueryItem(name: "name", value: trimmedQuery))
        }
        if !trimmedTag.isEmpty {
            queryItems.append(URLQueryItem(name: "tag", value: trimmedTag.lowercased()))
        }
        if !code.isEmpty, code != "ALL" {
            queryItems.append(URLQueryItem(name: "countrycode", value: code.uppercased()))
        }

        var components = URLComponents()
        components.path = "/json/stations/search"
        components.queryItems = queryItems
        let pathWithQuery = components.string ?? "/json/stations/topclick/60"

        do {
            let data = try await self.fetchJSON(path: pathWithQuery)
            let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            guard request == self.latestStationRequest else { return }
            self.stations = Self.parseStations(raw)
            self.remember(self.stations)
        } catch {
            guard request == self.latestStationRequest else { return }
            self.errorMessage = "Could not load radio stations: \(error.localizedDescription)"
        }
    }

    nonisolated static func parseStations(_ raw: [[String: Any]]) -> [RadioStation] {
        var result: [RadioStation] = []
        var seenURLs = Set<String>()
        for item in raw {
            let id = (item["stationuuid"] as? String) ?? UUID().uuidString
            let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let stream = ((item["url_resolved"] as? String) ?? (item["url"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  let url = URL(string: stream),
                  url.scheme == "https" || url.scheme == "http",
                  seenURLs.insert(stream).inserted
            else { continue }

            let tagsRaw = item["tags"] as? String ?? ""
            let tags = tagsRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            result.append(RadioStation(
                id: id,
                name: name,
                streamURL: stream,
                homepage: item["homepage"] as? String,
                favicon: item["favicon"] as? String,
                country: item["country"] as? String ?? "",
                countryCode: item["countrycode"] as? String ?? "",
                language: item["language"] as? String ?? "",
                tags: tags,
                codec: item["codec"] as? String ?? "",
                bitrate: item["bitrate"] as? Int ?? 0,
                votes: item["votes"] as? Int ?? 0,
                listeners: item["clickcount"] as? Int,
                latitude: item["geo_lat"] as? Double,
                longitude: item["geo_long"] as? Double
            ))
        }
        return result
    }

    private func fetchJSON(path: String) async throws -> Data {
        var lastError: Error = URLError(.badServerResponse)
        for attempt in 0 ..< Self.apiMirrors.count {
            let base = Self.apiMirrors[(self.mirrorIndex + attempt) % Self.apiMirrors.count]
            guard let url = URL(string: base + path) else { continue }
            var request = URLRequest(url: url)
            request.setValue("GlassMusic/1.0", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 10
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) {
                    self.mirrorIndex = (self.mirrorIndex + attempt) % Self.apiMirrors.count
                    return data
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

// MARK: - Lightweight Energy-Efficient Live Radio Player

@MainActor
final class RadioStreamPlayer: NSObject {
    var onStatusChanged: ((Bool, Bool) -> Void)? // (isPlaying, isBuffering)
    var onMetadataTitle: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var metadataOutput: AVPlayerItemMetadataOutput?

    func play(url: URL, volume: Double) {
        self.stop()
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(self, queue: .main)
        item.add(output)
        self.metadataOutput = output

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = Float(max(0, min(1, volume)))
        self.player = player

        self.statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.onError?(item.error?.localizedDescription ?? "Unable to connect to radio stream.")
                    self.onStatusChanged?(false, false)
                }
            }
        }

        self.timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self else { return }
                switch player.timeControlStatus {
                case .playing:
                    self.onStatusChanged?(true, false)
                case .waitingToPlayAtSpecifiedRate:
                    self.onStatusChanged?(false, true)
                case .paused:
                    self.onStatusChanged?(false, false)
                @unknown default:
                    break
                }
            }
        }

        player.play()
    }

    func pause() {
        self.player?.pause()
    }

    func resume() {
        self.player?.play()
    }

    func stop() {
        self.statusObservation?.invalidate()
        self.statusObservation = nil
        self.timeControlObservation?.invalidate()
        self.timeControlObservation = nil
        if let output = self.metadataOutput, let item = self.player?.currentItem {
            item.remove(output)
        }
        self.metadataOutput = nil
        self.player?.pause()
        self.player?.replaceCurrentItem(with: nil)
        self.player = nil
    }

    func setVolume(_ volume: Double) {
        self.player?.volume = Float(max(0, min(1, volume)))
    }
}

extension RadioStreamPlayer: @preconcurrency AVPlayerItemMetadataOutputPushDelegate {
    func metadataOutput(
        _ output: AVPlayerItemMetadataOutput,
        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
        from track: AVPlayerItemTrack?
    ) {
        for group in groups {
            for item in group.items where item.commonKey == .commonKeyTitle {
                Task { @MainActor in
                    if let raw = try? await item.load(.stringValue) {
                        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !title.isEmpty {
                            self.onMetadataTitle?(title)
                        }
                    }
                }
                return
            }
        }
    }
}
