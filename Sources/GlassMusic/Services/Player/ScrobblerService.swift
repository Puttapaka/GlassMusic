import AppKit
import CryptoKit
import Foundation
import Observation

@MainActor
@Observable
final class ScrobblerService {
    static let shared = ScrobblerService()

    var listenBrainzEnabled: Bool {
        didSet { UserDefaults.standard.set(self.listenBrainzEnabled, forKey: "glassmusic.scrobble.lb.enabled") }
    }

    /// Stored in the Keychain (it used to sit in plain UserDefaults).
    var listenBrainzToken: String {
        didSet { KeychainStore.set(self.listenBrainzToken, for: "listenbrainz.token") }
    }

    // MARK: Last.fm

    var lastFMEnabled: Bool {
        didSet { UserDefaults.standard.set(self.lastFMEnabled, forKey: "glassmusic.scrobble.lastfm.enabled") }
    }

    /// From https://www.last.fm/api/account/create (each user registers their own API app).
    var lastFMAPIKey: String {
        didSet { UserDefaults.standard.set(self.lastFMAPIKey, forKey: "glassmusic.scrobble.lastfm.apiKey") }
    }

    var lastFMSharedSecret: String {
        didSet { KeychainStore.set(self.lastFMSharedSecret, for: "lastfm.secret") }
    }

    private(set) var lastFMUsername: String? {
        didSet { UserDefaults.standard.set(self.lastFMUsername, forKey: "glassmusic.scrobble.lastfm.username") }
    }

    private var lastFMSessionKey: String? {
        didSet { KeychainStore.set(self.lastFMSessionKey ?? "", for: "lastfm.session") }
    }

    private var lastFMPendingToken: String?
    private(set) var isAwaitingLastFMApproval = false

    var isLastFMConnected: Bool {
        self.lastFMSessionKey?.isEmpty == false
    }

    private(set) var lastScrobbleStatus: String?
    private var currentTrackKey: String?
    private var currentTrackStartedAt: Date?
    private var scrobbledTrackKeys: Set<String> = []

    private init() {
        self.listenBrainzEnabled = UserDefaults.standard.bool(forKey: "glassmusic.scrobble.lb.enabled")
        KeychainStore.migrateFromDefaults(key: "glassmusic.scrobble.lb.token", account: "listenbrainz.token")
        self.listenBrainzToken = KeychainStore.string(for: "listenbrainz.token") ?? ""
        self.lastFMEnabled = UserDefaults.standard.bool(forKey: "glassmusic.scrobble.lastfm.enabled")
        self.lastFMAPIKey = UserDefaults.standard.string(forKey: "glassmusic.scrobble.lastfm.apiKey") ?? ""
        self.lastFMSharedSecret = KeychainStore.string(for: "lastfm.secret") ?? ""
        self.lastFMUsername = UserDefaults.standard.string(forKey: "glassmusic.scrobble.lastfm.username")
        self.lastFMSessionKey = KeychainStore.string(for: "lastfm.session")
    }

    func trackStarted(_ song: Song) {
        let key = "\(song.videoId)|\(song.title)"
        guard key != self.currentTrackKey else { return }
        self.currentTrackKey = key
        self.currentTrackStartedAt = Date()
        self.scrobbledTrackKeys.remove(key)

        if let creds = self.lastFMCredentials, Self.isScrobblable(song) {
            Task.detached(priority: .utility) {
                _ = await Self.lastFMCall(method: "track.updateNowPlaying", params: Self.lastFMTrackParams(song), creds: creds)
            }
        }

        guard Self.isScrobblable(song), self.listenBrainzEnabled,
              !self.listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }

        let token = self.listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines)
        Task.detached(priority: .utility) {
            await Self.submitListenBrainz(song: song, token: token, listenType: "playing_now", listenedAt: nil)
        }
    }

    /// Repeat-one replays the same track; allow it to be scrobbled again.
    func trackRestarted(_ song: Song) {
        self.currentTrackKey = nil
        self.trackStarted(song)
    }

    func updateProgress(song: Song?, progress: TimeInterval, duration: TimeInterval) {
        let lbReady = self.listenBrainzEnabled
            && !self.listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let lastFM = self.lastFMCredentials
        guard lbReady || lastFM != nil, let song, Self.isScrobblable(song) else { return }

        let key = "\(song.videoId)|\(song.title)"
        guard !self.scrobbledTrackKeys.contains(key) else { return }

        let threshold = duration > 30 ? min(duration * 0.5, 240.0) : 15.0
        guard progress >= threshold else { return }

        self.scrobbledTrackKeys.insert(key)
        let startedAt = Int((self.currentTrackStartedAt ?? Date()).timeIntervalSince1970)

        if let lastFM {
            Task.detached(priority: .utility) {
                var params = Self.lastFMTrackParams(song)
                params["timestamp"] = String(startedAt)
                let ok = await Self.lastFMCall(method: "track.scrobble", params: params, creds: lastFM) != nil
                await MainActor.run {
                    self.lastScrobbleStatus = ok ? "Scrobbled \"\(song.title)\" to Last.fm" : "Last.fm scrobble failed"
                }
            }
        }

        guard lbReady else { return }
        let token = self.listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines)
        Task.detached(priority: .utility) {
            let ok = await Self.submitListenBrainz(song: song, token: token, listenType: "single", listenedAt: startedAt)
            await MainActor.run {
                self.lastScrobbleStatus = ok ? "Scrobbled \"\(song.title)\"" : "ListenBrainz scrobble failed"
            }
        }
    }

    private nonisolated static func isScrobblable(_ song: Song) -> Bool {
        !song.videoId.hasPrefix("radio://")
    }

    // MARK: - Last.fm auth (web flow: get token → user approves in browser → get session)

    struct LastFMCredentials: Sendable {
        let apiKey: String
        let secret: String
        let sessionKey: String?
    }

    private var lastFMCredentials: LastFMCredentials? {
        guard self.lastFMEnabled, let session = self.lastFMSessionKey, !session.isEmpty,
              !self.lastFMAPIKey.isEmpty, !self.lastFMSharedSecret.isEmpty
        else { return nil }
        return LastFMCredentials(apiKey: self.lastFMAPIKey, secret: self.lastFMSharedSecret, sessionKey: session)
    }

    /// Step 1: fetch a request token and open Last.fm so the user can approve GlassMusic.
    func beginLastFMAuthorization() async {
        let apiKey = self.lastFMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = self.lastFMSharedSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty, !secret.isEmpty else {
            self.lastScrobbleStatus = "Enter your Last.fm API key and shared secret first."
            return
        }
        let creds = LastFMCredentials(apiKey: apiKey, secret: secret, sessionKey: nil)
        guard let json = await Self.lastFMCall(method: "auth.getToken", params: [:], creds: creds, httpGET: true),
              let token = json["token"] as? String,
              var components = URLComponents(string: "https://www.last.fm/api/auth/")
        else {
            self.lastScrobbleStatus = "Couldn't reach Last.fm. Check the API key and secret."
            return
        }
        components.queryItems = [URLQueryItem(name: "api_key", value: apiKey), URLQueryItem(name: "token", value: token)]
        self.lastFMPendingToken = token
        self.isAwaitingLastFMApproval = true
        self.lastScrobbleStatus = "Approve GlassMusic in your browser, then click \"Finish Connecting\"."
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    /// Step 2: exchange the approved token for a permanent session key.
    func completeLastFMAuthorization() async {
        guard let token = self.lastFMPendingToken else { return }
        let creds = LastFMCredentials(apiKey: self.lastFMAPIKey, secret: self.lastFMSharedSecret, sessionKey: nil)
        guard let json = await Self.lastFMCall(method: "auth.getSession", params: ["token": token], creds: creds, httpGET: true),
              let session = json["session"] as? [String: Any],
              let key = session["key"] as? String
        else {
            self.lastScrobbleStatus = "Last.fm hasn't been approved yet. Approve it in the browser and try again."
            return
        }
        self.lastFMSessionKey = key
        self.lastFMUsername = session["name"] as? String
        self.lastFMPendingToken = nil
        self.isAwaitingLastFMApproval = false
        self.lastFMEnabled = true
        self.lastScrobbleStatus = "Connected to Last.fm as \(self.lastFMUsername ?? "your account")."
    }

    func disconnectLastFM() {
        self.lastFMSessionKey = nil
        self.lastFMUsername = nil
        self.lastFMPendingToken = nil
        self.isAwaitingLastFMApproval = false
    }

    private nonisolated static func lastFMTrackParams(_ song: Song) -> [String: String] {
        var params = ["artist": song.artists.first?.name ?? song.artistsDisplay, "track": song.title]
        if let album = song.album?.title, !album.isEmpty { params["album"] = album }
        if let duration = song.duration, duration > 0 { params["duration"] = String(Int(duration)) }
        return params
    }

    /// Signed Last.fm API call. Returns the decoded JSON, or nil on any error.
    private nonisolated static func lastFMCall(
        method: String,
        params: [String: String],
        creds: LastFMCredentials,
        httpGET: Bool = false
    ) async -> [String: Any]? {
        var all = params
        all["method"] = method
        all["api_key"] = creds.apiKey
        if let sk = creds.sessionKey { all["sk"] = sk }
        let signatureBase = all.keys.sorted().map { "\($0)\(all[$0] ?? "")" }.joined() + creds.secret
        all["api_sig"] = Insecure.MD5.hash(data: Data(signatureBase.utf8)).map { String(format: "%02x", $0) }.joined()
        all["format"] = "json"

        var components = URLComponents(string: "https://ws.audioscrobbler.com/2.0/")
        let items = all.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request: URLRequest
        if httpGET {
            components?.queryItems = items
            guard let url = components?.url else { return nil }
            request = URLRequest(url: url)
        } else {
            guard let url = components?.url else { return nil }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            var body = URLComponents()
            body.queryItems = items
            // URLComponents leaves '+' unescaped, which form decoding would turn into a space.
            request.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil
        else { return nil }
        return json
    }

    @discardableResult
    private nonisolated static func submitListenBrainz(
        song: Song,
        token: String,
        listenType: String,
        listenedAt: Int?
    ) async -> Bool {
        guard let url = URL(string: "https://api.listenbrainz.org/1/submit-listens") else { return false }

        var trackMetadata: [String: Any] = [
            "artist_name": song.artistsDisplay,
            "track_name": song.title,
        ]
        if let albumTitle = song.album?.title, !albumTitle.isEmpty {
            trackMetadata["release_name"] = albumTitle
        }
        if let duration = song.duration, duration > 0 {
            trackMetadata["additional_info"] = ["duration_ms": Int(duration * 1000)]
        }

        var listenPayload: [String: Any] = ["track_metadata": trackMetadata]
        if let listenedAt {
            listenPayload["listened_at"] = listenedAt
        }

        let bodyDict: [String: Any] = [
            "listen_type": listenType,
            "payload": [listenPayload],
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyDict) else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData
        request.timeoutInterval = 10

        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse
        else { return false }
        return (200 ..< 300).contains(http.statusCode)
    }
}
