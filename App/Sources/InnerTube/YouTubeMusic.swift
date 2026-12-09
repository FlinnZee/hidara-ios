import Foundation

/// YouTube Music's pages as hidara's models.
final class YouTubeMusic: @unchecked Sendable {
    let api = InnerTube()
    static let shared = YouTubeMusic()

    private func sections(_ response: JSON) -> [JSON] {
        response.at("contents", "singleColumnBrowseResultsRenderer", "tabs", 0, "tabRenderer", "content",
                    "sectionListRenderer", "contents").arr
    }

    func search(_ query: String, filter: SearchFilter = .all) async throws -> SearchPage {
        let response = try await api.search(query.trimmed, params: filter.params)
        let sections = response.at("contents", "tabbedSearchResultsRenderer", "tabs", 0, "tabRenderer", "content",
                                   "sectionListRenderer", "contents").arr
        var top: MusicItem?
        var shelves: [Shelf] = []
        var loose: [MusicItem] = []
        for section in sections {
            if top == nil {
                top = Parse.cardShelfItem(section)
                loose += section.at("musicCardShelfRenderer", "contents").arr.compactMap { Parse.item($0) }
            }
            if let shelf = Parse.shelf(section) { shelves.append(shelf) }
            loose += section.at("itemSectionRenderer", "contents").arr.compactMap { Parse.item($0) }
        }
        if !loose.isEmpty {
            var seen = Set<String>()
            let unique = loose.filter { seen.insert($0.id).inserted && $0.id != top?.id }
            shelves += groupByKind(unique)
        }
        return SearchPage(top: top, shelves: shelves)
    }

    private func groupByKind(_ items: [MusicItem]) -> [Shelf] {
        let order = ["Songs", "Artists", "Albums", "Videos", "Playlists"]
        var kinds: [String: [MusicItem]] = [:]
        for item in items {
            let kind: String
            switch item {
            case .song(let s): kind = s.isVideo ? "Videos" : "Songs"
            case .album: kind = "Albums"
            case .artist: kind = "Artists"
            case .playlist: kind = "Playlists"
            }
            kinds[kind, default: []].append(item)
        }
        return order.compactMap { k in kinds[k].map { Shelf(title: k, items: $0) } }
    }

    func suggestions(_ input: String) async throws -> Suggestions {
        guard !input.trimmed.isEmpty else { return Suggestions() }
        let response = try await api.suggestions(input)
        var texts: [String] = []
        for s in response.findAll("searchSuggestionRenderer") {
            if let t = s.at("suggestion").text, !texts.contains(t) { texts.append(t) }
        }
        var seen = Set<String>()
        let items = response.findAll("musicResponsiveListItemRenderer")
            .compactMap { Parse.responsiveItem(JSON.wrap("musicResponsiveListItemRenderer", $0)) }
            .filter { seen.insert($0.id).inserted }
        return Suggestions(texts: texts, items: items)
    }

    /// Home: YouTube Music's own shelves, a few pages deep.
    func home(pages: Int = 3) async throws -> [Shelf] {
        let first = try await api.browse("FEmusic_home")
        let list = first.at("contents", "singleColumnBrowseResultsRenderer", "tabs", 0, "tabRenderer", "content", "sectionListRenderer")
        var shelves = list.at("contents").arr.compactMap { Parse.shelf($0) }
        var token = Parse.continuationToken(list)
        for _ in 1..<max(pages, 1) {
            guard let next = token, let more = try? await api.continuation("browse", token: next) else { break }
            let cont = more.at("continuationContents", "sectionListContinuation")
            shelves += cont.at("contents").arr.compactMap { Parse.shelf($0) }
            token = Parse.continuationToken(cont)
        }
        return shelves
    }

    private func category(_ node: JSON) -> Category? {
        let b = node.at("musicNavigationButtonRenderer")
        guard b.exists, let title = b.at("buttonText").text else { return nil }
        let endpoint = b.at("clickCommand", "browseEndpoint")
        guard let id = endpoint.at("browseId").str else { return nil }
        return Category(title: title, browseId: id, params: endpoint.at("params").str,
                        color: b.at("solid", "leftStripeColor").int64.map { UInt32(truncatingIfNeeded: $0) })
    }

    /// Explore: New releases, Charts and Moods as shortcuts, the moods themselves, then shelves.
    func explore() async throws -> ExplorePage {
        let all = sections(try await api.browse("FEmusic_explore"))
        let shortcuts = all.first { $0.at("gridRenderer").exists }?.at("gridRenderer", "items").arr.compactMap(category) ?? []
        let moods = all.flatMap { $0.at("musicCarouselShelfRenderer", "contents").arr.compactMap(category) }
        return ExplorePage(shortcuts: shortcuts, moods: moods, shelves: all.compactMap { Parse.shelf($0) })
    }

    func moodsAndGenres() async throws -> [(String, [Category])] {
        sections(try await api.browse("FEmusic_moods_and_genres")).compactMap { s in
            let grid = s.at("gridRenderer")
            guard grid.exists else { return nil }
            let tiles = grid.at("items").arr.compactMap(category)
            return tiles.isEmpty ? nil : (grid.at("header", "gridHeaderRenderer", "title").text ?? "", tiles)
        }
    }

    func categoryPage(_ browseId: String, params: String?) async throws -> [Shelf] {
        sections(try await api.browse(browseId, params: params)).compactMap { Parse.shelf($0) }
    }

    func album(_ browseId: String) async throws -> AlbumPage {
        let response = try await api.browse(browseId)
        var header = response.find("musicResponsiveHeaderRenderer")
        if !header.exists { header = response.find("musicDetailHeaderRenderer") }
        let title = header.at("title").text ?? ""
        let artists: [ArtistRef] = header.at("straplineTextOne", "runs").arr.compactMap { run in
            guard let name = run.at("text").str?.trimmed, !name.isEmpty, !["&", ",", "•"].contains(name) else { return nil }
            return ArtistRef(name: name, id: run.at("navigationEndpoint", "browseEndpoint", "browseId").str)
        }
        let subtitle = header.at("subtitle").text ?? ""
        let year = subtitle.regexFirst(#"\b((?:19|20)\d{2})\b"#)
        var thumbs = header.at("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails")
        if !thumbs.exists { thumbs = header.find("thumbnails") }
        let cover = Parse.thumbnail(thumbs)
        let album = AlbumItem(id: browseId, title: title, artists: artists, year: year, thumbnail: cover, isSingle: subtitle.hasPrefix("Single"))
        let shelf = response.find("musicShelfRenderer")
        let songs: [Song] = shelf.at("contents").arr.compactMap { Parse.responsiveItem($0)?.song }.map { song in
            var s = song
            if s.artists.isEmpty { s.artists = artists }
            if s.album == nil { s.album = AlbumRef(title: title, id: browseId) }
            if s.thumbnail == nil { s.thumbnail = cover }
            return s
        }
        let description = header.find("musicDescriptionShelfRenderer").at("description").text
        let others: [AlbumItem] = response.findAll("musicCarouselShelfRenderer").flatMap { carousel in
            carousel.at("contents").arr.compactMap { node -> AlbumItem? in
                if case .album(let a)? = Parse.twoRowItem(node) { return a }
                return nil
            }
        }
        return AlbumPage(album: album, songs: songs, description: description, otherVersions: others)
    }

    func artist(_ browseId: String) async throws -> ArtistPage {
        let response = try await api.browse(browseId)
        var header = response.find("musicImmersiveHeaderRenderer")
        if !header.exists { header = response.find("musicVisualHeaderRenderer") }
        let name = header.at("title").text ?? ""
        var thumbs = header.at("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails")
        if !thumbs.exists { thumbs = header.at("foregroundThumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails") }
        let picture = Parse.thumbnail(thumbs, size: 1080)
        let shelves = sections(response).compactMap { Parse.shelf($0) }
        let radio = header.at("startRadioButton", "buttonRenderer", "navigationEndpoint", "watchEndpoint", "playlistId").str
            ?? header.at("startRadioButton", "buttonRenderer", "navigationEndpoint", "watchPlaylistEndpoint", "playlistId").str
            ?? header.at("playButton", "buttonRenderer", "navigationEndpoint", "watchEndpoint", "playlistId").str
        return ArtistPage(
            artist: ArtistItem(id: browseId, title: name, subtitle: nil, thumbnail: picture),
            description: header.at("description").text,
            subscribers: header.at("subscriptionButton", "subscribeButtonRenderer", "subscriberCountText").text,
            shelves: shelves,
            radioId: radio
        )
    }

    func playlist(_ id: String, maxSongs: Int = 500) async throws -> PlaylistPage {
        let browseId = id.hasPrefix("VL") ? id : "VL" + id
        let response = try await api.browse(browseId)
        var header = response.find("musicResponsiveHeaderRenderer")
        if !header.exists { header = response.find("musicDetailHeaderRenderer") }
        if !header.exists { header = response.find("musicEditablePlaylistDetailHeaderRenderer").find("musicResponsiveHeaderRenderer") }
        let title = header.at("title").text ?? ""
        var thumbs = header.at("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails")
        if !thumbs.exists { thumbs = header.find("thumbnails") }
        let cover = Parse.thumbnail(thumbs)
        var shelf = response.find("musicPlaylistShelfRenderer")
        if !shelf.exists { shelf = response.find("musicShelfRenderer") }
        var songs = shelf.at("contents").arr.compactMap { Parse.responsiveItem($0)?.song }
        var token = Parse.continuationToken(shelf)
        while let t = token, songs.count < maxSongs {
            guard let more = try? await api.continuation("browse", token: t) else { break }
            var items = more.at("onResponseReceivedActions", 0, "appendContinuationItemsAction", "continuationItems").arr
            if items.isEmpty { items = more.at("continuationContents", "musicPlaylistShelfContinuation", "contents").arr }
            let page = items.compactMap { Parse.responsiveItem($0)?.song }
            if page.isEmpty { break }
            songs += page
            token = items.last?.at("continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token").str
                ?? more.at("continuationContents", "musicPlaylistShelfContinuation", "continuations", 0, "nextContinuationData", "continuation").str
        }
        return PlaylistPage(
            playlist: PlaylistItem(id: String(browseId.dropFirst(2)), title: title, subtitle: header.at("subtitle").text, thumbnail: cover),
            songs: songs,
            author: header.at("facepile", "avatarStackViewModel", "text", "content").str ?? header.at("straplineTextOne").text,
            count: header.at("secondSubtitle").text
        )
    }

    /// Up next for a song (a radio when playlistId is nil), plus where its lyrics live.
    func next(videoId: String?, playlistId: String? = nil, params: String? = nil) async throws -> NextPage {
        let response = try await api.next(videoId: videoId, playlistId: playlistId, params: params)
        let tabs = response.at("contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer",
                               "watchNextTabbedResultsRenderer", "tabs").arr
        let panel = tabs.first?.find("playlistPanelRenderer") ?? JSON(nil)
        let songs = panel.at("contents").arr.compactMap { Parse.queueItem($0) }
        func tabBrowse(_ i: Int) -> String? {
            i < tabs.count ? tabs[i].at("tabRenderer", "endpoint", "browseEndpoint", "browseId").str : nil
        }
        let tuners: [Tuner] = response.findAll("chipCloudChipRenderer").compactMap { chip in
            guard let label = chip.at("text").text, label != "All" else { return nil }
            var endpoint = chip.find("watchEndpoint")
            if !endpoint.exists { endpoint = chip.find("watchPlaylistEndpoint") }
            guard let list = endpoint.at("playlistId").str else { return nil }
            return Tuner(label: label, playlistId: list, params: endpoint.at("params").str)
        }
        return NextPage(songs: songs, lyricsBrowseId: tabBrowse(1), relatedBrowseId: tabBrowse(2), tuners: tuners)
    }

    /// Plain lyrics as YouTube Music shows them.
    func lyrics(_ browseId: String) async throws -> String? {
        let response = try await api.browse(browseId)
        return response.find("musicDescriptionShelfRenderer").at("description").text
    }

    func song(_ videoId: String) async -> Song? {
        try? await next(videoId: videoId).songs.first { $0.id == videoId }
    }
}
