import Foundation

enum InnerTubeParsers {
    // MARK: - Primitive JSON Helpers

    static func runsText(from dict: [String: Any]?) -> String {
        guard let runs = dict?["runs"] as? [[String: Any]] else {
            return (dict?["simpleText"] as? String) ?? ""
        }
        return runs.compactMap { $0["text"] as? String }.joined()
    }

    static func thumbnailURL(from dict: [String: Any]?) -> URL? {
        let thumbnails: [[String: Any]]? =
            (dict?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"]
                .flatMap { ($0 as? [String: Any])?["thumbnails"] as? [[String: Any]] }
            ?? (dict?["thumbnails"] as? [[String: Any]])
            ?? ((dict?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])

        guard let last = thumbnails?.last,
              let urlString = last["url"] as? String
        else { return nil }
        let normalized = urlString.hasPrefix("//") ? "https:\(urlString)" : urlString
        return URL(string: normalized)
    }

    static func parseDuration(_ text: String) -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        switch parts.count {
        case 2:
            return TimeInterval(parts[0] * 60 + parts[1])
        case 3:
            return TimeInterval(parts[0] * 3600 + parts[1] * 60 + parts[2])
        default:
            return nil
        }
    }

    static func browseEndpoint(from dict: [String: Any]?) -> (browseId: String, pageType: String?)? {
        guard let nav = dict?["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String
        else { return nil }
        let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
        return (browseId, pageType)
    }

    static func watchVideoId(from dict: [String: Any]?) -> String? {
        if let nav = dict?["navigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let videoId = watch["videoId"] as? String
        {
            return videoId
        }
        if let overlay = dict?["overlay"] as? [String: Any],
           let playRenderer = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = playRenderer["content"] as? [String: Any],
           let playButton = content["musicPlayButtonRenderer"] as? [String: Any],
           let nav = playButton["playNavigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let videoId = watch["videoId"] as? String
        {
            return videoId
        }
        if let flexColumns = dict?["flexColumns"] as? [[String: Any]],
           let firstCol = flexColumns.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
           let text = firstCol["text"] as? [String: Any],
           let runs = text["runs"] as? [[String: Any]]
        {
            for run in runs {
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let watch = nav["watchEndpoint"] as? [String: Any],
                   let videoId = watch["videoId"] as? String
                {
                    return videoId
                }
            }
        }
        return nil
    }

    // MARK: - Home / Explore Parsing

    static func parseHome(_ data: Data) -> HomeResponse {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return HomeResponse(sections: [], continuationToken: nil)
        }

        var sections: [HomeSection] = []
        var continuationToken: String?

        if let contents = json["contents"] as? [String: Any],
           let singleColumn = contents["singleColumnBrowseResultsRenderer"] as? [String: Any],
           let tabs = singleColumn["tabs"] as? [[String: Any]],
           let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
           let tabContent = firstTab["content"] as? [String: Any],
           let sectionList = tabContent["sectionListRenderer"] as? [String: Any]
        {
            if let sectionContents = sectionList["contents"] as? [[String: Any]] {
                sections = self.parseSectionListContents(sectionContents)
            }
            if let continuations = sectionList["continuations"] as? [[String: Any]],
               let next = continuations.first?["nextContinuationData"] as? [String: Any]
            {
                continuationToken = next["continuation"] as? String
            }
        }

        return HomeResponse(sections: sections, continuationToken: continuationToken)
    }

    static func parseHomeContinuation(_ data: Data) -> HomeResponse {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let continuationContents = json["continuationContents"] as? [String: Any]
        else {
            return HomeResponse(sections: [], continuationToken: nil)
        }

        var sections: [HomeSection] = []
        var token: String?

        if let sectionList = continuationContents["sectionListContinuation"] as? [String: Any] {
            let sectionContents = (sectionList["contents"] as? [[String: Any]]) ?? []
            sections.append(contentsOf: self.parseSectionListContents(sectionContents))
            let continuations = sectionList["continuations"] as? [[String: Any]]
            token = (continuations?.first?["nextContinuationData"] as? [String: Any])?["continuation"] as? String
        }

        if let shelfContinuation = continuationContents["musicShelfContinuation"] as? [String: Any] {
            sections.append(contentsOf: self.parseSectionListContents([["musicShelfRenderer": shelfContinuation]]))
            if token == nil {
                let continuations = shelfContinuation["continuations"] as? [[String: Any]]
                token = (continuations?.first?["nextContinuationData"] as? [String: Any])?["continuation"] as? String
            }
        }

        return HomeResponse(sections: sections, continuationToken: token)
    }

    private static func parseSectionListContents(_ contents: [[String: Any]]) -> [HomeSection] {
        var sections: [HomeSection] = []
        for entry in contents {
            if let carousel = entry["musicCarouselShelfRenderer"] as? [String: Any] {
                let header = (carousel["header"] as? [String: Any])?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                let title = self.runsText(from: header?["title"] as? [String: Any])
                let subtitle = self.runsText(from: header?["strapline"] as? [String: Any])
                let rawItems = (carousel["contents"] as? [[String: Any]]) ?? []
                let items = rawItems.compactMap { self.parseHomeItem(from: $0) }
                if !items.isEmpty {
                    let isQuickPicks = title.localizedCaseInsensitiveContains("quick picks")
                    sections.append(HomeSection(
                        id: "carousel-\(title)-\(sections.count)",
                        title: title.isEmpty ? "Recommended" : title,
                        subtitle: subtitle.isEmpty ? nil : subtitle,
                        items: items,
                        isQuickPicks: isQuickPicks
                    ))
                }
            } else if let shelf = entry["musicShelfRenderer"] as? [String: Any] {
                let title = self.runsText(from: shelf["title"] as? [String: Any])
                let rawItems = (shelf["contents"] as? [[String: Any]]) ?? []
                let items = rawItems.compactMap { self.parseHomeItem(from: $0) }
                if !items.isEmpty {
                    sections.append(HomeSection(
                        id: "shelf-\(title)-\(sections.count)",
                        title: title.isEmpty ? "Tracks" : title,
                        items: items,
                        isQuickPicks: true
                    ))
                }
            } else if let grid = entry["gridRenderer"] as? [String: Any] {
                let header = (grid["header"] as? [String: Any])?["gridHeaderRenderer"] as? [String: Any]
                let title = self.runsText(from: header?["title"] as? [String: Any])
                let rawItems = (grid["items"] as? [[String: Any]]) ?? []
                let items = rawItems.compactMap { self.parseHomeItem(from: $0) }
                if !items.isEmpty {
                    sections.append(HomeSection(
                        id: "grid-\(title)-\(sections.count)",
                        title: title.isEmpty ? "Browse" : title,
                        items: items
                    ))
                }
            }
        }
        return sections
    }

    static func parseHomeItem(from container: [String: Any]) -> HomeItem? {
        if let twoRow = container["musicTwoRowItemRenderer"] as? [String: Any] {
            return self.parseTwoRowItem(twoRow)
        }
        if let responsive = container["musicResponsiveListItemRenderer"] as? [String: Any] {
            if let song = self.parseSong(fromResponsiveItem: responsive) {
                return .song(song)
            }
            if let browse = self.browseEndpoint(from: responsive) {
                let title = self.flexColumnText(responsive, index: 0)
                let subtitle = self.flexColumnText(responsive, index: 1)
                let thumb = self.thumbnailURL(from: responsive["thumbnail"] as? [String: Any])
                if browse.pageType == "MUSIC_PAGE_TYPE_ALBUM" || browse.browseId.hasPrefix("MPRE") {
                    return .album(Album(id: browse.browseId, title: title, artists: [ArtistRef(id: nil, name: subtitle)], thumbnailURL: thumb))
                } else if browse.pageType == "MUSIC_PAGE_TYPE_ARTIST" || browse.browseId.hasPrefix("UC") {
                    return .artist(Artist(id: browse.browseId, name: title, subtitle: subtitle, thumbnailURL: thumb))
                } else {
                    return .playlist(Playlist(id: browse.browseId, title: title, subtitle: subtitle, thumbnailURL: thumb))
                }
            }
        }
        return nil
    }

    private static func parseTwoRowItem(_ renderer: [String: Any]) -> HomeItem? {
        let title = self.runsText(from: renderer["title"] as? [String: Any])
        guard !title.isEmpty else { return nil }
        let subtitle = self.runsText(from: renderer["subtitle"] as? [String: Any])
        let thumb = self.thumbnailURL(from: renderer["thumbnailRenderer"] as? [String: Any])

        if let videoId = self.watchVideoId(from: renderer),
           self.browseEndpoint(from: renderer) == nil
        {
            let artists = self.extractArtists(fromRunsDict: renderer["subtitle"] as? [String: Any])
            return .song(Song(
                videoId: videoId,
                title: title,
                artists: artists.isEmpty ? [ArtistRef(id: nil, name: subtitle)] : artists,
                thumbnailURL: thumb
            ))
        }

        if let browse = self.browseEndpoint(from: renderer) {
            let pageType = browse.pageType ?? ""
            if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browse.browseId.hasPrefix("MPRE") {
                let artists = self.extractArtists(fromRunsDict: renderer["subtitle"] as? [String: Any])
                return .album(Album(
                    id: browse.browseId,
                    title: title,
                    artists: artists.isEmpty ? [ArtistRef(id: nil, name: subtitle)] : artists,
                    thumbnailURL: thumb
                ))
            } else if pageType == "MUSIC_PAGE_TYPE_ARTIST" || browse.browseId.hasPrefix("UC") {
                return .artist(Artist(id: browse.browseId, name: title, subtitle: subtitle, thumbnailURL: thumb))
            } else {
                return .playlist(Playlist(id: browse.browseId, title: title, subtitle: subtitle, thumbnailURL: thumb))
            }
        }

        return nil
    }

    // MARK: - Song & Flex Column Helpers

    static func flexColumnText(_ renderer: [String: Any], index: Int) -> String {
        guard let flexColumns = renderer["flexColumns"] as? [[String: Any]],
              index < flexColumns.count,
              let col = flexColumns[index]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any]
        else { return "" }
        return self.runsText(from: col["text"] as? [String: Any])
    }

    static func extractArtists(fromRunsDict dict: [String: Any]?) -> [ArtistRef] {
        guard let runs = dict?["runs"] as? [[String: Any]] else { return [] }
        var artists: [ArtistRef] = []
        for run in runs {
            guard let text = run["text"] as? String else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "•" || trimmed == "," || trimmed == "&" { continue }
            if let nav = run["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any],
               let browseId = browse["browseId"] as? String
            {
                let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
                if pageType == "MUSIC_PAGE_TYPE_ARTIST" || browseId.hasPrefix("UC") || browseId.hasPrefix("MPLAUC") {
                    artists.append(ArtistRef(id: browseId, name: trimmed))
                }
            }
        }
        return artists
    }

    static func parseSong(fromResponsiveItem renderer: [String: Any], fallbackThumbnail: URL? = nil) -> Song? {
        let videoId = self.watchVideoId(from: renderer)
            ?? (renderer["playlistItemData"] as? [String: Any])?["videoId"] as? String
        guard let videoId, !videoId.isEmpty else { return nil }

        let title = self.flexColumnText(renderer, index: 0)
        guard !title.isEmpty else { return nil }

        var artists: [ArtistRef] = []
        var album: AlbumRef?
        var duration: TimeInterval?

        if let flexColumns = renderer["flexColumns"] as? [[String: Any]],
           flexColumns.count > 1,
           let col1 = flexColumns[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
           let textDict = col1["text"] as? [String: Any],
           let runs = textDict["runs"] as? [[String: Any]]
        {
            for run in runs {
                guard let text = run["text"] as? String else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == "•" || trimmed == "," || trimmed == "&" { continue }
                if let parsedDuration = self.parseDuration(trimmed) {
                    duration = parsedDuration
                    continue
                }
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let browse = nav["browseEndpoint"] as? [String: Any],
                   let browseId = browse["browseId"] as? String
                {
                    let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
                    if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browseId.hasPrefix("MPRE") {
                        album = AlbumRef(id: browseId, title: trimmed)
                    } else if pageType?.contains("ARTIST") == true || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" || browseId.hasPrefix("UC") || browseId.hasPrefix("MPLAUC") {
                        artists.append(ArtistRef(id: browseId.hasPrefix("MPLAUC") ? String(browseId.dropFirst(4)) : browseId, name: trimmed))
                    }
                } else if artists.isEmpty,
                          !["Song", "Video", "Single", "EP"].contains(trimmed),
                          !trimmed.hasSuffix("views"),
                          !trimmed.hasSuffix("plays")
                {
                    artists.append(ArtistRef(id: nil, name: trimmed))
                }
            }
        }

        if let fixedColumns = renderer["fixedColumns"] as? [[String: Any]],
           let firstFixed = fixedColumns.first?["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any]
        {
            let fixedText = self.runsText(from: firstFixed["text"] as? [String: Any])
            if let parsed = self.parseDuration(fixedText) {
                duration = parsed
            }
        }

        let thumb = self.thumbnailURL(from: renderer["thumbnail"] as? [String: Any]) ?? fallbackThumbnail

        return Song(
            videoId: videoId,
            title: title,
            artists: artists,
            album: album,
            duration: duration,
            thumbnailURL: thumb
        )
    }

    // MARK: - Search & Suggestions Parsing

    static func parseSearchSuggestions(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["contents"] as? [[String: Any]]
        else { return [] }

        var suggestions: [String] = []
        for section in contents {
            guard let renderer = section["searchSuggestionsSectionRenderer"] as? [String: Any],
                  let items = renderer["contents"] as? [[String: Any]]
            else { continue }

            for item in items {
                if let suggestionRenderer = item["searchSuggestionRenderer"] as? [String: Any] {
                    let text = self.runsText(from: suggestionRenderer["suggestion"] as? [String: Any])
                    if !text.isEmpty, !suggestions.contains(text) {
                        suggestions.append(text)
                    }
                } else if let historyRenderer = item["historySuggestionRenderer"] as? [String: Any] {
                    let text = self.runsText(from: historyRenderer["suggestion"] as? [String: Any])
                    if !text.isEmpty, !suggestions.contains(text) {
                        suggestions.append(text)
                    }
                }
            }
        }
        return suggestions
    }

    static func parseSearch(_ data: Data) -> SearchResponse {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["contents"] as? [String: Any]
        else {
            return SearchResponse(songs: [], albums: [], artists: [], playlists: [])
        }

        var sectionContents: [[String: Any]] = []
        if let directSectionList = contents["sectionListRenderer"] as? [String: Any],
           let directContents = directSectionList["contents"] as? [[String: Any]]
        {
            sectionContents = directContents
        } else if let tabbed = contents["tabbedSearchResultsRenderer"] as? [String: Any],
                  let tabs = tabbed["tabs"] as? [[String: Any]],
                  let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
                  let tabContent = firstTab["content"] as? [String: Any],
                  let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
                  let tabbedContents = sectionList["contents"] as? [[String: Any]]
        {
            sectionContents = tabbedContents
        }

        guard !sectionContents.isEmpty else {
            return SearchResponse(songs: [], albums: [], artists: [], playlists: [])
        }

        var songs: [Song] = []
        var albums: [Album] = []
        var artists: [Artist] = []
        var playlists: [Playlist] = []

        for entry in sectionContents {
            if let card = entry["musicCardShelfRenderer"] as? [String: Any] {
                if let videoId = self.watchVideoId(from: ["navigationEndpoint": card["onTap"] ?? [:]]) {
                    let title = self.runsText(from: card["title"] as? [String: Any])
                    let thumb = self.thumbnailURL(from: card["thumbnail"] as? [String: Any])
                    if !title.isEmpty {
                        // “Song • The Weeknd • 3:51”: the linked part is the artist, the clock is the length.
                        let runs = (card["subtitle"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
                        songs.append(Song(videoId: videoId, title: title, artists: self.extractArtists(fromRunsDict: card["subtitle"] as? [String: Any]),
                                          duration: runs.compactMap { ($0["text"] as? String).flatMap(self.parseDuration) }.last, thumbnailURL: thumb))
                    }
                } else if let nav = card["onTap"] as? [String: Any],
                          let browse = nav["browseEndpoint"] as? [String: Any],
                          let browseId = browse["browseId"] as? String
                {
                    let title = self.runsText(from: card["title"] as? [String: Any])
                    let subtitle = self.runsText(from: card["subtitle"] as? [String: Any])
                    let thumb = self.thumbnailURL(from: card["thumbnail"] as? [String: Any])
                    if browseId.hasPrefix("UC") {
                        artists.append(Artist(id: browseId, name: title, subtitle: subtitle, thumbnailURL: thumb))
                    } else if browseId.hasPrefix("MPRE") {
                        albums.append(Album(id: browseId, title: title, artists: self.extractArtists(fromRunsDict: card["subtitle"] as? [String: Any]), thumbnailURL: thumb))
                    } else {
                        playlists.append(Playlist(id: browseId, title: title, subtitle: subtitle, thumbnailURL: thumb))
                    }
                }
                if let cardContents = card["contents"] as? [[String: Any]] {
                    let firstNew = songs.count
                    // Songs inside an artist's card don't repeat the artist's name, so it is added back.
                    defer {
                        if let endpoint = (card["onTap"] as? [String: Any])?["browseEndpoint"] as? [String: Any],
                           let id = endpoint["browseId"] as? String, id.hasPrefix("UC")
                        {
                            let name = self.runsText(from: card["title"] as? [String: Any])
                            for index in firstNew ..< songs.count where songs[index].artistName == nil && !name.isEmpty {
                                songs[index] = songs[index].by(ArtistRef(id: id, name: name))
                            }
                        }
                    }
                    for subItem in cardContents {
                        guard let responsive = subItem["musicResponsiveListItemRenderer"] as? [String: Any] else { continue }
                        self.appendSearchResponsiveItem(responsive, songs: &songs, albums: &albums, artists: &artists, playlists: &playlists)
                    }
                }
            } else if let itemSection = entry["itemSectionRenderer"] as? [String: Any],
                      let itemContents = itemSection["contents"] as? [[String: Any]]
            {
                for subItem in itemContents {
                    if let shelf = subItem["musicShelfRenderer"] as? [String: Any],
                       let shelfContents = shelf["contents"] as? [[String: Any]]
                    {
                        for item in shelfContents {
                            guard let responsive = item["musicResponsiveListItemRenderer"] as? [String: Any] else { continue }
                            self.appendSearchResponsiveItem(responsive, songs: &songs, albums: &albums, artists: &artists, playlists: &playlists)
                        }
                    } else if let responsive = subItem["musicResponsiveListItemRenderer"] as? [String: Any] {
                        self.appendSearchResponsiveItem(responsive, songs: &songs, albums: &albums, artists: &artists, playlists: &playlists)
                    }
                }
            }

            guard let shelf = entry["musicShelfRenderer"] as? [String: Any],
                  let shelfContents = shelf["contents"] as? [[String: Any]]
            else { continue }

            for item in shelfContents {
                guard let responsive = item["musicResponsiveListItemRenderer"] as? [String: Any] else { continue }
                self.appendSearchResponsiveItem(responsive, songs: &songs, albums: &albums, artists: &artists, playlists: &playlists)
            }
        }

        return SearchResponse(songs: songs, albums: albums, artists: artists, playlists: playlists)
    }

    private static func appendSearchResponsiveItem(
        _ responsive: [String: Any],
        songs: inout [Song],
        albums: inout [Album],
        artists: inout [Artist],
        playlists: inout [Playlist]
    ) {
        if let song = self.parseSong(fromResponsiveItem: responsive) {
            songs.append(song)
        } else if let browse = self.browseEndpoint(from: responsive)
            ?? self.firstFlexColumnBrowseEndpoint(from: responsive)
        {
            let title = self.flexColumnText(responsive, index: 0)
            let subtitle = self.flexColumnText(responsive, index: 1)
            let thumb = self.thumbnailURL(from: responsive["thumbnail"] as? [String: Any])
            let pageType = browse.pageType ?? ""
            if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browse.browseId.hasPrefix("MPRE") {
                albums.append(Album(id: browse.browseId, title: title, artists: [ArtistRef(id: nil, name: subtitle)], thumbnailURL: thumb))
            } else if pageType == "MUSIC_PAGE_TYPE_ARTIST" || browse.browseId.hasPrefix("UC") {
                artists.append(Artist(id: browse.browseId, name: title, subtitle: subtitle, thumbnailURL: thumb))
            } else {
                playlists.append(Playlist(id: browse.browseId, title: title, subtitle: subtitle, thumbnailURL: thumb))
            }
        }
    }

    private static func firstFlexColumnBrowseEndpoint(from renderer: [String: Any]) -> (browseId: String, pageType: String?)? {
        guard let flexColumns = renderer["flexColumns"] as? [[String: Any]],
              let firstCol = flexColumns.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = firstCol["text"] as? [String: Any],
              let runs = text["runs"] as? [[String: Any]]
        else { return nil }
        for run in runs {
            if let endpoint = self.browseEndpoint(from: run) {
                return endpoint
            }
        }
        return nil
    }

    // MARK: - Library Playlists Parsing

    static func parseLibraryPlaylists(_ data: Data) -> [Playlist] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var playlists: [Playlist] = []
        var seenIds = Set<String>()
        self.collectLibraryPlaylists(in: json, into: &playlists, seenIds: &seenIds)
        return playlists
    }

    private static func collectLibraryPlaylists(
        in node: Any,
        into playlists: inout [Playlist],
        seenIds: inout Set<String>
    ) {
        if let dict = node as? [String: Any] {
            if let twoRow = dict["musicTwoRowItemRenderer"] as? [String: Any],
               case let .playlist(playlist) = self.parseTwoRowItem(twoRow),
               !seenIds.contains(playlist.id),
               !playlist.id.hasPrefix("FEmusic")
            {
                seenIds.insert(playlist.id)
                playlists.append(playlist)
                return
            }
            if let responsive = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let browse = self.browseEndpoint(from: responsive),
               !seenIds.contains(browse.browseId),
               !browse.browseId.hasPrefix("FEmusic"),
               browse.pageType == "MUSIC_PAGE_TYPE_PLAYLIST" || browse.browseId.hasPrefix("VL")
            {
                let title = self.flexColumnText(responsive, index: 0)
                let subtitle = self.flexColumnText(responsive, index: 1)
                let thumb = self.thumbnailURL(from: responsive["thumbnail"] as? [String: Any])
                if !title.isEmpty {
                    seenIds.insert(browse.browseId)
                    playlists.append(Playlist(id: browse.browseId, title: title, subtitle: subtitle, thumbnailURL: thumb))
                }
                return
            }
            for value in dict.values {
                self.collectLibraryPlaylists(in: value, into: &playlists, seenIds: &seenIds)
            }
        } else if let array = node as? [Any] {
            for item in array {
                self.collectLibraryPlaylists(in: item, into: &playlists, seenIds: &seenIds)
            }
        }
    }

    // MARK: - Playlist / Album Detail Parsing

    static func parsePlaylistOrAlbum(_ data: Data, fallbackId: String, fallbackTitle: String) -> Playlist {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Playlist(id: fallbackId, title: fallbackTitle)
        }

        var title = fallbackTitle
        var subtitle: String?
        var thumbnailURL: URL?
        var songs: [Song] = []

        if let header = json["header"] as? [String: Any] {
            if let detailHeader = header["musicDetailHeaderRenderer"] as? [String: Any] {
                let parsedTitle = self.runsText(from: detailHeader["title"] as? [String: Any])
                if !parsedTitle.isEmpty { title = parsedTitle }
                let sub = self.runsText(from: detailHeader["subtitle"] as? [String: Any])
                if !sub.isEmpty { subtitle = sub }
                thumbnailURL = self.thumbnailURL(from: detailHeader["thumbnail"] as? [String: Any])
            }
        }

        if let contents = json["contents"] as? [String: Any],
           let twoColumn = contents["twoColumnBrowseResultsRenderer"] as? [String: Any]
        {
            if let tabs = twoColumn["tabs"] as? [[String: Any]],
               let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
               let tabContent = firstTab["content"] as? [String: Any],
               let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
               let sectionContents = sectionList["contents"] as? [[String: Any]]
            {
                for section in sectionContents {
                    if let responsiveHeader = section["musicResponsiveHeaderRenderer"] as? [String: Any] {
                        let parsedTitle = self.runsText(from: responsiveHeader["title"] as? [String: Any])
                        if !parsedTitle.isEmpty { title = parsedTitle }
                        let sub = self.runsText(from: responsiveHeader["subtitle"] as? [String: Any])
                        if !sub.isEmpty { subtitle = sub }
                        if thumbnailURL == nil {
                            thumbnailURL = self.thumbnailURL(from: responsiveHeader["thumbnail"] as? [String: Any])
                        }
                    }
                }
            }

            if let secondary = twoColumn["secondaryContents"] as? [String: Any],
               let sectionList = secondary["sectionListRenderer"] as? [String: Any],
               let sectionContents = sectionList["contents"] as? [[String: Any]]
            {
                for section in sectionContents {
                    let shelf = (section["musicPlaylistShelfRenderer"] as? [String: Any])
                        ?? (section["musicShelfRenderer"] as? [String: Any])
                    if let shelfContents = shelf?["contents"] as? [[String: Any]] {
                        songs.append(contentsOf: shelfContents.compactMap { item in
                            guard let responsive = item["musicResponsiveListItemRenderer"] as? [String: Any] else { return nil }
                            return self.parseSong(fromResponsiveItem: responsive, fallbackThumbnail: thumbnailURL)
                        })
                    }
                }
            }
        } else if let contents = json["contents"] as? [String: Any],
                  let singleColumn = contents["singleColumnBrowseResultsRenderer"] as? [String: Any],
                  let tabs = singleColumn["tabs"] as? [[String: Any]],
                  let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
                  let tabContent = firstTab["content"] as? [String: Any],
                  let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
                  let sectionContents = sectionList["contents"] as? [[String: Any]]
        {
            for section in sectionContents {
                let shelf = (section["musicPlaylistShelfRenderer"] as? [String: Any])
                    ?? (section["musicShelfRenderer"] as? [String: Any])
                if let shelfContents = shelf?["contents"] as? [[String: Any]] {
                    songs.append(contentsOf: shelfContents.compactMap { item in
                        guard let responsive = item["musicResponsiveListItemRenderer"] as? [String: Any] else { return nil }
                        return self.parseSong(fromResponsiveItem: responsive, fallbackThumbnail: thumbnailURL)
                    })
                }
            }
        }

        if songs.isEmpty {
            var seenVideoIds = Set<String>()
            self.collectSongsRecursively(in: json, fallbackThumbnail: thumbnailURL, into: &songs, seen: &seenVideoIds)
        }

        return Playlist(
            id: fallbackId,
            title: title,
            subtitle: subtitle,
            thumbnailURL: thumbnailURL,
            trackCount: songs.count,
            songs: songs
        )
    }

    private static func collectSongsRecursively(
        in node: Any,
        fallbackThumbnail: URL?,
        into songs: inout [Song],
        seen: inout Set<String>
    ) {
        if let dict = node as? [String: Any] {
            if let responsive = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let song = self.parseSong(fromResponsiveItem: responsive, fallbackThumbnail: fallbackThumbnail),
               seen.insert(song.videoId).inserted
            {
                songs.append(song)
                return
            }
            for value in dict.values {
                self.collectSongsRecursively(in: value, fallbackThumbnail: fallbackThumbnail, into: &songs, seen: &seen)
            }
        } else if let array = node as? [Any] {
            for item in array {
                self.collectSongsRecursively(in: item, fallbackThumbnail: fallbackThumbnail, into: &songs, seen: &seen)
            }
        }
    }

    // MARK: - Artist Detail Parsing

    static func parseArtist(_ data: Data, fallbackId: String, fallbackName: String) -> Artist {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Artist(id: fallbackId, name: fallbackName)
        }

        var name = fallbackName
        var description: String?
        var thumbnailURL: URL?
        var topSongs: [Song] = []
        var albums: [Album] = []
        var playlists: [Playlist] = []

        if let header = json["header"] as? [String: Any],
           let immersive = header["musicImmersiveHeaderRenderer"] as? [String: Any]
        {
            let parsedName = self.runsText(from: immersive["title"] as? [String: Any])
            if !parsedName.isEmpty { name = parsedName }
            let desc = self.runsText(from: immersive["description"] as? [String: Any])
            if !desc.isEmpty { description = desc }
            thumbnailURL = self.thumbnailURL(from: immersive["thumbnail"] as? [String: Any])
        }

        if let contents = json["contents"] as? [String: Any],
           let singleColumn = contents["singleColumnBrowseResultsRenderer"] as? [String: Any],
           let tabs = singleColumn["tabs"] as? [[String: Any]],
           let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
           let tabContent = firstTab["content"] as? [String: Any],
           let sectionList = tabContent["sectionListRenderer"] as? [String: Any],
           let sectionContents = sectionList["contents"] as? [[String: Any]]
        {
            for section in sectionContents {
                if let shelf = section["musicShelfRenderer"] as? [String: Any],
                   let shelfContents = shelf["contents"] as? [[String: Any]]
                {
                    topSongs.append(contentsOf: shelfContents.compactMap { item in
                        guard let responsive = item["musicResponsiveListItemRenderer"] as? [String: Any] else { return nil }
                        return self.parseSong(fromResponsiveItem: responsive)
                    })
                } else if let carousel = section["musicCarouselShelfRenderer"] as? [String: Any],
                          let carouselContents = carousel["contents"] as? [[String: Any]]
                {
                    for item in carouselContents {
                        guard let homeItem = self.parseHomeItem(from: item) else { continue }
                        switch homeItem {
                        case let .album(album): albums.append(album)
                        case let .playlist(playlist): playlists.append(playlist)
                        default: break
                        }
                    }
                }
            }
        }

        return Artist(
            id: fallbackId,
            name: name,
            description: description,
            thumbnailURL: thumbnailURL,
            topSongs: topSongs,
            albums: albums,
            playlists: playlists
        )
    }

    // MARK: - Lyrics Parsing

    static func extractLyricsBrowseId(fromNextData data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["contents"] as? [String: Any],
              let watchNext = contents["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any],
              let tabbed = watchNext["tabbedRenderer"] as? [String: Any],
              let watchTabs = tabbed["watchNextTabbedResultsRenderer"] as? [String: Any],
              let tabs = watchTabs["tabs"] as? [[String: Any]]
        else { return nil }

        for tab in tabs {
            guard let tabRenderer = tab["tabRenderer"] as? [String: Any],
                  let endpoint = tabRenderer["endpoint"] as? [String: Any],
                  let browse = endpoint["browseEndpoint"] as? [String: Any],
                  let browseId = browse["browseId"] as? String,
                  browseId.hasPrefix("MPLYt")
            else { continue }
            return browseId
        }
        return nil
    }

    static func parseLyrics(_ data: Data) -> LyricsResult? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["contents"] as? [String: Any],
              let sectionList = contents["sectionListRenderer"] as? [String: Any],
              let sectionContents = sectionList["contents"] as? [[String: Any]]
        else { return nil }

        for section in sectionContents {
            if let desc = section["musicDescriptionShelfRenderer"] as? [String: Any] {
                let text = self.runsText(from: desc["description"] as? [String: Any])
                let footer = self.runsText(from: desc["footer"] as? [String: Any])
                if !text.isEmpty {
                    return LyricsResult(
                        text: text,
                        source: footer.isEmpty ? nil : footer,
                        timedLines: []
                    )
                }
            }
            if let timedContainer = section["elementRenderer"] as? [String: Any] {
                _ = timedContainer
            }
        }
        return nil
    }

    // MARK: - Up Next / Radio Queue Parsing

    static func parseUpNextQueue(fromNextData data: Data) -> [Song] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["contents"] as? [String: Any],
              let watchNext = contents["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any],
              let tabbed = watchNext["tabbedRenderer"] as? [String: Any],
              let watchTabs = tabbed["watchNextTabbedResultsRenderer"] as? [String: Any],
              let tabs = watchTabs["tabs"] as? [[String: Any]],
              let firstTab = tabs.first?["tabRenderer"] as? [String: Any],
              let tabContent = firstTab["content"] as? [String: Any],
              let musicQueue = tabContent["musicQueueRenderer"] as? [String: Any],
              let queueContent = musicQueue["content"] as? [String: Any],
              let playlistPanel = queueContent["playlistPanelRenderer"] as? [String: Any],
              let panelContents = playlistPanel["contents"] as? [[String: Any]]
        else { return [] }

        return panelContents.compactMap { entry in
            guard let item = entry["playlistPanelVideoRenderer"] as? [String: Any],
                  let videoId = item["videoId"] as? String
            else { return nil }
            let title = self.runsText(from: item["title"] as? [String: Any])
            guard !title.isEmpty else { return nil }
            let artists = self.extractArtists(fromRunsDict: item["longBylineText"] as? [String: Any])
            let shortArtist = self.runsText(from: item["shortBylineText"] as? [String: Any])
            let durationText = self.runsText(from: item["lengthText"] as? [String: Any])
            let thumb = self.thumbnailURL(from: item["thumbnail"] as? [String: Any])
            return Song(
                videoId: videoId,
                title: title,
                artists: artists.isEmpty ? [ArtistRef(id: nil, name: shortArtist)] : artists,
                duration: self.parseDuration(durationText),
                thumbnailURL: thumb
            )
        }
    }
}
