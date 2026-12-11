import Foundation
import Observation

/// One listen, as the account stores it. `source` is "phone" for this device (Wrapped counts it as phone minutes).
struct Play: Codable, Hashable, Identifiable {
    var id: String
    var songId: String
    var at: Int64
    var ms: Int64
    var skipped: Bool
    var source: String
    var pushed: Bool = false
    /// Heard in a Jam (optional, so history saved by older versions still reads)
    var jam: Bool? = nil
}

struct Like: Codable, Hashable {
    /// nil when unliked; kept so the unlike syncs.
    var likedAt: Int64?
    var changedAt: Int64
    var dirty: Bool
}

struct UserPlaylist: Codable, Hashable, Identifiable {
    var id: String { uid }
    var uid: String
    var name: String
    var description: String = ""
    var thumbnail: String? = nil
    var ytmId: String? = nil
    var songIds: [String] = []
    var createdAt: Int64
    var updatedAt: Int64
    var deleted: Bool = false
    var dirty: Bool = true
}

struct SavedItem: Codable, Hashable {
    var kind: String          // "album" | "artist"
    var id: String
    var title: String
    var subtitle: String
    var year: String?
    var thumbnail: String?
    var at: Int64
    var deleted: Bool = false
    var dirty: Bool = true
}

/// Everything the person keeps: likes, playlists, saved albums and artists, history and recent searches.
/// Stored as JSON in Application Support; small enough to load at once.
@MainActor
@Observable
final class Library {
    static let shared = Library()

    private(set) var songs: [String: Song] = [:]
    private(set) var likes: [String: Like] = [:]
    private(set) var playlists: [UserPlaylist] = []
    private(set) var saved: [String: SavedItem] = [:]
    private(set) var plays: [Play] = []
    var recentSearches: [String] = []

    /// Called after any change that should go to the account.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    private struct Stored: Codable {
        var songs: [String: Song] = [:]
        var likes: [String: Like] = [:]
        var playlists: [UserPlaylist] = []
        var saved: [String: SavedItem] = [:]
        var plays: [Play] = []
        var recentSearches: [String] = []
    }

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.file), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            songs = stored.songs
            likes = stored.likes
            playlists = stored.playlists
            saved = stored.saved
            plays = stored.plays
            recentSearches = stored.recentSearches
        }
    }

    func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            let stored = Stored(songs: songs, likes: likes, playlists: playlists, saved: saved, plays: plays, recentSearches: recentSearches)
            let file = Self.file
            Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(stored) { try? data.write(to: file, options: .atomic) }
            }
        }
    }

    private func changed() {
        save()
        onChange?()
    }

    func remember(_ song: Song) {
        if songs[song.id] == nil || songs[song.id]?.thumbnail == nil { songs[song.id] = song }
    }

    // Likes

    func isLiked(_ id: String) -> Bool { likes[id]?.likedAt != nil }

    var likedSongs: [Song] {
        likes.filter { $0.value.likedAt != nil }
            .sorted { ($0.value.likedAt ?? 0) > ($1.value.likedAt ?? 0) }
            .compactMap { songs[$0.key] }
    }

    func toggleLike(_ song: Song) {
        remember(song)
        let now = nowMs()
        let liked = isLiked(song.id)
        likes[song.id] = Like(likedAt: liked ? nil : now, changedAt: now, dirty: true)
        changed()
        Downloads.shared.likeChanged(song, liked: !liked)
        YouTubeAccount.shared.rate(song, liked: !liked)
    }

    // History

    /// Adds a listen, or updates the one with `id` (a listen saved early, when the app went to the background).
    @discardableResult
    func upsertPlay(_ id: String?, song: Song, ms: Int64, skipped: Bool, jam: Bool = false) -> String {
        remember(song)
        if let id, let i = plays.firstIndex(where: { $0.id == id }) {
            plays[i].ms = ms
            plays[i].skipped = skipped
            plays[i].pushed = false
            if jam { plays[i].jam = true }
            changed()
            return id
        }
        let newId = id ?? UUID().uuidString.lowercased()
        plays.append(Play(id: newId, songId: song.id, at: nowMs(), ms: ms, skipped: skipped, source: "phone", jam: jam ? true : nil))
        if plays.count > 20_000 { plays.removeFirst(plays.count - 20_000) }
        changed()
        return newId
    }

    /// A play from somewhere else (YouTube Music's history), at the time it happened.
    func addPlay(_ song: Song, ms: Int64, source: String, at: Int64) {
        remember(song)
        plays.append(Play(id: UUID().uuidString.lowercased(), songId: song.id, at: at, ms: ms, skipped: false, source: source))
        plays.sort { $0.at < $1.at }
        changed()
    }

    /// A like that came from elsewhere (YouTube Music's liked songs), not sent back there.
    func setLiked(_ song: Song, at: Int64) {
        remember(song)
        likes[song.id] = Like(likedAt: at, changedAt: at, dirty: true)
        changed()
    }

    /// The latest distinct songs played, newest first.
    func recent(limit: Int = 30) -> [Song] {
        var seen = Set<String>()
        var out: [Song] = []
        for play in plays.reversed() where play.source != "ytmusic" && seen.insert(play.songId).inserted {
            if let song = songs[play.songId] { out.append(song) }
            if out.count >= limit { break }
        }
        return out
    }

    func clearHistory() {
        plays.removeAll()
        save()
    }

    // Playlists

    var visiblePlaylists: [UserPlaylist] { playlists.filter { !$0.deleted }.sorted { $0.updatedAt > $1.updatedAt } }

    @discardableResult
    func createPlaylist(_ name: String, songs initial: [Song] = []) -> UserPlaylist {
        initial.forEach(remember)
        let now = nowMs()
        let p = UserPlaylist(uid: UUID().uuidString.lowercased(), name: name.trimmed.isEmpty ? "New playlist" : name.trimmed,
                             songIds: initial.map(\.id), createdAt: now, updatedAt: now)
        playlists.append(p)
        changed()
        return p
    }

    func playlist(_ uid: String) -> UserPlaylist? { playlists.first { $0.uid == uid } }

    func songs(of playlist: UserPlaylist) -> [Song] { playlist.songIds.compactMap { songs[$0] } }

    private func edit(_ uid: String, _ body: (inout UserPlaylist) -> Void) {
        guard let i = playlists.firstIndex(where: { $0.uid == uid }) else { return }
        body(&playlists[i])
        playlists[i].updatedAt = nowMs()
        playlists[i].dirty = true
        changed()
    }

    func add(_ song: Song, to uid: String) {
        remember(song)
        edit(uid) { if !$0.songIds.contains(song.id) { $0.songIds.append(song.id) } }
    }

    func remove(_ songId: String, from uid: String) { edit(uid) { $0.songIds.removeAll { $0 == songId } } }
    func rename(_ uid: String, to name: String) { edit(uid) { $0.name = name } }
    func move(in uid: String, from: IndexSet, to: Int) { edit(uid) { $0.songIds.move(fromOffsets: from, toOffset: to) } }
    func describe(_ uid: String, as text: String) { edit(uid) { $0.description = text } }
    func deletePlaylist(_ uid: String) { edit(uid) { $0.deleted = true; $0.songIds = [] } }

    // Saved albums and artists

    func isSaved(_ id: String) -> Bool { saved[id].map { !$0.deleted } ?? false }

    func toggleSaved(album: AlbumItem) {
        let now = nowMs()
        saved[album.id] = SavedItem(kind: "album", id: album.id, title: album.title, subtitle: album.artistLine, year: album.year,
                                    thumbnail: album.thumbnail, at: now, deleted: isSaved(album.id))
        changed()
    }

    func toggleSaved(artist: ArtistItem) {
        let now = nowMs()
        saved[artist.id] = SavedItem(kind: "artist", id: artist.id, title: artist.title, subtitle: "Artist", year: nil,
                                     thumbnail: artist.thumbnail, at: now, deleted: isSaved(artist.id))
        changed()
    }

    var savedAlbums: [SavedItem] { saved.values.filter { $0.kind == "album" && !$0.deleted }.sorted { $0.at > $1.at } }
    var savedArtists: [SavedItem] { saved.values.filter { $0.kind == "artist" && !$0.deleted }.sorted { $0.at > $1.at } }

    // Searches

    func searched(_ query: String) {
        let q = query.trimmed
        guard !q.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        recentSearches.insert(q, at: 0)
        if recentSearches.count > 20 { recentSearches.removeLast(recentSearches.count - 20) }
        save()
    }

    // Sync support (see CloudSync)

    var dirtyLikes: [(String, Like)] { likes.filter(\.value.dirty).map { ($0.key, $0.value) } }
    /// YouTube Music's history stays on this phone: every device reads it for itself
    func unpushedPlays(limit: Int) -> [Play] { Array(plays.lazy.filter { !$0.pushed && $0.source != "ytmusic" }.prefix(limit)) }
    /// The plays the account counts (as its totals do): heard, not read from a history, not a file on this phone
    var syncedPlayCount: Int {
        plays.lazy.filter { !$0.skipped && !WrappedRules.fromHistory($0.source) && !$0.songId.hasPrefix(LocalMusic.prefix) }.count
    }

    /// Everything is sent again (the account turned out to hold fewer plays than this phone)
    func repushPlays() {
        for i in plays.indices { plays[i].pushed = false }
    }
    var dirtyPlaylists: [UserPlaylist] { playlists.filter(\.dirty) }
    var dirtySaved: [SavedItem] { saved.values.filter(\.dirty) }
    func song(_ id: String) -> Song? { songs[id] }

    func markAllDirty() {
        for k in likes.keys { likes[k]?.dirty = true }
        for i in plays.indices { plays[i].pushed = false }
        for i in playlists.indices { playlists[i].dirty = true }
        for k in saved.keys { saved[k]?.dirty = true }
    }

    func sent(likes sentLikes: [(String, Like)], plays sentPlays: [Play], playlists sentLists: [UserPlaylist], saved sentSaved: [SavedItem]) {
        for (id, like) in sentLikes where likes[id]?.changedAt == like.changedAt { likes[id]?.dirty = false }
        let ids = Set(sentPlays.map(\.id))
        for i in plays.indices where ids.contains(plays[i].id) { plays[i].pushed = true }
        for p in sentLists {
            if let i = playlists.firstIndex(where: { $0.uid == p.uid }), playlists[i].updatedAt == p.updatedAt { playlists[i].dirty = false }
        }
        for s in sentSaved where saved[s.id]?.at == s.at { saved[s.id]?.dirty = false }
        save()
    }

    func applyRemote(songs remote: [Song], likes remoteLikes: [(String, Bool, Int64)], plays remotePlays: [Play],
                     playlists remoteLists: [UserPlaylist], saved remoteSaved: [SavedItem]) {
        for s in remote where songs[s.id] == nil { songs[s.id] = s }
        for (id, liked, at) in remoteLikes {
            if let local = likes[id], local.changedAt >= at { continue }
            likes[id] = Like(likedAt: liked ? at : nil, changedAt: at, dirty: false)
        }
        if !remotePlays.isEmpty {
            let known = Set(plays.map(\.id))
            plays += remotePlays.filter { !known.contains($0.id) }
            plays.sort { $0.at < $1.at }
        }
        for r in remoteLists {
            if let i = playlists.firstIndex(where: { $0.uid == r.uid }) {
                if r.updatedAt > playlists[i].updatedAt { playlists[i] = r }
            } else if !r.deleted {
                playlists.append(r)
            }
        }
        for s in remoteSaved {
            if let local = saved[s.id], local.at >= s.at { continue }
            saved[s.id] = s
        }
        save()
    }
}
