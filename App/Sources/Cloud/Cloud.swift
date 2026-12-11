import Foundation
import Observation
import Security
import UIKit

/// When the name, the handle and the picture may each change again (0: now).
struct ProfileWait: Codable, Equatable {
    var days = 7
    var name: Int64 = 0
    var handle: Int64 = 0
    var avatar: Int64 = 0

    enum Part { case name, handle, avatar }

    /// "You can change your name again in 3 days.", or nil when it can change now.
    func notice(_ part: Part) -> String? {
        let until = part == .name ? name : part == .handle ? handle : avatar
        let left = until - nowMs()
        guard left > 0 else { return nil }
        let what = part == .name ? "name" : part == .handle ? "handle" : "picture"
        return "You can change your \(what) again in \(Self.span(left))."
    }

    /// "It stays for 7 days once you change it."
    var stays: String { "It stays for \(days == 1 ? "1 day" : "\(days) days") once you change it." }
    var footer: String { "Your name, handle and picture each stay for \(days == 1 ? "1 day" : "\(days) days") once changed." }

    private static func span(_ ms: Int64) -> String {
        if ms < 86_400_000 {
            let hours = max(1, Int((ms + 3_599_999) / 3_600_000))
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        let days = max(1, Int((ms + 86_399_999) / 86_400_000))
        return days == 1 ? "1 day" : "\(days) days"
    }
}

/// The person's hidara account, as the account server knows it.
struct Profile: Codable, Equatable {
    var id: String
    var email: String
    var name: String
    var bio: String
    var handle: String?
    var avatarVersion: Int
    /// When the account was made: "member since". 0 when not known yet.
    var createdAt: Int64 = 0
    /// Who sees what's playing and the Wrapped: "friends" or "me".
    var activityVis = "friends"
    var wrappedVis = "friends"
    /// Shown on the leaderboards
    var boardVis = true
    var badge: String?
    /// Roles hidara's admin gave (Roles.swift): their badges, and what the app offers them
    var roles: [String] = []
    /// Friends, chat and the community were taken away by hidara.
    var suspended = false
    var wait: ProfileWait?

    var avatarURL: String? { avatarVersion > 0 ? "\(CloudAPI.base)/v1/avatar/\(id)?v=\(avatarVersion)" : nil }

    init(_ user: JSON) {
        id = user.at("id").str ?? ""
        email = user.at("email").str ?? ""
        name = user.at("name").str ?? ""
        bio = user.at("bio").str ?? ""
        handle = user.at("handle").str
        avatarVersion = user.at("avatarVersion").int ?? 0
        createdAt = user.at("createdAt").int64 ?? 0
        activityVis = user.at("activityVis").str ?? "friends"
        wrappedVis = user.at("wrappedVis").str ?? "friends"
        boardVis = user.at("boardVis").bool ?? true
        badge = user.at("badge").str
        roles = user.at("roles").arr.compactMap(\.str)
        suspended = user.at("social", "suspended").bool ?? false
        let w = user.at("profileWait")
        if w.exists {
            wait = ProfileWait(days: w.at("days").int ?? 7, name: w.at("name").int64 ?? 0, handle: w.at("handle").int64 ?? 0,
                               avatar: w.at("avatar").int64 ?? 0)
        }
    }

    /// A profile saved by an older version reads too: what it didn't know takes its usual value.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        email = try c.decode(String.self, forKey: .email)
        name = try c.decode(String.self, forKey: .name)
        bio = try c.decodeIfPresent(String.self, forKey: .bio) ?? ""
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        avatarVersion = try c.decodeIfPresent(Int.self, forKey: .avatarVersion) ?? 0
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        activityVis = try c.decodeIfPresent(String.self, forKey: .activityVis) ?? "friends"
        wrappedVis = try c.decodeIfPresent(String.self, forKey: .wrappedVis) ?? "friends"
        boardVis = try c.decodeIfPresent(Bool.self, forKey: .boardVis) ?? true
        badge = try c.decodeIfPresent(String.self, forKey: .badge)
        roles = try c.decodeIfPresent([String].self, forKey: .roles) ?? []
        suspended = try c.decodeIfPresent(Bool.self, forKey: .suspended) ?? false
        wait = try c.decodeIfPresent(ProfileWait.self, forKey: .wait)
    }
}

/// An answer the server gave on purpose ("that email and password do not match"), fit to show as it is.
struct CloudError: LocalizedError {
    let message: String
    let status: Int
    var errorDescription: String? { message }
}

/// Talking to the account server (endpoints from sonara-android/cloudflare/account/worker.js).
enum CloudAPI {
    static let base = "https://hidara-account.drv0id.workers.dev"
    /// The chat features this app knows (2: voice messages, reactions, mentions; 4: Jams); the server gives older apps what they can show.
    static let chatVersion = 4

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 90
        return URLSession(configuration: c)
    }()

    static func call(_ method: String, _ path: String, token: String?, body: JSONObject? = nil) async throws -> JSON {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue(String(chatVersion), forHTTPHeaderField: "X-Hidara-Chat")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = JSON.parse(data)
        guard (200..<300).contains(status) else {
            let message = json.at("message").str ?? json.at("error").str ?? "The account server answered \(status)."
            throw CloudError(message: message, status: status)
        }
        return json
    }

    static var device: String { "iPhone (\(UIDevice.current.model))" }
}

/// Stores the session token in the Keychain.
enum Keychain {
    private static let service = "com.nimaa.hidara.account"

    static func set(_ value: String?, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// The optional hidara account: sign in, and keep likes, playlists, saved albums and artists and plays in step
/// with the phone and PC apps. It never gets in the way: a failure leaves everything where it was.
@MainActor
@Observable
final class Cloud {
    static let shared = Cloud()

    private(set) var profile: Profile?
    private(set) var syncing = false
    private(set) var lastError: String?
    private(set) var lastSyncAt: Date?
    var signedIn: Bool { profile != nil && (token != nil || Samples.on) }

    var token: String? { Keychain.get("token") }
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var pending: Task<Void, Never>?
    private let library = Library.shared

    private var cursor: Int64 {
        get { Int64(defaults.integer(forKey: "cloud.cursor")) }
        set { defaults.set(Int(newValue), forKey: "cloud.cursor") }
    }

    init() {
        if let data = defaults.data(forKey: "cloud.profile"), let p = try? JSONDecoder().decode(Profile.self, from: data), token != nil {
            profile = p
        }
        library.onChange = { [weak self] in self?.poke() }
    }

    func signIn(email: String, password: String) async throws {
        let answer = try await CloudAPI.call("POST", "/v1/login", token: nil, body: ["email": email, "password": password, "device": CloudAPI.device])
        adopt(answer)
    }

    /// Returns the recovery code the server hands out once, to show the person.
    func signUp(email: String, password: String, name: String) async throws -> String? {
        let answer = try await CloudAPI.call("POST", "/v1/signup", token: nil,
                                             body: ["email": email, "password": password, "name": name, "device": CloudAPI.device])
        adopt(answer)
        return answer.at("recoveryCode").str
    }

    private func adopt(_ answer: JSON) {
        guard let t = answer.at("token").str else { return }
        let p = Profile(answer.at("user"))
        if defaults.string(forKey: "cloud.lastUser") != p.id { cursor = 0 }
        defaults.set(p.id, forKey: "cloud.lastUser")
        Keychain.set(t, for: "token")
        store(p)
        syncNow()
        Social.shared.connect()
    }

    /// A made-up account for screenshots: shown, never saved.
    func showSample(_ p: Profile) { profile = p }

    private func store(_ p: Profile?) {
        profile = p
        if let p, let data = try? JSONEncoder().encode(p) { defaults.set(data, forKey: "cloud.profile") } else { defaults.removeObject(forKey: "cloud.profile") }
    }

    func refresh() async {
        guard let token else { return }
        do {
            store(Profile(try await CloudAPI.call("GET", "/v1/me", token: token).at("user")))
        } catch let e as CloudError where e.status == 401 {
            endSession()
        } catch {}
    }

    func update(name: String? = nil, bio: String? = nil, handle: String? = nil, activityVis: String? = nil, wrappedVis: String? = nil,
                boardVis: Bool? = nil) async throws {
        guard let token else { return }
        var body: JSONObject = [:]
        if let boardVis { body["boardVis"] = boardVis }
        if let name { body["name"] = name }
        if let bio { body["bio"] = bio }
        if let handle { body["handle"] = handle }
        if let activityVis { body["activityVis"] = activityVis }
        if let wrappedVis { body["wrappedVis"] = wrappedVis }
        store(Profile(try await CloudAPI.call("PATCH", "/v1/me", token: token, body: body).at("user")))
    }

    func setAvatar(_ jpeg: Data) async throws {
        guard let token else { return }
        var request = URLRequest(url: URL(string: CloudAPI.base + "/v1/me/avatar")!)
        request.httpMethod = "PUT"
        request.httpBody = jpeg
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = JSON.parse(data)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CloudError(message: json.at("message").str ?? json.at("error").str ?? "That picture couldn't be used.", status: 0)
        }
        store(Profile(json.at("user")))
    }

    /// Signed back in through account recovery.
    func adoptRecovered(_ answer: JSON) { adopt(answer) }

    func deleteAccount(password: String) async throws {
        guard let token else { return }
        _ = try await CloudAPI.call("DELETE", "/v1/me", token: token, body: ["password": password])
        defaults.removeObject(forKey: "cloud.lastUser")
        defaults.removeObject(forKey: "cloud.cursor")
        endSession()
    }

    func signOut() async {
        if let token { _ = try? await CloudAPI.call("POST", "/v1/logout", token: token) }
        endSession()
    }

    private func endSession() {
        Social.shared.disconnect()
        Keychain.set(nil, for: "token")
        store(nil)
    }

    // MARK: Sync

    /// Something changed here: send it soon, after a short wait so a burst of changes goes up together.
    func poke() {
        guard signedIn else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    func syncNow() {
        pending?.cancel()
        Task { await run() }
    }

    func resumed() {
        guard signedIn else { return }
        if let last = lastSyncAt, Date().timeIntervalSince(last) < 180 { return }
        Task { await run() }
    }

    private func run() async {
        guard !syncing, let token else { return }
        syncing = true
        defer { syncing = false }
        do {
            if cursor == 0 { library.markAllDirty() }
            var rounds = 0
            while rounds < 40 {
                rounds += 1
                let more = try await round(token)
                if !more { break }
            }
            // Now and then: does the account hold as many plays as this phone? Wrapped differs between devices otherwise
            if Date().timeIntervalSince1970 - defaults.double(forKey: "cloud.totalsAt") > 6 * 3600 {
                defaults.set(Date().timeIntervalSince1970, forKey: "cloud.totalsAt")
                try await compareTotals(token)
            }
            lastSyncAt = Date()
            lastError = nil
        } catch let e as CloudError {
            if e.status == 401 { endSession() }
            lastError = e.message
        } catch {
            lastError = "Couldn't reach your account just now."
        }
    }

    private static let sep = "\u{1F}"

    func songData(_ s: Song) -> JSONObject {
        [
            "title": s.title,
            "artists": s.artists.map(\.name).joined(separator: Self.sep),
            "artistIds": s.artists.map { $0.id ?? "" }.joined(separator: Self.sep),
            "albumTitle": orNull(s.album?.title),
            "albumId": orNull(s.album?.id),
            "durationMs": orNull(s.durationMs.map { NSNumber(value: $0) }),
            "thumbnail": orNull(s.thumbnail),
            "isVideo": s.isVideo,
        ]
    }

    func songFrom(_ j: JSON) -> Song? {
        guard let id = j.at("id").str else { return nil }
        let d = j.at("data")
        guard let title = d.at("title").str else { return nil }
        let names = (d.at("artists").str ?? "").components(separatedBy: Self.sep)
        let ids = (d.at("artistIds").str ?? "").components(separatedBy: Self.sep)
        let artists = names.enumerated().compactMap { i, name -> ArtistRef? in
            name.isEmpty ? nil : ArtistRef(name: name, id: i < ids.count ? ids[i].nilIfBlank : nil)
        }
        let album = d.at("albumId").str.map { AlbumRef(title: d.at("albumTitle").str ?? "", id: $0) }
        return Song(id: id, title: title, artists: artists, album: album, durationMs: d.at("durationMs").int64,
                    thumbnail: d.at("thumbnail").str, isVideo: d.at("isVideo").bool ?? false)
    }

    /// The account says how many plays it holds. A phone with fewer fetches everything again (plays
    /// are never counted twice); one with more sends everything again. Each once a launch.
    private func compareTotals(_ token: String) async throws {
        let more = try await round(token, check: true)
        guard !more, let there = lastTotals else { return }
        let here = library.syncedPlayCount
        if there > here && !repairedPull {
            repairedPull = true
            cursor = 0
        } else if here > there && !repairedPush {
            repairedPush = true
            library.repushPlays()
        } else {
            return
        }
        var rounds = 0
        while rounds < 40 {
            rounds += 1
            let more = try await round(token)
            if !more { break }
        }
    }

    @ObservationIgnored private var lastTotals: Int?
    @ObservationIgnored private var repairedPull = false
    @ObservationIgnored private var repairedPush = false

    /// The listener's clock, in minutes ahead of UTC, for the after-midnight board.
    private var tzMinutes: Int { TimeZone.current.secondsFromGMT() / 60 }

    /// One exchange; true when there is more to send or fetch.
    private func round(_ token: String, check: Bool = false) async throws -> Bool {
        // Files on this phone mean nothing elsewhere
        let likes = library.dirtyLikes.filter { !$0.0.hasPrefix(LocalMusic.prefix) }
        let plays = library.unpushedPlays(limit: 1500).filter { !$0.songId.hasPrefix(LocalMusic.prefix) }
        let playlists = library.dirtyPlaylists.map { p -> UserPlaylist in
            var copy = p
            copy.songIds = p.songIds.filter { !$0.hasPrefix(LocalMusic.prefix) }
            return copy
        }
        let saved = library.dirtySaved
        var ids: [String] = []
        var seen = Set<String>()
        for id in likes.map { $0.0 } + plays.map(\.songId) + playlists.flatMap(\.songIds) where seen.insert(id).inserted { ids.append(id) }
        let songs = ids.compactMap { library.song($0) }

        var body: JSONObject = [
            "tz": tzMinutes,
            "since": NSNumber(value: cursor),
            "songs": songs.map { ["id": $0.id, "data": songData($0)] as JSONObject },
            "likes": likes.map { id, like in
                ["id": id, "liked": like.likedAt != nil, "at": NSNumber(value: like.changedAt)] as JSONObject
            },
            "plays": plays.map { p in
                ["id": p.id, "songId": p.songId, "at": NSNumber(value: p.at), "ms": NSNumber(value: p.ms), "skipped": p.skipped, "source": p.source,
                 "jam": p.jam == true] as JSONObject
            },
            "playlists": playlists.map { p in
                [
                    "uid": p.uid, "name": p.name, "description": p.description,
                    "thumbnail": orNull(p.thumbnail.flatMap { $0.hasPrefix("http") ? $0 : nil }),
                    "ytmId": orNull(p.ytmId), "songs": p.songIds,
                    "updatedAt": NSNumber(value: p.updatedAt), "deleted": p.deleted,
                ] as JSONObject
            },
            "saved": saved.map { s -> JSONObject in
                let data: JSONObject = s.kind == "album"
                    ? ["title": s.title, "artists": s.subtitle.replacingOccurrences(of: ", ", with: Self.sep), "year": orNull(s.year), "thumbnail": orNull(s.thumbnail)]
                    : ["name": s.title, "thumbnail": orNull(s.thumbnail)]
                return ["kind": s.kind, "id": s.id, "saved": !s.deleted, "at": NSNumber(value: s.at), "data": data]
            },
        ]
        if check { body["check"] = true }
        let answer = try await CloudAPI.call("POST", "/v1/sync", token: token, body: body)
        if check { lastTotals = answer.at("totals", "plays").int }
        library.sent(likes: likes, plays: plays, playlists: playlists, saved: saved)

        let remoteSongs = answer.at("songs").arr.compactMap(songFrom)
        let remoteLikes: [(String, Bool, Int64)] = answer.at("likes").arr.compactMap { l in
            guard let id = l.at("id").str, let at = l.at("at").int64 else { return nil }
            return (id, l.at("liked").bool ?? false, at)
        }
        let remotePlays: [Play] = answer.at("plays").arr.compactMap { p in
            guard let id = p.at("id").str, let songId = p.at("songId").str, let at = p.at("at").int64 else { return nil }
            return Play(id: id, songId: songId, at: at, ms: p.at("ms").int64 ?? 0, skipped: p.at("skipped").bool ?? false,
                        source: p.at("source").str ?? "", pushed: true, jam: p.at("jam").bool == true ? true : nil)
        }
        let remoteLists: [UserPlaylist] = answer.at("playlists").arr.compactMap { p in
            guard let uid = p.at("uid").str, let updated = p.at("updatedAt").int64 else { return nil }
            return UserPlaylist(uid: uid, name: p.at("name").str ?? "Untitled", description: p.at("description").str ?? "",
                                thumbnail: p.at("thumbnail").str, ytmId: p.at("ytmId").str,
                                songIds: p.at("songs").arr.compactMap(\.str), createdAt: updated, updatedAt: updated,
                                deleted: p.at("deleted").bool ?? false, dirty: false)
        }
        let remoteSaved: [SavedItem] = answer.at("saved").arr.compactMap { s in
            guard let id = s.at("id").str, let at = s.at("at").int64, let kind = s.at("kind").str else { return nil }
            let d = s.at("data")
            if kind == "album" {
                return SavedItem(kind: kind, id: id, title: d.at("title").str ?? "",
                                 subtitle: (d.at("artists").str ?? "").replacingOccurrences(of: Self.sep, with: ", "),
                                 year: d.at("year").str, thumbnail: d.at("thumbnail").str, at: at, deleted: !(s.at("saved").bool ?? false), dirty: false)
            }
            return SavedItem(kind: kind, id: id, title: d.at("name").str ?? "", subtitle: "Artist", year: nil,
                             thumbnail: d.at("thumbnail").str, at: at, deleted: !(s.at("saved").bool ?? false), dirty: false)
        }
        library.applyRemote(songs: remoteSongs, likes: remoteLikes, plays: remotePlays, playlists: remoteLists, saved: remoteSaved)
        if let c = answer.at("cursor").int64 { cursor = c }
        return answer.at("more").bool == true || plays.count >= 1500
    }
}

/// A JSON value, or JSON null.
func orNull(_ value: Any?) -> Any { value ?? NSNull() }
