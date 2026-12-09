import Foundation

/// Turning YouTube Music's renderers into hidara's models. The same few renderers appear on every
/// page (list rows, two-row cards, queue rows), so each has one parser here.
enum Parse {
    private static let durationPattern = #"^\d{1,2}(:\d{2}){1,2}$"#
    private static let typeLabels: Set<String> = ["Song", "Video", "Episode", "Album", "Single", "EP", "Playlist", "Artist", "Profile", "Podcast"]
    private static let dot = " • "

    /// The biggest thumbnail, resized up when it's a resizable Google image.
    static func thumbnail(_ thumbnails: JSON, size: Int = 544) -> String? {
        guard let url = thumbnails.last.at("url").str else { return nil }
        return upscale(url, size: size)
    }

    static func upscale(_ url: String, size: Int = 544) -> String {
        if url.contains("googleusercontent.com") || url.contains("ggpht.com") {
            return url.regexReplace(#"=w\d+-h\d+.*$"#, with: "=w\(size)-h\(size)-l90-rj")
        }
        if url.contains("i.ytimg.com") {
            if let id = url.regexFirst(#"/vi(?:_webp)?/([^/]+)/"#) { return "https://i.ytimg.com/vi/\(id)/hq720.jpg" }
            return url.components(separatedBy: "?").first ?? url
        }
        return url
    }

    /// Uploads often have no artist credit, only a channel. Then the artist is read from a title written as "Artist - Song".
    static func artistsOrFromTitle(_ title: String, _ artists: [ArtistRef]) -> [ArtistRef] {
        let meaningful = artists.filter { a in a.name.filter { $0.isLetter || $0.isNumber }.count >= 2 }
        if !meaningful.isEmpty { return artists }
        guard let named = title.regexFirst(#"^\s*(.+?)\s+[-–—~|]\s+\S"#)?.trimmed,
              named.filter({ $0.isLetter || $0.isNumber }).count >= 2, named.count <= 60 else { return artists }
        return named.regexReplace(#"\s*(?:,|&|\bx\b|\bfeat\.|\bft\.)\s*"#, with: "\u{1}", options: .caseInsensitive)
            .components(separatedBy: "\u{1}").map(\.trimmed).filter { !$0.isEmpty }.map { ArtistRef(name: $0) }
    }

    static func durationMs(_ text: String?) -> Int64? {
        guard let text, text.regexMatches(durationPattern) else { return nil }
        return text.split(separator: ":").reduce(Int64(0)) { $0 * 60 + (Int64($1) ?? 0) } * 1000
    }

    private static func browseId(_ node: JSON) -> String? { node.at("navigationEndpoint", "browseEndpoint", "browseId").str }

    /// Runs split on " • " into groups, e.g. [Song] [Artist & Artist] [Album] [3:21].
    private static func groups(_ runs: JSON) -> [[JSON]] {
        var out: [[JSON]] = [[]]
        for run in runs.arr {
            if run.at("text").str == dot { out.append([]) } else { out[out.count - 1].append(run) }
        }
        return out.filter { !$0.isEmpty }
    }

    private static func groupText(_ group: [JSON]) -> String { group.map { $0.at("text").str ?? "" }.joined() }

    private struct Byline {
        var artists: [ArtistRef] = []
        var album: AlbumRef? = nil
        var durationMs: Int64? = nil
        var year: String? = nil
    }

    private static func byline(_ runs: JSON) -> Byline {
        var line = Byline()
        var rest: [[JSON]] = []
        for group in groups(runs) {
            let text = groupText(group).trimmed
            let ids = group.compactMap { browseId($0) }
            if ids.contains(where: { $0.hasPrefix("UC") }) {
                line.artists = group.compactMap { run in
                    guard let name = run.at("text").str?.trimmed, !name.isEmpty, name != "&", name != "," else { return nil }
                    return ArtistRef(name: name, id: browseId(run))
                }
            } else if let album = ids.first(where: { $0.hasPrefix("MPREb") }) {
                line.album = AlbumRef(title: text, id: album)
            } else if text.regexMatches(durationPattern) {
                line.durationMs = durationMs(text)
            } else if text.regexMatches(#"^\d{4}$"#) {
                line.year = text
            } else if typeLabels.contains(text) || text.hasSuffix(" views") || text.hasSuffix(" plays") {
                continue
            } else {
                rest.append(group)
            }
        }
        // Artists without links (common for videos) come as plain text: the first unlabelled group
        if line.artists.isEmpty, let group = rest.first {
            line.artists = groupText(group).replacingOccurrences(of: " & ", with: ", ")
                .components(separatedBy: ", ").map(\.trimmed).filter { !$0.isEmpty }.map { ArtistRef(name: $0) }
        }
        return line
    }

    private static func pageType(_ node: JSON) -> String? {
        node.at("navigationEndpoint", "browseEndpoint", "browseEndpointContextSupportedConfigs",
                "browseEndpointContextMusicConfig", "pageType").str
    }

    private static func itemForBrowse(id: String, title: String, subtitleRuns: JSON, thumb: String?, pageType: String?) -> MusicItem? {
        let subtitle = subtitleRuns.text
        if id.hasPrefix("MPREb") || pageType == "MUSIC_PAGE_TYPE_ALBUM" {
            let line = byline(subtitleRuns)
            return .album(AlbumItem(id: id, title: title, artists: line.artists, year: line.year, thumbnail: thumb,
                                    isSingle: subtitle?.hasPrefix("Single") == true))
        }
        if id.hasPrefix("UC") || pageType == "MUSIC_PAGE_TYPE_ARTIST" || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" {
            return .artist(ArtistItem(id: id, title: title, subtitle: subtitle, thumbnail: thumb))
        }
        if id.hasPrefix("VL") || pageType == "MUSIC_PAGE_TYPE_PLAYLIST" {
            return .playlist(PlaylistItem(id: id.hasPrefix("VL") ? String(id.dropFirst(2)) : id, title: title, subtitle: subtitle, thumbnail: thumb))
        }
        return nil
    }

    private static func isVideo(_ endpoint: JSON) -> Bool {
        guard let type = endpoint.at("watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType").str else { return false }
        return type != "MUSIC_VIDEO_TYPE_ATV"
    }

    /// A list row (search results, album tracks, top songs, history).
    static func responsiveItem(_ node: JSON) -> MusicItem? {
        let r = node.at("musicResponsiveListItemRenderer")
        guard r.exists else { return nil }
        let flex = r.at("flexColumns").arr
        guard !flex.isEmpty else { return nil }
        let col0 = flex[0].at("musicResponsiveListItemFlexColumnRenderer", "text")
        guard let title = col0.text else { return nil }
        let runs1 = flex.count > 1 ? flex[1].at("musicResponsiveListItemFlexColumnRenderer", "text", "runs") : JSON(nil)
        let rest = flex.dropFirst(2).map { byline($0.at("musicResponsiveListItemFlexColumnRenderer", "text", "runs")) }
        let thumb = thumbnail(r.at("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"))
        let videoId = r.at("playlistItemData", "videoId").str
            ?? col0.at("runs", 0, "navigationEndpoint", "watchEndpoint", "videoId").str
            ?? r.at("overlay", "musicItemThumbnailOverlayRenderer", "content", "musicPlayButtonRenderer",
                    "playNavigationEndpoint", "watchEndpoint", "videoId").str
        if let videoId {
            let line = byline(runs1)
            let fixed = r.at("fixedColumns", 0, "musicResponsiveListItemFixedColumnRenderer", "text").text
            let endpoint = col0.at("runs", 0, "navigationEndpoint", "watchEndpoint")
            let badges = r.find("badges")
            let explicit = badges.arr.contains { $0.find("iconType").str == "MUSIC_EXPLICIT_BADGE" }
            return .song(Song(
                id: videoId,
                title: title,
                artists: artistsOrFromTitle(title, line.artists),
                album: line.album ?? rest.compactMap(\.album).first,
                durationMs: line.durationMs ?? rest.compactMap(\.durationMs).first ?? durationMs(fixed),
                thumbnail: thumb,
                isVideo: isVideo(endpoint),
                explicit: explicit
            ))
        }
        guard let id = browseId(r) else { return nil }
        return itemForBrowse(id: id, title: title, subtitleRuns: runs1, thumb: thumb, pageType: pageType(r))
    }

    /// A card in a carousel (home shelves, an artist's albums).
    static func twoRowItem(_ node: JSON) -> MusicItem? {
        let r = node.at("musicTwoRowItemRenderer")
        guard r.exists, let title = r.at("title").text else { return nil }
        let subtitle = r.at("subtitle", "runs")
        let thumb = thumbnail(r.at("thumbnailRenderer", "musicThumbnailRenderer", "thumbnail", "thumbnails"))
        if let videoId = r.at("navigationEndpoint", "watchEndpoint", "videoId").str {
            let line = byline(subtitle)
            return .song(Song(id: videoId, title: title, artists: artistsOrFromTitle(title, line.artists), album: line.album,
                              durationMs: line.durationMs, thumbnail: thumb, isVideo: isVideo(r.at("navigationEndpoint", "watchEndpoint"))))
        }
        guard let id = browseId(r) else { return nil }
        return itemForBrowse(id: id, title: title, subtitleRuns: subtitle, thumb: thumb, pageType: pageType(r))
    }

    /// A row of the play queue from the "next" endpoint.
    static func queueItem(_ node: JSON) -> Song? {
        var r = node.at("playlistPanelVideoRenderer")
        if !r.exists { r = node.at("playlistPanelVideoWrapperRenderer", "primaryRenderer", "playlistPanelVideoRenderer") }
        guard r.exists, let id = r.at("videoId").str, let title = r.at("title").text else { return nil }
        let line = byline(r.at("longBylineText", "runs"))
        return Song(id: id, title: title, artists: artistsOrFromTitle(title, line.artists), album: line.album,
                    durationMs: durationMs(r.at("lengthText").text), thumbnail: thumbnail(r.at("thumbnail", "thumbnails")))
    }

    static func item(_ node: JSON) -> MusicItem? { responsiveItem(node) ?? twoRowItem(node) }

    /// A shelf of any of the kinds YouTube Music uses for a titled row.
    static func shelf(_ node: JSON) -> Shelf? {
        let carousel = node.at("musicCarouselShelfRenderer")
        if carousel.exists {
            let header = carousel.at("header", "musicCarouselShelfBasicHeaderRenderer")
            guard let title = header.at("title").text else { return nil }
            let items = carousel.at("contents").arr.compactMap { item($0) }
            return items.isEmpty ? nil : Shelf(title: title, items: items, subtitle: header.at("strapline").text)
        }
        let list = node.at("musicShelfRenderer")
        if list.exists {
            let items = list.at("contents").arr.compactMap { item($0) }
            return items.isEmpty ? nil : Shelf(title: list.at("title").text ?? "", items: items)
        }
        let grid = node.at("gridRenderer")
        if grid.exists {
            let items = grid.at("items").arr.compactMap { item($0) }
            return items.isEmpty ? nil : Shelf(title: grid.at("header", "gridHeaderRenderer", "title").text ?? "", items: items)
        }
        return nil
    }

    /// The top-result card at the head of an unfiltered search.
    static func cardShelfItem(_ node: JSON) -> MusicItem? {
        let r = node.at("musicCardShelfRenderer")
        guard r.exists else { return nil }
        let titleRun = r.at("title", "runs", 0)
        guard let title = titleRun.at("text").str else { return nil }
        let thumb = thumbnail(r.at("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"))
        if let videoId = titleRun.at("navigationEndpoint", "watchEndpoint", "videoId").str {
            let line = byline(r.at("subtitle", "runs"))
            return .song(Song(id: videoId, title: title, artists: artistsOrFromTitle(title, line.artists), album: line.album,
                              durationMs: line.durationMs, thumbnail: thumb))
        }
        guard let id = titleRun.at("navigationEndpoint", "browseEndpoint", "browseId").str else { return nil }
        return itemForBrowse(id: id, title: title, subtitleRuns: r.at("subtitle", "runs"), thumb: thumb, pageType: pageType(titleRun))
    }

    /// The token for the next page of a list, in either of the two places YouTube keeps it.
    static func continuationToken(_ node: JSON) -> String? {
        node.at("continuations", 0, "nextContinuationData", "continuation").str
            ?? node.at("contents").last.at("continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token").str
    }
}
