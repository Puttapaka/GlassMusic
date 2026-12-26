import CryptoKit
import Foundation
import os

enum YTMusicError: LocalizedError, Sendable {
    case invalidURL
    case networkError(String)
    case httpError(Int)
    case authExpired
    case apiKeyUnavailable
    case serverMessage(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Invalid YouTube Music URL."
        case let .networkError(message): "Network error: \(message)"
        case let .httpError(code): "YouTube Music returned HTTP \(code)."
        case .authExpired: "Your Google session expired. Please sign in again."
        case .apiKeyUnavailable: "Could not resolve YouTube Music API key."
        case let .serverMessage(code, message): message.isEmpty ? "YouTube Music returned HTTP \(code)." : "YouTube Music: \(message) (HTTP \(code))"
        }
    }
}

protocol YTMusicClientProtocol: Sendable {
    func getHome() async throws -> HomeResponse
    func getHomeContinuation(token: String) async throws -> HomeResponse
    func getExplore() async throws -> HomeResponse
    func search(query: String, params: String?) async throws -> SearchResponse
    func getSearchSuggestions(query: String) async throws -> [String]
    func getPlaylist(id: String, title: String) async throws -> Playlist
    func getAlbum(id: String, title: String) async throws -> Playlist
    func getArtist(id: String, name: String) async throws -> Artist
    func getLibraryPlaylists() async throws -> [Playlist]
    func getLikedMusic() async throws -> Playlist
    func getHistory() async throws -> [Song]
    func getLyrics(videoId: String) async throws -> LyricsResult?
    func getRadioQueue(videoId: String) async throws -> [Song]
    func rateSong(videoId: String, status: LikeStatus) async throws
    func addSongToPlaylist(videoId: String, playlistId: String) async throws
    @discardableResult
    func createPlaylist(title: String, videoIds: [String]) async throws -> String?
    func addSongsToPlaylist(videoIds: [String], playlistId: String) async throws
    func deletePlaylist(playlistId: String) async throws
}

@MainActor
final class YTMusicClient: YTMusicClientProtocol {
    nonisolated static let origin = "https://music.youtube.com"
    private static let baseURL = "https://music.youtube.com/youtubei/v1"
    private static let clientName = "WEB_REMIX"
    private static let clientVersion = "1.20241104.01.00"
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private let authService: AuthService
    private let session: URLSession
    private let logger = Logger(subsystem: "com.glassmusic.app", category: "YTMusicClient")
    private var cachedAPIKey: String?

    init(authService: AuthService, session: URLSession = .shared) {
        self.authService = authService
        self.session = session
    }

    // MARK: - SAPISIDHASH

    nonisolated static func makeSAPISIDHashHeader(
        sapisid: String,
        origin: String = YTMusicClient.origin,
        timestamp: Int = Int(Date().timeIntervalSince1970)
    ) -> String {
        let input = "\(timestamp) \(sapisid) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(hex)"
    }

    // MARK: - API Key Resolution

    private func resolveAPIKey() async throws -> String {
        if let cachedAPIKey { return cachedAPIKey }
        guard let url = URL(string: Self.origin) else { throw YTMusicError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        let (data, _) = try await self.session.data(for: request)
        if let html = String(data: data, encoding: .utf8),
           let range = html.range(of: #""INNERTUBE_API_KEY":"([^"]+)""#, options: .regularExpression)
        {
            let matched = String(html[range])
            let key = matched
                .replacingOccurrences(of: "\"INNERTUBE_API_KEY\":\"", with: "")
                .replacingOccurrences(of: "\"", with: "")
            if !key.isEmpty {
                self.cachedAPIKey = key
                return key
            }
        }
        throw YTMusicError.apiKeyUnavailable
    }

    // MARK: - Core Request

    private func post(
        endpoint: String,
        body: [String: Any],
        queryItems: [URLQueryItem] = []
    ) async throws -> Data {
        let apiKey = try await self.resolveAPIKey()
        var components = URLComponents(string: "\(Self.baseURL)/\(endpoint)")
        var items = [URLQueryItem(name: "key", value: apiKey), URLQueryItem(name: "prettyPrint", value: "false")]
        items.append(contentsOf: queryItems)
        components?.queryItems = items

        guard let url = components?.url else { throw YTMusicError.invalidURL }

        var payload = body
        payload["context"] = [
            "client": [
                "clientName": Self.clientName,
                "clientVersion": Self.clientVersion,
                "hl": "en",
                "gl": "US",
            ],
            "user": [
                "lockedSafetyMode": false,
            ],
        ]

        var request = URLRequest(url: url)
        if body["continuation"] != nil, let homeVisitor { request.setValue(homeVisitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue(Self.origin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(Self.origin)/", forHTTPHeaderField: "Referer")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")

        if let sapisid = self.authService.sapisid,
           let cookieHeader = await self.authService.cookieHeader()
        {
            request.setValue(Self.makeSAPISIDHashHeader(sapisid: sapisid), forHTTPHeaderField: "Authorization")
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        // Use exactly our Cookie header; don't let URLSession merge in its own cookie jar.
        request.httpShouldHandleCookies = false

        let (data, response) = try await self.session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                // A 401/403 doesn't always mean the sign-in expired; only say so if the cookies are gone.
                await self.authService.refreshSessionFromWebKit()
                if !self.authService.isLoggedIn {
                    self.logger.warning("Auth expired on \(endpoint) (\(http.statusCode))")
                    NotificationCenter.default.post(name: .glassMusicAuthExpired, object: nil)
                    throw YTMusicError.authExpired
                }
                throw YTMusicError.serverMessage(http.statusCode, YTWebSessionBridge.errorMessage(from: data))
            }
            guard (200 ..< 300).contains(http.statusCode) else {
                throw YTMusicError.httpError(http.statusCode)
            }
        }
        return data
    }

    /// Account-changing requests go through the signed-in web page (see YTWebSessionBridge);
    /// the direct request is only a fallback when that page can't load.
    private func postWrite(endpoint: String, body: [String: Any]) async throws -> Data {
        do {
            return try await YTWebSessionBridge.shared.post(endpoint: endpoint, body: body)
        } catch YTWebSessionBridge.BridgeError.notSignedIn {
            NotificationCenter.default.post(name: .glassMusicAuthExpired, object: nil)
            throw YTMusicError.authExpired
        } catch YTWebSessionBridge.BridgeError.pageUnavailable {
            return try await self.post(endpoint: endpoint, body: body)
        } catch let YTWebSessionBridge.BridgeError.server(code, message) {
            self.logger.error("Write \(endpoint) failed: \(code) \(message)")
            throw YTMusicError.serverMessage(code, message)
        }
    }

    // MARK: - Public Endpoints

    // Guest continuation tokens require the visitor context returned with the first page.
    private var homeVisitor: String?

    func getHome() async throws -> HomeResponse {
        let data = try await self.post(endpoint: "browse", body: ["browseId": "FEmusic_home"])
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            homeVisitor = (obj["responseContext"] as? [String: Any])?["visitorData"] as? String
        }
        return InnerTubeParsers.parseHome(data)
    }

    func getHomeContinuation(token: String) async throws -> HomeResponse {
        let data = try await self.post(endpoint: "browse", body: ["continuation": token])
        return InnerTubeParsers.parseHomeContinuation(data)
    }

    func getExplore() async throws -> HomeResponse {
        let data = try await self.post(endpoint: "browse", body: ["browseId": "FEmusic_explore"])
        return InnerTubeParsers.parseHome(data)
    }

    func search(query: String, params: String? = nil) async throws -> SearchResponse {
        var body: [String: Any] = ["query": query]
        if let params {
            body["params"] = params
        }
        let data = try await self.post(endpoint: "search", body: body)
        return InnerTubeParsers.parseSearch(data)
    }

    func getSearchSuggestions(query: String) async throws -> [String] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let data = try await self.post(endpoint: "music/get_search_suggestions", body: ["input": query])
        return InnerTubeParsers.parseSearchSuggestions(data)
    }

    func getPlaylist(id: String, title: String) async throws -> Playlist {
        let browseId = id.hasPrefix("VL") || id.hasPrefix("MPRE") || id.hasPrefix("FE") ? id : "VL\(id)"
        let data = try await self.post(endpoint: "browse", body: ["browseId": browseId])
        return InnerTubeParsers.parsePlaylistOrAlbum(data, fallbackId: id, fallbackTitle: title)
    }

    func getAlbum(id: String, title: String) async throws -> Playlist {
        let data = try await self.post(endpoint: "browse", body: ["browseId": id])
        return InnerTubeParsers.parsePlaylistOrAlbum(data, fallbackId: id, fallbackTitle: title)
    }

    func getArtist(id: String, name: String) async throws -> Artist {
        let data = try await self.post(endpoint: "browse", body: ["browseId": id])
        return InnerTubeParsers.parseArtist(data, fallbackId: id, fallbackName: name)
    }

    func getLibraryPlaylists() async throws -> [Playlist] {
        let data = try await self.post(endpoint: "browse", body: ["browseId": "FEmusic_liked_playlists"])
        let playlists = InnerTubeParsers.parseLibraryPlaylists(data)
        if !playlists.isEmpty {
            return playlists
        }
        let landingData = try await self.post(endpoint: "browse", body: ["browseId": "FEmusic_library_landing"])
        return InnerTubeParsers.parseLibraryPlaylists(landingData)
    }

    func getLikedMusic() async throws -> Playlist {
        let data = try await self.post(endpoint: "browse", body: ["browseId": "VLLM"])
        return InnerTubeParsers.parsePlaylistOrAlbum(data, fallbackId: "VLLM", fallbackTitle: "Liked Music")
    }

    func getHistory() async throws -> [Song] {
        let data = try await self.post(endpoint: "browse", body: ["browseId": "FEmusic_history"])
        let home = InnerTubeParsers.parseHome(data)
        return home.sections.flatMap { section in
            section.items.compactMap { item in
                if case let .song(song) = item { return song }
                return nil
            }
        }
    }

    func getLyrics(videoId: String) async throws -> LyricsResult? {
        let nextData = try await self.post(endpoint: "next", body: ["videoId": videoId, "isAudioOnly": true])
        guard let browseId = InnerTubeParsers.extractLyricsBrowseId(fromNextData: nextData) else {
            return nil
        }
        let lyricsData = try await self.post(endpoint: "browse", body: ["browseId": browseId])
        return InnerTubeParsers.parseLyrics(lyricsData)
    }

    func getRadioQueue(videoId: String) async throws -> [Song] {
        let nextData = try await self.post(
            endpoint: "next",
            body: [
                "videoId": videoId,
                "playlistId": "RDAMVM\(videoId)",
                "isAudioOnly": true,
            ]
        )
        return InnerTubeParsers.parseUpNextQueue(fromNextData: nextData)
    }

    func rateSong(videoId: String, status: LikeStatus) async throws {
        let endpoint = switch status {
        case .like: "like/like"
        case .dislike: "like/dislike"
        case .indifferent: "like/removelike"
        }
        _ = try await self.postWrite(endpoint: endpoint, body: ["target": ["videoId": videoId]])
    }

    func addSongToPlaylist(videoId: String, playlistId: String) async throws {
        let cleanPlaylistId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        let body: [String: Any] = [
            "playlistId": cleanPlaylistId,
            "actions": [
                [
                    "action": "ACTION_ADD_VIDEO",
                    "addedVideoId": videoId,
                ],
            ],
        ]
        _ = try await self.postWrite(endpoint: "browse/edit_playlist", body: body)
        NotificationCenter.default.post(name: .glassMusicLibraryDidChange, object: nil)
    }

    /// YouTube rejects a create request with duplicate / malformed IDs or too many items,
    /// so IDs are cleaned, the playlist is created with the first batch, and the rest are
    /// appended in chunks. Returns the new playlist's ID.
    @discardableResult
    func createPlaylist(title: String, videoIds: [String]) async throws -> String? {
        let cleaned = Self.sanitizedVideoIds(videoIds)
        let firstBatch = Array(cleaned.prefix(Self.playlistBatchSize))
        var body: [String: Any] = [
            "title": title,
            "description": "",
            "privacyStatus": "PRIVATE",
        ]
        if !firstBatch.isEmpty {
            body["videoIds"] = firstBatch
        }
        let data = try await self.postWrite(endpoint: "playlist/create", body: body)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let playlistId = json?["playlistId"] as? String
        let remaining = Array(cleaned.dropFirst(Self.playlistBatchSize))
        if let playlistId, !remaining.isEmpty {
            try await self.addSongsToPlaylist(videoIds: remaining, playlistId: playlistId)
        }
        NotificationCenter.default.post(name: .glassMusicLibraryDidChange, object: nil)
        return playlistId
    }

    func addSongsToPlaylist(videoIds: [String], playlistId: String) async throws {
        let cleanPlaylistId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        let cleaned = Self.sanitizedVideoIds(videoIds)
        var start = 0
        while start < cleaned.count {
            let chunk = cleaned[start ..< min(start + Self.playlistBatchSize, cleaned.count)]
            let body: [String: Any] = [
                "playlistId": cleanPlaylistId,
                "actions": chunk.map { ["action": "ACTION_ADD_VIDEO", "addedVideoId": $0] },
            ]
            _ = try await self.postWrite(endpoint: "browse/edit_playlist", body: body)
            start += Self.playlistBatchSize
        }
        NotificationCenter.default.post(name: .glassMusicLibraryDidChange, object: nil)
    }

    /// Deletes a playlist you own. YouTube refuses for playlists owned by others.
    func deletePlaylist(playlistId: String) async throws {
        let cleanId = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        _ = try await self.postWrite(endpoint: "playlist/delete", body: ["playlistId": cleanId])
    }

    nonisolated static func isDeletablePlaylistId(_ id: String) -> Bool {
        let clean = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
        // LM = Liked Music, SE = Episodes for Later, RD… = auto mixes; none can be deleted.
        return !(clean == "LM" || clean == "SE" || clean.hasPrefix("RD") || clean.hasPrefix("MPRE") || clean.hasPrefix("FE"))
    }

    static let playlistBatchSize = 100

    nonisolated static func sanitizedVideoIds(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.compactMap { raw in
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.count == 11,
                  id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
                  seen.insert(id).inserted
            else { return nil }
            return id
        }
    }
}


extension Notification.Name {
    static let glassMusicLibraryDidChange = Notification.Name("glassmusic.libraryDidChange")
    static let glassMusicAuthExpired = Notification.Name("glassmusic.authExpired")
}
