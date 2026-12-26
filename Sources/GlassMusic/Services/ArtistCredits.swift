import Foundation
import Observation

/// Who a song is by, and what they look like. Apple Music gives a credit such as
/// “The Chainsmokers & Coldplay” as one piece of text, so the real first artist is looked up
/// once and remembered. Splitting on “&” would tear bands like Simon & Garfunkel apart.
@MainActor
@Observable
final class ArtistCredits {
    static let shared = ArtistCredits()

    struct Credit: Codable, Equatable, Sendable { let name: String; let photo: URL? }

    private static let key = "glassmusic.artistCredits.v1"
    /// By song ID.
    private(set) var credits: [String: Credit]
    @ObservationIgnored private var asked = Set<String>()

    private init() {
        self.credits = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Credit].self, from: $0) } ?? [:]
    }

    func name(for song: Song) -> String { self.credits[song.videoId]?.name ?? Self.written(song) }

    /// The first artist as the service wrote it. Commas always separate people.
    nonisolated static func written(_ song: Song) -> String {
        let name = song.artists.first?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard name != "Unknown Artist" else { return "" }
        guard song.source == .appleMusic else { return name }
        return name.components(separatedBy: ", ").first ?? name
    }

    func photo(for artist: String) -> URL? {
        self.credits.values.first { $0.photo != nil && $0.name.caseInsensitiveCompare(artist) == .orderedSame }?.photo
    }

    func look(up songs: [Song]) async {
        let wanted = songs.filter { $0.source == .appleMusic && !$0.isAppleStation && self.credits[$0.videoId] == nil && self.asked.insert($0.videoId).inserted }
        guard !wanted.isEmpty else { return }
        guard AppleMusicService.shared.isAuthorized else {
            for song in wanted { self.asked.remove(song.videoId) }
            return
        }
        let found = await AppleMusicService.shared.credits(for: wanted.map(\.videoId))
        guard !found.isEmpty else { return }
        self.credits.merge(found) { _, new in new }
        if let data = try? JSONEncoder().encode(self.credits) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
