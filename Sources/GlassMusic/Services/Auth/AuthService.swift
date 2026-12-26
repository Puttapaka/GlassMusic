import Foundation
import Observation
import WebKit

@MainActor
@Observable
final class AuthService {
    enum State: Equatable {
        case checking
        case loggedOut
        case loggedIn(sapisid: String)

        var isLoggedIn: Bool {
            if case .loggedIn = self { return true }
            return false
        }
    }

    private(set) var state: State = .checking
    private(set) var cookies: [HTTPCookie] = []

    var sapisid: String? {
        if case let .loggedIn(sapisid) = self.state {
            return sapisid
        }
        return nil
    }

    var isLoggedIn: Bool {
        self.state.isLoggedIn
    }

    func refreshSessionFromWebKit() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let allCookies = await store.allCookies()
        let ytCookies = allCookies.filter { cookie in
            cookie.domain.contains("youtube.com") || cookie.domain.contains("google.com")
        }
        self.cookies = ytCookies

        let now = Date()
        let live = ytCookies.filter { ($0.expiresDate ?? .distantFuture) > now }
        // Prefer the youtube.com copy: it's the one music.youtube.com actually sends.
        let byPreference = live.sorted { a, _ in a.domain.contains("youtube.com") }
        let sapisidCookie = byPreference.first(where: { $0.name == "SAPISID" })
            ?? byPreference.first(where: { $0.name == "__Secure-3PAPISID" })
            ?? byPreference.first(where: { $0.name == "__Secure-1PAPISID" })

        if let value = sapisidCookie?.value, !value.isEmpty {
            self.state = .loggedIn(sapisid: value)
        } else {
            self.state = .loggedOut
        }
    }

    func cookieHeader() async -> String? {
        await self.refreshSessionFromWebKit()
        // Send what a browser would send to music.youtube.com: youtube.com cookies only,
        // unexpired, one value per name. Mixing in google.com copies produced duplicate
        // names (SAPISID, SID…) that YouTube rejects on write requests.
        let now = Date()
        var seen = Set<String>()
        let relevant = self.cookies
            .filter { $0.domain.hasSuffix("youtube.com") && ($0.expiresDate ?? .distantFuture) > now }
            .sorted { $0.domain.count > $1.domain.count }
            .filter { seen.insert($0.name).inserted }
        guard !relevant.isEmpty else { return nil }
        return relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func signOut() async {
        let dataStore = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types)
        for record in records where record.displayName.contains("youtube") || record.displayName.contains("google") {
            await dataStore.removeData(ofTypes: types, for: [record])
        }
        self.cookies = []
        self.state = .loggedOut
    }
}
