import Foundation

struct ArtistRef: Codable, Hashable {
    var name: String
    var id: String?
}

struct AlbumRef: Codable, Hashable {
    var title: String
    var id: String
}

struct Song: Codable, Hashable, Identifiable {
    /// YouTube video id.
    var id: String
    var title: String
    var artists: [ArtistRef] = []
    var album: AlbumRef? = nil
    var durationMs: Int64? = nil
    var thumbnail: String? = nil
    var isVideo: Bool = false
    var explicit: Bool = false

    var artistLine: String { artists.map(\.name).joined(separator: ", ") }
    var thumbURL: URL? { thumbnail.flatMap(URL.init(string:)) }
}

struct AlbumItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artists: [ArtistRef] = []
    var year: String? = nil
    var thumbnail: String? = nil
    var isSingle: Bool = false
    var artistLine: String { artists.map(\.name).joined(separator: ", ") }
}

struct ArtistItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var subtitle: String? = nil
    var thumbnail: String? = nil
}

struct PlaylistItem: Codable, Hashable, Identifiable {
    /// Without the "VL" browse prefix.
    var id: String
    var title: String
    var subtitle: String? = nil
    var thumbnail: String? = nil
}

/// Something that can sit in a shelf or a search result.
enum MusicItem: Hashable, Identifiable {
    case song(Song)
    case album(AlbumItem)
    case artist(ArtistItem)
    case playlist(PlaylistItem)

    var id: String {
        switch self {
        case .song(let s): return "s:" + s.id
        case .album(let a): return "a:" + a.id
        case .artist(let a): return "r:" + a.id
        case .playlist(let p): return "p:" + p.id
        }
    }

    var title: String {
        switch self {
        case .song(let s): return s.title
        case .album(let a): return a.title
        case .artist(let a): return a.title
        case .playlist(let p): return p.title
        }
    }

    var subtitle: String {
        switch self {
        case .song(let s): return s.artistLine
        case .album(let a): return [a.isSingle ? "Single" : "Album", a.artistLine, a.year].compactMap { $0?.nilIfBlank }.joined(separator: " · ")
        case .artist(let a): return a.subtitle ?? "Artist"
        case .playlist(let p): return p.subtitle ?? "Playlist"
        }
    }

    var thumbnail: String? {
        switch self {
        case .song(let s): return s.thumbnail
        case .album(let a): return a.thumbnail
        case .artist(let a): return a.thumbnail
        case .playlist(let p): return p.thumbnail
        }
    }

    var song: Song? { if case .song(let s) = self { return s } else { return nil } }
    var isArtist: Bool { if case .artist = self { return true } else { return false } }
}

/// A titled row of items: a home shelf, a search category, an artist's albums.
struct Shelf: Identifiable, Hashable {
    var title: String
    var items: [MusicItem]
    var subtitle: String? = nil
    var id: String { title + "#" + (items.first?.id ?? "") }
}

struct AlbumPage {
    var album: AlbumItem
    var songs: [Song]
    var description: String?
    var otherVersions: [AlbumItem]
}

struct ArtistPage {
    var artist: ArtistItem
    var description: String?
    var subscribers: String?
    var shelves: [Shelf]
    var radioId: String?
}

struct PlaylistPage {
    var playlist: PlaylistItem
    var songs: [Song]
    var author: String?
    var count: String?
}

struct SearchPage {
    var top: MusicItem?
    var shelves: [Shelf]
}

struct NextPage {
    var songs: [Song]
    var lyricsBrowseId: String?
    var relatedBrowseId: String?
    /// The radio's tuner chips: "Chill", "Pump-up", "1990s", "Discover"...
    var tuners: [Tuner] = []
}

struct Tuner: Hashable {
    var label: String
    var playlistId: String
    var params: String?
}

struct Suggestions {
    var texts: [String] = []
    var items: [MusicItem] = []
}

enum SearchFilter: String, CaseIterable, Identifiable {
    case all = "All", songs = "Songs", videos = "Videos", albums = "Albums", artists = "Artists", playlists = "Playlists"
    var id: String { rawValue }
    var params: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoMEA4QChADEAQQCRAF"
        case .videos: return "EgWKAQIQAWoMEA4QChADEAQQCRAF"
        case .albums: return "EgWKAQIYAWoMEA4QChADEAQQCRAF"
        case .artists: return "EgWKAQIgAWoMEA4QChADEAQQCRAF"
        case .playlists: return "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU="
        }
    }
}

/// A tile that opens a page of shelves: a mood, a genre, "Charts". `color` is YouTube Music's own (ARGB).
struct Category: Hashable, Identifiable {
    var title: String
    var browseId: String
    var params: String?
    var color: UInt32?
    var id: String { browseId + (params ?? "") }
}

struct ExplorePage {
    var shortcuts: [Category]
    var moods: [Category]
    var shelves: [Shelf]
}
