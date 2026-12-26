import Foundation

/// Which build this is. See Package.swift (`GLASSMUSIC_APP_STORE=1` defines APP_STORE).
enum AppEdition {
    #if APP_STORE
    static let isAppStore = true
    #else
    static let isAppStore = false
    #endif

    static var includesYouTube: Bool { !self.isAppStore }
}
