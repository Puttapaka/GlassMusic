import Foundation
import Network
import Observation

/// Tracks network reachability and YouTube sign-in expiry so the UI can show a banner
/// instead of failing silently.
@MainActor
@Observable
final class ConnectivityMonitor {
    static let shared = ConnectivityMonitor()

    private(set) var isOnline = true
    var authExpired = false

    private let monitor = NWPathMonitor()
    private var authObserver: NSObjectProtocol?

    private init() {
        self.monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in
                ConnectivityMonitor.shared.isOnline = online
            }
        }
        self.monitor.start(queue: DispatchQueue(label: "com.glassmusic.connectivity"))
        self.authObserver = NotificationCenter.default.addObserver(
            forName: .glassMusicAuthExpired, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                ConnectivityMonitor.shared.authExpired = true
            }
        }
    }
}
