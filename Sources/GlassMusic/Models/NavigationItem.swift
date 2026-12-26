import Foundation

enum NavigationItem: String, CaseIterable, Identifiable, Hashable, Sendable {
    case search, home, explore
    case history, likedMusic, library, albums, artists, songs, localFiles
    case stats, worldRadio, listenTogether

    var id: String { self.rawValue }

    /// Navigation, grouped by distance rather than headings. Places, not services: every one of
    /// them mixes whatever you have connected.
    static var railGroups: [[NavigationItem]] {
        [[.search, .home, .explore], [.library, .stats], AppEdition.includesYouTube ? [.worldRadio, .listenTogether] : [.worldRadio]]
    }

    /// The tabs inside Library.
    static let libraryTabs: [(value: NavigationItem, title: String)] = [
        (.history, "Recent"), (.likedMusic, "Liked"), (.library, "Playlists"), (.albums, "Albums"),
        (.artists, "Artists"), (.songs, "Songs"), (.localFiles, "Files"),
    ]

    static let libraryStart = NavigationItem.history
    static let defaultItem = NavigationItem.home

    /// The navigation row that stays lit while this destination is open.
    var railItem: NavigationItem {
        switch self {
        case .likedMusic, .history, .localFiles, .albums, .artists, .songs: .library
        default: self
        }
    }

    var railTitle: String {
        switch self {
        case .search: "Search"
        case .home: "Home"
        case .explore: "New"
        case .worldRadio: "Radio"
        case .stats: "Stats"
        case .listenTogether: "Listen Together"
        default: "Library"
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .home: "house.fill"
        case .explore: "sparkles"
        case .worldRadio: "antenna.radiowaves.left.and.right"
        case .stats: "chart.bar.fill"
        case .listenTogether: "person.2.fill"
        default: "square.stack.fill"
        }
    }
}

enum RouteDestination: Hashable, Sendable {
    case playlist(Playlist)
    case album(Album)
    case artist(Artist)
}
