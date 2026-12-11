import Foundation
import Observation
import UIKit

/// Someone on hidara, as anyone may see them: never an email.
struct Person: Hashable, Identifiable, Codable {
    var id: String
    var name: String
    var handle: String?
    var av: Int
    var badge: String?
    /// In the community for three months or more (shown as "OG"). Optional, so people saved by older
    /// versions (in chats kept on the phone) still read; those are looked up in `OldMembers`.
    var og: Bool? = nil
    var isOld: Bool { og ?? OldMembers.has(id) }
    /// Roles hidara's admin gave them (Roles.swift). Optional, for people saved by older versions.
    var roles: [String]? = nil
    var roleList: [String] { roles ?? RolesSeen.of(id) }

    var avatarURL: String? { av > 0 ? "\(CloudAPI.base)/v1/avatar/\(id)?v=\(av)" : nil }
    var isHidara: Bool { id == "hidara" }

    init(id: String, name: String, handle: String? = nil, av: Int = 0, badge: String? = nil) {
        self.id = id; self.name = name; self.handle = handle; self.av = av; self.badge = badge
    }

    init?(_ j: JSON) {
        guard let id = j.at("id").str else { return nil }
        self.init(id: id, name: j.at("name").str ?? "Someone", handle: j.at("handle").str, av: j.at("av").int ?? 0, badge: j.at("badge").str)
        let old = j.at("og").bool ?? false
        og = old
        OldMembers.note(id, old)
        let held = j.at("roles").arr.compactMap(\.str)
        roles = held
        RolesSeen.note(id, held)
    }
}

struct Presence: Equatable {
    var online: Bool
    var song: Song?
    var playing: Bool
    var platform: String?
    var lastActive: Int64?
}

struct FriendEntry: Identifiable, Hashable {
    var person: Person
    var since: Int64
    var lastSong: Song?
    var lastActive: Int64?
    var id: String { person.id }
}

struct Channel: Identifiable, Hashable {
    var id: String
    var name: String
    var topic: String
    var kind: String
    var slowS: Int
    var readOnly: Bool { kind == "announce" }
}

/// A round number of members the community reached (1,000, then every 500), and when.
struct Milestone: Equatable {
    var n: Int
    var at: Int64

    /// Whether to celebrate it: once each (`seen` is the highest already shown), and only while it's
    /// still news, so someone who installs months later isn't shown an old party.
    func shouldCelebrate(seen: Int, now: Int64) -> Bool { n >= 1000 && n > seen && now - at < 30 * 86_400_000 }
}

/// A photo on a post from hidara: where it is, and its size when known (0 when not).
struct Pic: Hashable, Codable {
    var url: URL
    var w: Int
    var h: Int
}

/// A link's preview card on a post from hidara: made by the server when it was posted.
struct LinkCard: Hashable, Codable {
    var url: URL
    var title: String
    var desc: String
    var site: String
    var image: URL?
}

/// One message of a chat, ready to show.
struct ChatMessage: Identifiable, Hashable, Codable {
    /// The message a reply answers, as quoted in it.
    struct Quote: Hashable, Codable {
        var id: String
        var fromId: String
        var fromName: String
        var body: String

        /// A short copy of a message, to reply to it.
        static func of(_ m: ChatMessage) -> Quote {
            let body = m.body.isEmpty ? (m.song.map { "♫ " + $0.title } ?? "") : m.body
            return Quote(id: m.id, fromId: m.from.id, fromName: m.from.name, body: body.count > 160 ? String(body.prefix(159)) + "…" : body)
        }
    }

    var id: String
    var conv: String
    var from: Person
    var kind: String
    var body: String
    var song: Song?
    /// App, version, system and phone, on a bug report.
    var meta: [String: String]?
    var reply: Quote?
    /// Who reacted with what: user id to emoji.
    var reactions: [String: String] = [:]
    /// The people a community message mentions, and whether it mentions everyone.
    var mentionIds: Set<String> = []
    var mentionAll = false
    var at: Int64
    /// A voice message: its key on the server (or "file:" and a path while it's sending) and its length.
    var voiceKey: String?
    var voiceMs = 0
    /// Pictures and a link card, on posts from hidara.
    var images: [Pic] = []
    var link: LinkCard?
    /// An invitation to a Jam, shown as a card with a Join button.
    var jam: JamCard?
    /// Sent from here and not yet confirmed, or failed with a reason.
    var pending = false
    var failed: String?

    static let local = "local:"
    var isLocal: Bool { id.hasPrefix(Self.local) }
    /// Out there for everyone: it can be answered, reacted to and taken back.
    var isSent: Bool { !pending && failed == nil && !isLocal }

    /// What it says, on one line.
    var preview: String {
        if !body.trimmed.isEmpty { return (kind == "song" ? "♫ " : "") + body }
        if let song { return "♫ " + song.title }
        if jam != nil { return "Invited to a Jam" }
        if voiceKey != nil { return "Voice message" }
        return images.isEmpty ? "♫" : "Photo"
    }
}

/// A year's listening, as a friend sees it on a profile.
struct WrappedShare {
    var period: String
    var minutes: Int
    var plays: Int
    var topSongs: [(title: String, artist: String, thumb: String?)]
    var topArtists: [String]
    var topHour: Int?
    var streak: Int
    /// Counted with the person's YouTube Music history
    var history = false
}

/// Old members seen in what the server sent, for chat kept on this phone from before it said so.
enum OldMembers {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var ids: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "social.og") ?? [])

    static func note(_ id: String, _ og: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard og != ids.contains(id) else { return }
        if og { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(Array(ids), forKey: "social.og")
    }

    static func has(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ids.contains(id)
    }
}

struct PublicProfile {
    var person: Person
    var bio: String
    var joined: Int64
    var friends: Int
    /// "me", "friends", "incoming", "outgoing" or "none".
    var relation: String
    var community: Bool
    /// Nil when they keep their listening private.
    var recent: [(Song, Int64)]?
    var lastActive: Int64?
    var wrapped: WrappedShare?
    /// Places in the first ten of the leaderboards
    var ranks: [BoardRank] = []
    /// Looking at your own profile as "friend" or "anyone" sees it
    var preview: String?
}

/// Which messages notify, and how much they show.
struct AlertSettings: Codable, Equatable {
    var privateMessages = true
    var mentions = true
    var replies = true
    var everyone = true
    var preview = true
}

/// Friends, live presence, chat and the community, over the account server and its hub.
/// The server holds the shared parts and keeps chats for 30 days; this phone keeps its own
/// copy of them for good.
@MainActor
@Observable
final class Social {
    static let shared = Social()

    private(set) var friends: [FriendEntry] = []
    private(set) var incoming: [FriendEntry] = []
    private(set) var outgoing: [FriendEntry] = []
    private(set) var blocked: [Person] = []
    /// False until the server has answered once, so an empty list isn't mistaken for no friends.
    private(set) var friendsLoaded = false
    private(set) var presence: [String: Presence] = [:]
    private(set) var messages: [String: [ChatMessage]] = [:]
    private(set) var unread: [String: Int] = [:]
    /// Friend id to when they last showed as typing.
    private(set) var typing: [String: Date] = [:]
    /// Who's typing in a community channel, and when they last did.
    struct Typist: Equatable { var id: String; var name: String; var at: Date }
    private(set) var channelTyping: [String: [Typist]] = [:]
    /// Who among the people asked about with `askWhoIsOnline` is online.
    private(set) var onlineIds: Set<String> = []
    private(set) var channels: [Channel] = []
    private(set) var member = false
    private(set) var banned = false
    private(set) var communityLoaded = false
    private(set) var memberCount = 0
    /// Channel id to the messages pinned at its top, the newest pin first.
    private(set) var pins: [String: [ChatMessage]] = [:]
    /// The latest round number of members the community reached, once the server has said.
    private(set) var milestone: Milestone?
    private(set) var online = false
    /// How the Jams behind the invitations on screen are doing, as last asked.
    struct JamPeek { var jam: JamSummary?; var at: Int64 }
    private(set) var jamPeeks: [String: JamPeek] = [:]

    /// Something that went wrong, said in an alert.
    var lastError: String?
    /// Short things to say for a moment: a request arrived, why a Jam ended.
    struct Notice: Equatable { let id = UUID(); let text: String }
    var notice: Notice?
    /// A message the hub refused (a link, too fast, slow mode): its chat, its words and why, so the box gets them back.
    struct Rejected: Equatable { let id = UUID(); let conv: String; let body: String; let reason: String }
    var rejected: Rejected?
    var alerts: AlertSettings {
        didSet { if let data = try? JSONEncoder().encode(alerts) { defaults.set(data, forKey: "social.alerts") } }
    }

    /// Jams: listening together, on the same live connection.
    let jams = JamClient()

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var reads: [String: Int64] = [:]
    @ObservationIgnored private var readSent: [String: Int64] = [:]
    @ObservationIgnored private var lastNp: (String?, Bool) = (nil, false)
    @ObservationIgnored private var storeOwner: String?
    @ObservationIgnored private var dirty = Set<String>()
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var jamShares: [String: CheckedContinuation<Void, Error>] = [:]
    @ObservationIgnored private var peekWanted: [String] = []
    @ObservationIgnored private var peeking: Task<Void, Never>?

    /// How many messages of one chat stay on this phone.
    private static let kept = 2_000
    /// How long "typing…" shows after the last sign of it.
    static let typingSeconds = 6.0

    var me: String? { Cloud.shared.profile?.id }
    var ready: Bool {
        guard let profile = Cloud.shared.profile else { return false }
        return Cloud.shared.signedIn && profile.handle != nil && !profile.suspended
    }
    /// What the Friends tab counts: private messages not read yet, and requests waiting.
    var totalUnread: Int { unread.filter { $0.key.hasPrefix("dm:") }.values.reduce(0, +) + incoming.count }
    /// Whether this account may mention everyone in the community.
    var canMentionEveryone: Bool { ["maker", "staff", "official"].contains(Cloud.shared.profile?.badge ?? "") }

    /// The highest milestone this phone has already celebrated, so each is shown once.
    var milestoneSeen: Int {
        get { defaults.integer(forKey: "social.milestoneSeen") }
        set { defaults.set(newValue, forKey: "social.milestoneSeen") }
    }
    /// The 30-day note is shown once, the first time someone opens a chat.
    var chatNoticeSeen: Bool {
        get { defaults.bool(forKey: "social.chatNotice") }
        set { defaults.set(newValue, forKey: "social.chatNotice") }
    }
    var welcomed: Bool {
        get { defaults.bool(forKey: "social.welcomed") }
        set { defaults.set(newValue, forKey: "social.welcomed") }
    }

    init() {
        alerts = defaults.data(forKey: "social.alerts").flatMap { try? JSONDecoder().decode(AlertSettings.self, from: $0) } ?? AlertSettings()
        jams.send = { [weak self] in self?.send($0) ?? false }
        jams.onNotice = { [weak self] in self?.say($0) }
    }

    func say(_ text: String) { notice = Notice(text: text) }

    static func dmConv(_ a: String, _ b: String) -> String { a < b ? "dm:\(a):\(b)" : "dm:\(b):\(a)" }
    func dmConv(_ other: String) -> String { Self.dmConv(me ?? "", other) }
    /// The friend a private chat is with.
    func friendId(of conv: String) -> String {
        conv.dropFirst(3).split(separator: ":").map(String.init).first { $0 != me } ?? ""
    }

    private func call(_ method: String, _ path: String, _ body: JSONObject? = nil) async throws -> JSON {
        if Samples.on { return Samples.answer(method, path) }
        guard let token = Cloud.shared.token else { throw CloudError(message: "Sign in to your hidara account first.", status: 401) }
        return try await CloudAPI.call(method, path, token: token, body: body)
    }

    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }

    // MARK: Handle and visibility

    /// Whether a handle is free: nil when it is, else the reason in plain words.
    func handleProblem(_ handle: String) async throws -> String? {
        let h = handle.trimmed.replacingOccurrences(of: "@", with: "").lowercased()
        let answer = try await call("GET", "/v1/handle/" + Self.encode(h))
        return answer.at("available").bool == true ? nil : (answer.at("problem").str ?? "That handle is taken.")
    }

    func setHandle(_ handle: String) async throws {
        try await Cloud.shared.update(handle: handle.trimmed.replacingOccurrences(of: "@", with: "").lowercased())
        connect()
    }

    func setVisibility(activity: String? = nil, wrapped: String? = nil) async throws {
        try await Cloud.shared.update(activityVis: activity, wrappedVis: wrapped)
    }

    // MARK: Friends

    @discardableResult
    func refreshFriends() async throws -> Bool {
        let r = try await call("GET", "/v1/friends")
        func entries(_ key: String) -> [FriendEntry] {
            r.at(key).arr.compactMap { e in
                guard let p = Person(e) else { return nil }
                return FriendEntry(person: p, since: e.at("since").int64 ?? 0, lastSong: Cloud.shared.songFrom(e.at("recent", 0, "song")),
                                   lastActive: e.at("lastActive").int64)
            }
        }
        friends = entries("friends")
        incoming = entries("incoming")
        outgoing = entries("outgoing")
        blocked = r.at("blocked").arr.compactMap(Person.init)
        friendsLoaded = true
        return true
    }

    func search(_ query: String) async -> [Person] {
        let q = query.trimmed.replacingOccurrences(of: "@", with: "")
        return (try? await call("GET", "/v1/users?q=" + Self.encode(q)))?.at("users").arr.compactMap(Person.init) ?? []
    }

    func profile(_ id: String, asSeenBy: String? = nil) async throws -> PublicProfile {
        let p = try await call("GET", "/v1/users/\(id)" + (asSeenBy.map { "?as=" + $0 } ?? "")).at("profile")
        guard let person = Person(p) else { throw CloudError(message: "That profile couldn't be read.", status: 0) }
        let recent: [(Song, Int64)]? = p.at("recent").isArray ? p.at("recent").arr.compactMap { r in
            Cloud.shared.songFrom(r.at("song")).map { ($0, r.at("at").int64 ?? 0) }
        } : nil
        let w = p.at("wrapped")
        let wrapped = w.exists ? WrappedShare(
            period: w.at("period").str ?? "", minutes: w.at("minutes").int ?? 0, plays: w.at("plays").int ?? 0,
            topSongs: w.at("topSongs").arr.map { (title: $0.at("title").str ?? "", artist: $0.at("artist").str ?? "", thumb: $0.at("thumb").str) },
            topArtists: w.at("topArtists").arr.compactMap { $0.at("name").str }, topHour: w.at("topHour").int, streak: w.at("streak").int ?? 0,
            history: w.at("history").bool ?? false) : nil
        let ranks: [BoardRank] = p.at("ranks").arr.compactMap { r in
            guard let period = r.at("period").str, let rank = r.at("rank").int else { return nil }
            return BoardRank(period: period, cat: r.at("cat").str ?? "all", rank: rank)
        }
        return PublicProfile(person: person, bio: p.at("bio").str ?? "", joined: p.at("joined").int64 ?? 0, friends: p.at("friends").int ?? 0,
                             relation: p.at("relation").str ?? "none", community: p.at("community").bool ?? false,
                             recent: recent, lastActive: p.at("lastActive").int64, wrapped: wrapped, ranks: ranks, preview: p.at("preview").str)
    }

    // MARK: Leaderboards

    /// A leaderboard: `period` "day", "week" or "all", `cat` one of `BoardCats`.
    func boards(period: String, cat: String) async throws -> Boards {
        Boards(try await call("GET", "/v1/boards?period=\(period)&cat=\(cat)"), period: period, cat: cat)
    }

    func setBoardVisibility(_ on: Bool) async throws {
        try await Cloud.shared.update(boardVis: on)
    }

    func addFriend(_ id: String) async throws { _ = try await call("POST", "/v1/friends/\(id)"); _ = try? await refreshFriends() }
    func removeFriend(_ id: String) async throws { _ = try await call("DELETE", "/v1/friends/\(id)"); _ = try? await refreshFriends() }
    func block(_ id: String) async throws { _ = try await call("POST", "/v1/blocks/\(id)"); _ = try? await refreshFriends() }
    func unblock(_ id: String) async throws { _ = try await call("DELETE", "/v1/blocks/\(id)"); _ = try? await refreshFriends() }

    func report(_ target: String, reason: String, note: String, messageId: String? = nil) async throws {
        var body: JSONObject = ["target": target, "reason": reason, "note": note]
        if let messageId, !messageId.hasPrefix(ChatMessage.local) { body["messageId"] = messageId }
        _ = try await call("POST", "/v1/reports", body)
    }

    // MARK: Community

    func refreshCommunity() async throws { took(try await call("GET", "/v1/community")) }
    func joinCommunity() async throws { took(try await call("POST", "/v1/community/join")) }
    func leaveCommunity() async throws { took(try await call("POST", "/v1/community/leave")) }

    private func took(_ r: JSON) {
        member = r.at("member").bool ?? false
        banned = r.at("banned").bool ?? false
        memberCount = r.at("members").int ?? 0
        channels = r.at("channels").arr.compactMap { c in
            guard let id = c.at("id").str else { return nil }
            return Channel(id: id, name: c.at("name").str ?? id, topic: c.at("topic").str ?? "", kind: c.at("kind").str ?? "text",
                           slowS: c.at("slowS").int ?? 0)
        }
        var found: [String: [ChatMessage]] = [:]
        for (channel, list) in r.at("pins").obj ?? [:] {
            let pinned = JSON(list).arr.compactMap(message)
            if !pinned.isEmpty { found[channel] = pinned }
        }
        pins = found
        communityLoaded = true
        let m = r.at("milestone")
        if let n = m.at("n").int, n > (milestone?.n ?? 0) { milestone = Milestone(n: n, at: m.at("at").int64 ?? 0) }
    }

    /// A page of the community's members, and where the next one starts.
    func members(_ query: String = "", after: String? = nil) async -> ([Person], String?) {
        let q = Self.encode(query.trimmed.replacingOccurrences(of: "@", with: ""))
        let path = "/v1/community/members?q=" + q + (after.map { "&after=" + Self.encode($0) } ?? "")
        guard let r = try? await call("GET", path) else { return ([], nil) }
        return (r.at("members").arr.compactMap(Person.init), r.at("next").str)
    }

    // MARK: Reading the server's answers

    private func message(_ m: JSON) -> ChatMessage? {
        guard let id = m.at("id").str, let conv = m.at("conv").str, let from = Person(m.at("from")) else { return nil }
        var reactions: [String: String] = [:]
        for (uid, emoji) in m.at("reactions").obj ?? [:] { if let emoji = emoji as? String { reactions[uid] = emoji } }
        let r = m.at("reply")
        let quote = r.at("id").str.map {
            ChatMessage.Quote(id: $0, fromId: r.at("from", "id").str ?? "", fromName: r.at("from", "name").str ?? "Someone", body: r.at("body").str ?? "")
        }
        var meta: [String: String]?
        if let info = m.at("meta").obj {
            meta = info.compactMapValues { $0 as? String }
        }
        let media = { (key: String) in URL(string: CloudAPI.base + "/v1/" + key) }
        let images: [Pic] = m.at("attach", "images").arr.compactMap { p in
            guard let url = p.at("key").str.flatMap(media) else { return nil }
            return Pic(url: url, w: p.at("w").int ?? 0, h: p.at("h").int ?? 0)
        }
        let l = m.at("attach", "link")
        var link: LinkCard?
        if let text = l.at("url").str, text.hasPrefix("https://") || text.hasPrefix("http://"), let url = URL(string: text) {
            link = LinkCard(url: url, title: l.at("title").str ?? "", desc: l.at("desc").str ?? "", site: l.at("site").str ?? "",
                            image: l.at("image", "key").str.flatMap(media))
        }
        let j = m.at("jam")
        let jam = j.at("id").str.map {
            JamCard(id: $0, title: j.at("title").str ?? "Jam", access: j.at("access").str ?? "invite",
                    hostName: j.at("host", "name").str ?? "Someone", hostHandle: j.at("host", "handle").str)
        }
        return ChatMessage(id: id, conv: conv, from: from, kind: m.at("kind").str ?? "text", body: m.at("body").str ?? "",
                           song: Cloud.shared.songFrom(m.at("song")), meta: meta, reply: quote, reactions: reactions,
                           mentionIds: Set(m.at("mentions", "ids").arr.compactMap(\.str)), mentionAll: m.at("mentions", "all").bool ?? false,
                           at: m.at("at").int64 ?? nowMs(), voiceKey: m.at("voice", "key").str, voiceMs: m.at("voice", "ms").int ?? 0,
                           images: images, link: link, jam: jam)
    }

    // MARK: Chats on this phone

    private func put(_ msg: ChatMessage) {
        var list = messages[msg.conv] ?? []
        if let i = list.firstIndex(where: { $0.id == msg.id }) {
            list[i] = msg
        } else if let last = list.last, last.at > msg.at {
            list.insert(msg, at: list.firstIndex { $0.at > msg.at } ?? list.count)
        } else {
            list.append(msg)
        }
        if list.count > Self.kept { list.removeFirst(list.count - Self.kept) }
        messages[msg.conv] = list
        changed(msg.conv)
    }

    @discardableResult
    private func putAll(_ found: [JSON]) -> [ChatMessage] {
        let parsed = found.compactMap(message)
        for (conv, batch) in Dictionary(grouping: parsed, by: \.conv) { merge(conv, batch) }
        return parsed
    }

    private func merge(_ conv: String, _ batch: [ChatMessage]) {
        var byId: [String: ChatMessage] = [:]
        for m in messages[conv] ?? [] { byId[m.id] = m }
        for m in batch { byId[m.id] = m }
        var list = byId.values.sorted { $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at }
        if list.count > Self.kept { list.removeFirst(list.count - Self.kept) }
        messages[conv] = list
        changed(conv)
    }

    private func drop(_ conv: String, _ id: String) {
        guard messages[conv]?.contains(where: { $0.id == id }) == true else { return }
        messages[conv]?.removeAll { $0.id == id }
        changed(conv)
    }

    private func find(_ id: String) -> ChatMessage? {
        for list in messages.values { if let m = list.first(where: { $0.id == id }) { return m } }
        return nil
    }

    private func changed(_ conv: String) {
        let at = reads[conv] ?? 0
        let n = (messages[conv] ?? []).reduce(0) { $0 + ($1.from.id != me && $1.at > at ? 1 : 0) }
        if (unread[conv] ?? 0) != n { unread[conv] = n > 0 ? n : nil }
        dirty.insert(conv)
        if saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.flush()
            }
        }
    }

    /// Writes the chats that changed to this phone. Also called as the app leaves the screen.
    func flush() {
        saving?.cancel()
        saving = nil
        guard let owner = storeOwner else { dirty.removeAll(); return }
        let batch = dirty.map { ($0, messages[$0] ?? []) }
        dirty.removeAll()
        defaults.set(reads.mapValues { NSNumber(value: $0) }, forKey: "social.reads." + owner)
        Task.detached(priority: .utility) { ChatStore.save(owner: owner, batch) }
    }

    /// The chats this account has on this phone, read once after signing in.
    private func openStore() async {
        guard let owner = me, storeOwner != owner else { return }
        flush()
        storeOwner = owner
        messages = [:]
        unread = [:]
        reads = (defaults.dictionary(forKey: "social.reads." + owner) ?? [:]).compactMapValues { ($0 as? NSNumber)?.int64Value }
        let stored = await Task.detached(priority: .userInitiated) { ChatStore.load(owner: owner) }.value
        guard storeOwner == owner else { return }
        for (conv, list) in stored {
            // What was still on its way when the app closed never went
            let settled = list.map { m -> ChatMessage in
                guard m.pending else { return m }
                var copy = m
                copy.pending = false
                copy.failed = "Not sent. Tap to try again."
                return copy
            }
            merge(conv, settled)
        }
        dirty.removeAll()
    }

    /// The newest message of each private chat, the latest first.
    var privateChats: [ChatMessage] {
        messages.compactMap { conv, list in conv.hasPrefix("dm:") ? list.last : nil }.sorted { $0.at > $1.at }
    }

    private func path(of conv: String) -> String {
        conv.hasPrefix("dm:") ? "/v1/chat/dm/" + friendId(of: conv) : "/v1/chat/ch/" + conv.dropFirst(3)
    }

    /// Fetches what's new in a chat. True when older messages may be on the server.
    func loadLatest(_ conv: String) async -> Bool {
        let newest = messages[conv]?.last(where: { !$0.isLocal })?.at
        // Always the newest page: messages that came in live before the chat was opened
        // must not stand in for the history before them
        guard let r = try? await call("GET", path(of: conv)) else { return false }
        let page = r.at("messages").arr
        putAll(page)
        let more = r.at("more").bool == true
        // Away for more than a page: fill the gap between this phone's newest and that page
        if let newest, more, let pageOldest = page.first?.at("at").int64, pageOldest > newest {
            var cursor = newest
            for _ in 0..<20 {
                guard let gap = try? await call("GET", path(of: conv) + "?after=\(cursor)").at("messages").arr else { break }
                putAll(gap)
                guard let last = gap.last?.at("at").int64, last < pageOldest else { break }
                cursor = last
            }
        }
        return more
    }

    /// Fetches the page before the oldest message here; false when there's no more on the server.
    func loadOlder(_ conv: String) async -> Bool {
        guard let before = messages[conv]?.first(where: { !$0.isLocal })?.at,
              let r = try? await call("GET", path(of: conv) + "?before=\(before)") else { return false }
        putAll(r.at("messages").arr)
        return r.at("more").bool == true
    }

    func markRead(_ conv: String) {
        // Past the newest message here, even when this phone's clock runs behind the server's
        let at = max(nowMs(), (messages[conv]?.last?.at ?? 0) + 1)
        reads[conv] = at
        if unread[conv] != nil { unread[conv] = nil }
        MessageAlerts.clear(conv)
        // The other devices on this account count it read too (at most every couple of seconds a chat)
        if at - (readSent[conv] ?? 0) > 2_000 {
            readSent[conv] = at
            dirty.insert(conv)
            send(["t": "read", "conv": conv, "at": NSNumber(value: at)])
        }
    }

    /// Read on another device: counts here too, and its notification goes.
    private func readElsewhere(_ conv: String, _ at: Int64) {
        guard at > (reads[conv] ?? 0) else { return }
        reads[conv] = at
        changed(conv)
        if (messages[conv]?.last?.at ?? 0) < at { MessageAlerts.clear(conv) }
    }

    /// Links can't be sent on hidara; the hub refuses them, so it's said before sending.
    static func hasLink(_ text: String) -> Bool {
        text.regexMatches(#"(?i)(https?://|www\.|\b[a-z0-9-]+\.(com|net|org|io|me|gg|ly|co|app|dev|xyz|link|site|tv)\b)"#)
    }

    private static func newCid() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16)) }

    private func envelope(_ conv: String, cid: String) -> JSONObject {
        conv.hasPrefix("dm:") ? ["t": "dm", "to": friendId(of: conv), "cid": cid] : ["t": "ch", "channel": String(conv.dropFirst(3)), "cid": cid]
    }

    private func mine(_ cid: String, _ conv: String, kind: String) -> ChatMessage? {
        guard let profile = Cloud.shared.profile else { return nil }
        let from = Person(id: profile.id, name: profile.name, handle: profile.handle, av: profile.avatarVersion, badge: profile.badge)
        return ChatMessage(id: ChatMessage.local + cid, conv: conv, from: from, kind: kind, body: "", at: nowMs(), pending: true)
    }

    private func fail(_ id: String, _ why: String) {
        guard var m = find(id) else { return }
        m.pending = false
        m.failed = why
        put(m)
    }

    /// Sends a message (text, a song, or both) to a friend ("dm:…") or a channel ("ch:…").
    func sendText(_ conv: String, body: String, song: Song? = nil, replyTo: ChatMessage.Quote? = nil) {
        let text = body.trimmed
        guard !text.isEmpty || song != nil else { return }
        let cid = Self.newCid()
        guard var local = mine(cid, conv, kind: song == nil ? "text" : "song") else { return }
        var meta: [String: String]?
        if conv == "ch:bug-reports" {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            meta = ["app": "hidara iOS", "version": version, "os": "iOS " + UIDevice.current.systemVersion, "device": UIDevice.current.model]
        }
        local.body = text
        local.song = song
        local.meta = meta
        local.reply = replyTo
        put(local)
        var payload = envelope(conv, cid: cid)
        if !text.isEmpty { payload["body"] = text }
        if let song { payload["song"] = ["id": song.id, "data": Cloud.shared.songData(song)] as JSONObject }
        if let meta { payload["meta"] = meta }
        if let replyTo { payload["replyTo"] = replyTo.id }
        if !send(payload) { fail(local.id, "Not connected. Tap to try again.") }
    }

    /// Tries a message that failed again.
    func retry(_ msg: ChatMessage) {
        drop(msg.conv, msg.id)
        if let key = msg.voiceKey {
            guard key.hasPrefix("file:") else { return }
            let file = URL(fileURLWithPath: String(key.dropFirst(5)))
            Task { await sendVoice(msg.conv, file: file, ms: msg.voiceMs, replyTo: msg.reply) }
            return
        }
        sendText(msg.conv, body: msg.body, song: msg.song, replyTo: msg.reply)
    }

    func discard(_ msg: ChatMessage) { drop(msg.conv, msg.id) }

    /// Takes back a message this person sent, for everyone.
    func unsend(_ msg: ChatMessage) { send(["t": "del", "id": msg.id]) }

    /// Reacts to a message, or takes the reaction back when it's the one already there.
    func react(_ msg: ChatMessage, emoji: String) {
        guard let me, msg.isSent else { return }
        let next = msg.reactions[me] == emoji ? "" : emoji
        var copy = msg
        copy.reactions[me] = next.isEmpty ? nil : next
        put(copy)
        send(["t": "react", "id": msg.id, "emoji": next])
    }

    /// Sends a recorded voice message (an .m4a file on this phone, up to a minute).
    /// With a role (Roles.swift): deletes a message in the community, or mutes or bans whoever sent it.
    /// The server checks the role and keeps it for the admin; throws with its words when refused.
    func moderate(_ m: ChatMessage, action: String, hours: Int = 0) async throws {
        let cid = Self.newCid()
        let payload: JSONObject = ["t": "mod", "action": action, "id": m.id, "hours": hours, "cid": cid]
        guard send(payload) else { throw CloudError(message: "Not connected. Try again in a moment.", status: 0) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            jamShares[cid] = c
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.jamShares.removeValue(forKey: cid)?.resume(throwing: CloudError(message: "hidara didn't answer. Try again.", status: 0))
            }
        }
    }

    /// A picture (people whose role allows them) to a friend or a channel, with words under it.
    func sendPicture(_ conv: String, data: Data, type: String, w: Int, h: Int, body: String) async throws {
        guard let token = Cloud.shared.token else { throw CloudError(message: "Sign in to your hidara account first.", status: 401) }
        guard data.count <= 5_000_000 else { throw CloudError(message: "Keep a picture under 5 MB.", status: 413) }
        var request = URLRequest(url: URL(string: CloudAPI.base + "/v1/media")!)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (answer, response) = try await URLSession.shared.data(for: request)
        let json = JSON.parse(answer)
        guard (response as? HTTPURLResponse)?.statusCode == 201, let key = json.at("key").str else {
            throw CloudError(message: json.at("error").str ?? "That picture couldn't be sent.", status: 0)
        }
        var payload = envelope(conv, cid: Self.newCid())
        payload["images"] = [["key": key, "w": w, "h": h] as JSONObject]
        let words = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { payload["body"] = words }
        guard send(payload) else { throw CloudError(message: "Not connected. Try again in a moment.", status: 0) }
    }

    func sendVoice(_ conv: String, file: URL, ms: Int, replyTo: ChatMessage.Quote? = nil) async {
        guard let token = Cloud.shared.token else { return }
        let cid = Self.newCid()
        guard var local = mine(cid, conv, kind: "voice") else { return }
        local.reply = replyTo
        local.voiceKey = "file:" + file.path
        local.voiceMs = ms
        put(local)
        let key: String
        do {
            var request = URLRequest(url: URL(string: CloudAPI.base + "/v1/voice")!)
            request.httpMethod = "POST"
            request.httpBody = try Data(contentsOf: file)
            request.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(String(ms), forHTTPHeaderField: "X-Duration-Ms")
            let (data, response) = try await URLSession.shared.data(for: request)
            let json = JSON.parse(data)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let k = json.at("key").str else {
                throw CloudError(message: json.at("message").str ?? json.at("error").str ?? "That voice message couldn't be sent.", status: 0)
            }
            key = k
        } catch {
            fail(local.id, (error as? CloudError)?.message ?? "Not connected. Tap to try again.")
            return
        }
        // The recording is the server's now; keep this phone's copy as the cached one
        try? FileManager.default.moveItem(at: file, to: Self.voiceCache(key))
        var payload = envelope(conv, cid: cid)
        payload["voice"] = ["key": key, "ms": ms] as JSONObject
        if let replyTo { payload["replyTo"] = replyTo.id }
        if !send(payload) { fail(local.id, "Not connected. Tap to try again.") }
    }

    private static func voiceCache(_ key: String) -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_") + ".m4a")
    }

    /// A voice message's audio as a file here, fetched once and kept in the cache.
    func voiceFile(_ key: String) async -> URL? {
        if key.hasPrefix("file:") {
            let file = URL(fileURLWithPath: String(key.dropFirst(5)))
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
        let file = Self.voiceCache(key)
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard let token = Cloud.shared.token, let url = URL(string: CloudAPI.base + "/v1/" + key),
              case let (data, status)? = try? await HTTP.get(url, headers: ["Authorization": "Bearer \(token)"]),
              status == 200, !data.isEmpty else { return nil }
        try? data.write(to: file)
        return file
    }

    func typingTo(_ friend: String) { send(["t": "typing", "to": friend]) }
    /// Tells a community channel this person is typing.
    func typingIn(_ channel: String) { send(["t": "typing", "channel": channel]) }

    /// Private messages and mentions that arrived while this phone wasn't connected.
    private func catchUp() async {
        if let r = try? await call("GET", "/v1/chat/reads"), let dict = r.at("reads").obj {
            for (conv, at) in dict { if let at = (at as? NSNumber)?.int64Value { readElsewhere(conv, at) } }
        }
        let newest = messages.filter { $0.key.hasPrefix("dm:") }.values.compactMap { $0.last(where: { !$0.isLocal })?.at }.max() ?? 0
        if let r = try? await call("GET", "/v1/chat/inbox?since=\(newest)") { putAll(r.at("messages").arr).forEach(consider) }
        let since = max(defaults.object(forKey: "social.mentionsAt") as? Int64 ?? 0, nowMs() - 7 * 86_400_000)
        if let r = try? await call("GET", "/v1/chat/mentions?since=\(since)") { putAll(r.at("messages").arr).forEach(consider) }
        defaults.set(nowMs(), forKey: "social.mentionsAt")
    }

    /// Tells the person about a message meant for them, when hidara isn't on screen.
    private func consider(_ msg: ChatMessage) {
        guard let me, msg.from.id != me, msg.at > (reads[msg.conv] ?? 0), UIApplication.shared.applicationState != .active else { return }
        let dm = msg.conv.hasPrefix("dm:")
        let why: String
        if dm {
            guard alerts.privateMessages else { return }
            why = "New private message"
        } else if msg.mentionIds.contains(me) {
            guard alerts.mentions else { return }
            why = "Mentioned you"
        } else if msg.reply?.fromId == me {
            guard alerts.replies else { return }
            why = "Replied to you"
        } else if msg.mentionAll {
            guard alerts.everyone else { return }
            why = "Mentioned everyone"
        } else {
            return
        }
        let title = dm ? msg.from.name : "\(msg.from.name) in #\(msg.conv.dropFirst(3))"
        MessageAlerts.show(id: msg.id, title: title, body: alerts.preview ? msg.preview : why, thread: msg.conv)
    }

    // MARK: Chat backups

    /// Every chat on this phone as JSON, to keep somewhere else or bring to a new phone.
    func exportJSON() -> Data {
        let all = messages.values.flatMap { $0 }.filter { !$0.isLocal }.sorted { $0.at < $1.at }
        let list: [JSONObject] = all.map { m in
            var from: JSONObject = ["id": m.from.id, "name": m.from.name]
            if let handle = m.from.handle { from["handle"] = handle }
            var o: JSONObject = ["id": m.id, "conv": m.conv, "at": NSNumber(value: m.at), "kind": m.kind, "body": m.body, "from": from]
            if let song = m.song { o["song"] = ["id": song.id, "data": Cloud.shared.songData(song)] as JSONObject }
            if let q = m.reply { o["reply"] = ["id": q.id, "from": ["id": q.fromId, "name": q.fromName] as JSONObject, "body": q.body] as JSONObject }
            return o
        }
        let root: JSONObject = ["hidara": "chats", "version": 1, "exportedAt": NSNumber(value: nowMs()), "account": me ?? "", "messages": list]
        return (try? JSONSerialization.data(withJSONObject: root)) ?? Data("{}".utf8)
    }

    /// Every chat as plain text, to read anywhere.
    func exportText() -> String {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm"
        var names: [String: String] = [:]
        for f in friends { names[dmConv(f.person.id)] = f.person.name }
        var out = ""
        for conv in messages.keys.sorted() {
            let list = (messages[conv] ?? []).filter { !$0.isLocal }
            if list.isEmpty { continue }
            out += "== " + (conv.hasPrefix("ch:") ? "#" + conv.dropFirst(3) : names[conv] ?? "Private chat") + " ==\n"
            for m in list {
                out += "[" + format.string(from: Date(timeIntervalSince1970: Double(m.at) / 1000)) + "] " + m.from.name + ": " + m.body
                if let song = m.song { out += (m.body.isEmpty ? "" : " ") + "(song: \(song.title) by \(song.artistLine))" }
                out += "\n"
            }
            out += "\n"
        }
        return out
    }

    /// Brings chats back from an export. Returns how many messages were added.
    func importJSON(_ data: Data) throws -> Int {
        guard let me else { return 0 }
        let root = JSON.parse(data)
        guard root.at("hidara").str == "chats" else { throw CloudError(message: "That file isn't a hidara chat backup.", status: 400) }
        let found = root.at("messages").arr.compactMap(message).filter {
            $0.conv.hasPrefix("ch:") || $0.conv.split(separator: ":").map(String.init).contains(me)
        }
        for (conv, batch) in Dictionary(grouping: found, by: \.conv) { merge(conv, batch) }
        return found.count
    }

    // MARK: Wrapped on the profile

    /// Whether this phone counts its YouTube Music history in Wrapped (and on the profile friends see).
    var wrappedHistory: Bool {
        get { defaults.bool(forKey: "wrappedHistory") }
        set { defaults.set(newValue, forKey: "wrappedHistory") }
    }

    /// This year's Wrapped, for the profile (friends see it unless the person hides it). At most once a
    /// day. With `wrappedHistory` on, the one with this phone's YouTube Music history goes too (friends
    /// see that one); `historyOff` takes it away again. A device without that history leaves it as it is.
    func publishWrapped(force: Bool = false, historyOff: Bool = false) async {
        if !force, Date().timeIntervalSince1970 - defaults.double(forKey: "social.wrappedAt") < 20 * 3600 { return }
        guard var body = Self.share(WrappedStats.make(.year, history: false)) else { return }
        if wrappedHistory, let full = Self.share(WrappedStats.make(.year, history: true)) {
            body["withHistory"] = full
        } else if historyOff {
            body["withHistory"] = NSNull()
        }
        if (try? await call("PUT", "/v1/me/wrapped", body)) != nil { defaults.set(Date().timeIntervalSince1970, forKey: "social.wrappedAt") }
    }

    /// This year's Wrapped in the small shape friends see; nil with nothing played yet.
    private static func share(_ w: WrappedStats) -> JSONObject? {
        let year = Calendar.current.component(.year, from: Date())
        guard w.plays > 0 else { return nil }
        var body: JSONObject = [
            "period": String(year), "minutes": w.minutes, "plays": w.plays, "songs": w.topSongs.count, "streak": w.streak,
            "topSongs": w.topSongs.prefix(5).map { entry -> JSONObject in
                var o: JSONObject = ["title": entry.0.title, "artist": entry.0.artistLine, "plays": entry.1]
                if let t = entry.0.thumbnail, t.hasPrefix("https://") { o["thumb"] = t }
                return o
            },
            "topArtists": w.topArtists.prefix(5).map { ["name": $0.0] as JSONObject },
        ]
        if let peak = w.peakHour { body["topHour"] = peak }
        return body
    }

    // MARK: Presence

    func presenceOf(_ id: String) -> Presence? { presence[id] }

    /// What's playing here, for friends (only when the person shares it).
    func nowPlaying(_ song: Song?, playing: Bool) {
        let share = song.flatMap { $0.id.hasPrefix(LocalMusic.prefix) || !AppSettings.shared.sharePresence ? nil : $0 }
        let on = playing && share != nil
        guard lastNp.0 != share?.id || lastNp.1 != on else { return }
        lastNp = (share?.id, on)
        let s: Any = share.map { ["id": $0.id, "data": Cloud.shared.songData($0)] as JSONObject } ?? NSNull()
        send(["t": "np", "song": s, "playing": on])
    }

    /// Asks the hub which of these people are online; the answer lands in `onlineIds`.
    func askWhoIsOnline(_ ids: [String]) {
        if !ids.isEmpty { send(["t": "who", "ids": Array(ids.prefix(300))]) }
    }

    private func applyPresence(_ e: JSON) {
        guard let uid = e.at("uid").str else { return }
        let np = e.at("np")
        presence[uid] = Presence(online: e.at("online").bool ?? false, song: Cloud.shared.songFrom(np.at("song")),
                                 playing: np.at("playing").bool ?? false, platform: e.at("platform").str, lastActive: e.at("lastActive").int64)
    }

    // MARK: Jams in chats

    /// Asks how a Jam is doing, for its invitation in a chat: several asked together, each again after half a minute.
    func peekJam(_ id: String) {
        if let known = jamPeeks[id], nowMs() - known.at < 30_000 { return }
        if !peekWanted.contains(id) { peekWanted.append(id) }
        guard peeking == nil else { return }
        peeking = Task { [weak self] in
            defer { self?.peeking = nil }
            // Invitations that come on screen while one question is out are asked about in the next
            while let self, !self.peekWanted.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                let ids = Array(self.peekWanted.prefix(30))
                self.peekWanted.removeAll { ids.contains($0) }
                guard let got = try? await self.jams.peek(ids) else { break }
                let at = nowMs()
                for id in ids { self.jamPeeks[id] = JamPeek(jam: got[id], at: at) }
            }
            self?.peekWanted.removeAll()
        }
    }

    /// Puts an invitation to the Jam this phone is in into a chat with a friend ("dm:…") or a
    /// channel ("ch:…"). Throws with the hub's words when it's refused (one a minute, and only
    /// open Jams go in channels).
    func shareJam(_ conv: String) async throws {
        guard Cloud.shared.profile != nil else { throw CloudError(message: "Sign in to your hidara account first.", status: 401) }
        guard let jam = jams.state else { throw CloudError(message: JamClient.Words.ended, status: 0) }
        let cid = Self.newCid()
        var payload = envelope(conv, cid: cid)
        payload["jam"] = jam.id
        guard send(payload) else { throw CloudError(message: "Not connected. Tap to try again.", status: 0) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            jamShares[cid] = c
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.jamShares.removeValue(forKey: cid)?.resume(throwing: CloudError(message: JamClient.Words.noAnswer, status: 0))
            }
        }
    }

    // MARK: The hub

    /// Opens the live connection when signed in with a handle; closes it otherwise.
    func connect() {
        if Samples.on { return }
        guard ready, let token = Cloud.shared.token else { disconnect(); return }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            await self?.openStore()
            while !Task.isCancelled {
                guard let self else { return }
                await self.run(token)
                if Task.isCancelled { break }
                self.attempt += 1
                let wait = min(60.0, pow(2.0, Double(min(self.attempt - 1, 5))))
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// The app is in the background with nothing playing: the live connection closes (it opens
    /// again the moment the app is back) so the phone can sleep. Friends see you as away meanwhile.
    func sleep() {
        guard loop != nil, jams.state == nil else { return }
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        online = false
    }

    func disconnect() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        online = false
        jams.offline()
        if !ready {
            // Signed out, or another account: nothing of the last one stays on screen
            flush()
            storeOwner = nil
            friends = []; incoming = []; outgoing = []; blocked = []
            friendsLoaded = false
            communityLoaded = false
            member = false
            presence = [:]
            messages = [:]
            unread = [:]
            pins = [:]
            jams.reset()
        }
    }

    private func run(_ token: String) async {
        let base = CloudAPI.base.replacingOccurrences(of: "https://", with: "wss://")
        var request = URLRequest(url: URL(string: base + "/v1/live?platform=ios&v=\(CloudAPI.chatVersion)")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        task.resume()
        let keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                try? await task.send(.string("ping"))
            }
        }
        defer {
            keepAlive.cancel()
            online = false
            // The connection dropped: a Jam carries on by the clock until it's back
            jams.offline()
            if socket === task { socket = nil }
        }
        while !Task.isCancelled {
            guard let message = try? await task.receive() else { return }
            guard case .string(let text) = message, text != "pong" else { continue }
            handle(JSON.parse(Data(text.utf8)))
        }
    }

    @discardableResult
    private func send(_ payload: JSONObject) -> Bool {
        if Samples.on { return Samples.hub(payload) }
        guard online, let socket, let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return false }
        socket.send(.string(text)) { _ in }
        return true
    }

    /// Something the hub said, from the made-up hub that stands in for screenshots.
    func receive(_ e: JSON) { handle(e) }

    private func handle(_ e: JSON) {
        switch e.at("t").str {
        case "hello":
            online = true
            attempt = 0
            var found: [String: Presence] = [:]
            for p in e.at("online").arr {
                guard let uid = p.at("uid").str else { continue }
                let np = p.at("np")
                found[uid] = Presence(online: p.at("online").bool ?? false, song: Cloud.shared.songFrom(np.at("song")),
                                      playing: np.at("playing").bool ?? false, platform: p.at("platform").str, lastActive: p.at("lastActive").int64)
            }
            presence = found
            jams.online()
            lastNp = ("\u{0}", false)
            nowPlaying(Player.shared.current, playing: Player.shared.isPlaying)
            Task {
                _ = try? await refreshFriends()
                await catchUp()
                await publishWrapped()
                // Pins may have changed while away
                try? await refreshCommunity()
            }
        case "hold":
            AppHold.shared.apply(e.at("hold"))
        case "jam":
            jams.onEvent(e)
        case "presence":
            applyPresence(e)
        case "msg":
            guard let msg = message(e.at("msg")) else { return }
            put(msg)
            consider(msg)
            // Whoever just sent stops showing as typing
            if msg.conv.hasPrefix("ch:") {
                let id = String(msg.conv.dropFirst(3))
                if channelTyping[id]?.contains(where: { $0.id == msg.from.id }) == true { channelTyping[id]?.removeAll { $0.id == msg.from.id } }
            } else if typing[msg.from.id] != nil {
                typing[msg.from.id] = nil
            }
        case "mod":
            // What someone with a role did went through
            if let cid = e.at("cid").str { jamShares.removeValue(forKey: cid)?.resume() }
        case "ack":
            let cid = e.at("cid").str
            if let cid { jamShares.removeValue(forKey: cid)?.resume() }
            if let cid, let local = find(ChatMessage.local + cid) { drop(local.conv, local.id) }
            if let msg = message(e.at("msg")) { put(msg) }
        case "error":
            guard let why = e.at("message").str else { return }
            let cid = e.at("cid").str
            // An invitation to a Jam that was refused: whoever sent it hears why
            if let cid, let waiting = jamShares.removeValue(forKey: cid) {
                waiting.resume(throwing: CloudError(message: why, status: 0))
                return
            }
            guard let cid else { say(why); return }
            guard let local = find(ChatMessage.local + cid), e.at("code").str != "server" else {
                fail(ChatMessage.local + cid, why)
                return
            }
            // Refused for what it says or when: it goes back into the box, with the reason
            drop(local.conv, local.id)
            rejected = Rejected(conv: local.conv, body: local.body, reason: why)
        case "deleted":
            if let id = e.at("id").str, let msg = find(id) { drop(msg.conv, id) }
        case "read":
            if let conv = e.at("conv").str, let at = e.at("at").int64 { readElsewhere(conv, at) }
        case "react":
            guard let id = e.at("id").str, var msg = find(id) else { return }
            var reactions: [String: String] = [:]
            for (uid, emoji) in e.at("reactions").obj ?? [:] { if let emoji = emoji as? String { reactions[uid] = emoji } }
            msg.reactions = reactions
            put(msg)
        case "typing":
            if let from = e.at("from").str { typing[from] = Date() }
        case "chtyping":
            guard let channel = e.at("channel").str, let from = e.at("from").str, from != me else { return }
            let now = Date()
            let list = (channelTyping[channel] ?? []).filter { $0.id != from && now.timeIntervalSince($0.at) < Self.typingSeconds }
            channelTyping[channel] = list + [Typist(id: from, name: e.at("name").str ?? "Someone", at: now)]
        case "who":
            onlineIds = Set(e.at("online").arr.compactMap(\.str))
        case "friends":
            let event = e.at("event")
            if let by = Person(event.at("by")) {
                if event.at("kind").str == "request" { say("\(by.name) wants to be friends") }
                if event.at("kind").str == "accepted" { say("You and \(by.name) are friends now") }
            }
            Task { _ = try? await refreshFriends() }
        case "member", "channels":
            Task { try? await refreshCommunity() }
        case "pins":
            guard let channel = e.at("channel").str else { return }
            let pinned = e.at("pins").arr.compactMap(message)
            pins[channel] = pinned.isEmpty ? nil : pinned
        case "milestone":
            if let n = e.at("n").int, n > (milestone?.n ?? 0) { milestone = Milestone(n: n, at: e.at("at").int64 ?? nowMs()) }
        case "me":
            Task { await Cloud.shared.refresh() }
        case "kicked":
            Task {
                await Cloud.shared.refresh()
                disconnect()
            }
        default:
            break
        }
    }
}

/// Chats kept on this phone: one file a conversation, under the account they belong to.
private enum ChatStore {
    private struct Saved: Codable {
        var conv: String
        var messages: [ChatMessage]
    }

    private static func folder(_ owner: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("chats", isDirectory: true).appendingPathComponent(stableKey(owner), isDirectory: true)
    }

    static func load(owner: String) -> [String: [ChatMessage]] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(owner), includingPropertiesForKeys: nil)) ?? []
        var out: [String: [ChatMessage]] = [:]
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { continue }
            out[saved.conv] = saved.messages
        }
        return out
    }

    static func save(owner: String, _ batch: [(String, [ChatMessage])]) {
        let dir = folder(owner)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (conv, messages) in batch {
            let file = dir.appendingPathComponent(stableKey(conv) + ".json")
            if messages.isEmpty {
                try? FileManager.default.removeItem(at: file)
            } else if let data = try? JSONEncoder().encode(Saved(conv: conv, messages: messages)) {
                try? data.write(to: file, options: .atomic)
            }
        }
    }
}
