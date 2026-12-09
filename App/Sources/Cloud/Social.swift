import Foundation
import Observation
import UIKit

/// Someone on hidara, as anyone may see them: never an email.
struct Person: Hashable, Identifiable {
    var id: String
    var name: String
    var handle: String?
    var av: Int
    var badge: String?

    var avatarURL: String? { av > 0 ? "\(CloudAPI.base)/v1/avatar/\(id)?v=\(av)" : nil }
    var isHidara: Bool { id == "hidara" }

    init(id: String, name: String, handle: String? = nil, av: Int = 0, badge: String? = nil) {
        self.id = id; self.name = name; self.handle = handle; self.av = av; self.badge = badge
    }

    init?(_ j: JSON) {
        guard let id = j.at("id").str else { return nil }
        self.init(id: id, name: j.at("name").str ?? "Someone", handle: j.at("handle").str, av: j.at("av").int ?? 0, badge: j.at("badge").str)
    }
}

struct Presence: Equatable {
    var online: Bool
    var song: Song?
    var playing: Bool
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

struct ChatMessage: Identifiable, Hashable {
    struct Quote: Hashable { var id: String; var fromId: String; var fromName: String; var body: String }
    var id: String
    var conv: String
    var from: Person
    var kind: String
    var body: String
    var song: Song?
    var reply: Quote?
    var reactions: [String: [String]]
    var at: Int64
    var hasVoice: Bool
    var voiceKey: String? = nil
    var voiceMs: Int = 0
    /// Pictures and a link card, on posts from hidara.
    var images: [URL] = []
    var link: LinkCard? = nil
    /// Sent from here and not yet confirmed (cid), or failed with a reason.
    var pending = false
    var failed: String?
}

/// A link on a post from hidara (only hidara can post links).
struct LinkCard: Hashable {
    var url: URL
    var title: String
    var image: URL?
}

struct PublicProfile {
    var person: Person
    var bio: String
    var joined: Int64
    var friends: Int
    /// "me", "friends", "incoming", "outgoing" or "none".
    var relation: String
    var community: Bool
    var recent: [(Song, Int64)]
    var lastActive: Int64?
}

/// Friends, live presence, chat and the community, over the account server and its hub.
/// Chat never touches audio: no sounds, nothing that interrupts the music.
@MainActor
@Observable
final class Social {
    static let shared = Social()

    private(set) var friends: [FriendEntry] = []
    private(set) var incoming: [FriendEntry] = []
    private(set) var outgoing: [FriendEntry] = []
    private(set) var blocked: [Person] = []
    private(set) var presence: [String: Presence] = [:]
    private(set) var messages: [String: [ChatMessage]] = [:]
    private(set) var unread: [String: Int] = [:]
    private(set) var typing: [String: Date] = [:]
    private(set) var channels: [Channel] = []
    private(set) var member = false
    private(set) var banned = false
    private(set) var memberCount = 0
    private(set) var online = false
    var lastError: String?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var reads: [String: Int64] = [:]
    @ObservationIgnored private var lastNp: (String?, Bool) = (nil, false)

    var me: String? { Cloud.shared.profile?.id }
    var ready: Bool { Cloud.shared.signedIn && Cloud.shared.profile?.handle != nil }
    var totalUnread: Int { unread.values.reduce(0, +) + incoming.count }

    static func dmConv(_ a: String, _ b: String) -> String { a < b ? "dm:\(a):\(b)" : "dm:\(b):\(a)" }

    private func call(_ method: String, _ path: String, _ body: JSONObject? = nil) async throws -> JSON {
        guard let token = Cloud.shared.token else { throw CloudError(message: "Sign in first.", status: 401) }
        return try await CloudAPI.call(method, path, token: token, body: body)
    }

    // MARK: Handle and visibility

    func handleProblem(_ handle: String) async -> String? {
        let h = handle.trimmed.replacingOccurrences(of: "@", with: "").lowercased()
        guard let answer = try? await call("GET", "/v1/handle/" + (h.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? h)) else {
            return "Couldn't check that name just now."
        }
        return answer.at("problem").str ?? (answer.at("available").bool == false ? "That name is taken." : nil)
    }

    func setHandle(_ handle: String) async throws {
        _ = try await call("PATCH", "/v1/me", ["handle": handle.trimmed.replacingOccurrences(of: "@", with: "").lowercased()])
        await Cloud.shared.refresh()
        connect()
    }

    // MARK: Friends

    func refreshFriends() async {
        guard let r = try? await call("GET", "/v1/friends") else { return }
        func entries(_ key: String) -> [FriendEntry] {
            r.at(key).arr.compactMap { e in
                guard let p = Person(e) else { return nil }
                let recent = e.at("recent", 0)
                return FriendEntry(person: p, since: e.at("since").int64 ?? 0, lastSong: Cloud.shared.songFrom(recent.at("song")),
                                   lastActive: e.at("lastActive").int64)
            }
        }
        friends = entries("friends")
        incoming = entries("incoming")
        outgoing = entries("outgoing")
        blocked = r.at("blocked").arr.compactMap(Person.init)
        askWhoIsOnline()
    }

    func search(_ query: String) async -> [Person] {
        let q = query.trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return (try? await call("GET", "/v1/users?q=" + q))?.at("users").arr.compactMap(Person.init) ?? []
    }

    func profile(_ id: String) async throws -> PublicProfile {
        let p = try await call("GET", "/v1/users/\(id)").at("profile")
        guard let person = Person(p) else { throw CloudError(message: "That profile couldn't be read.", status: 0) }
        let recent: [(Song, Int64)] = p.at("recent").arr.compactMap { r in
            Cloud.shared.songFrom(r.at("song")).map { ($0, r.at("at").int64 ?? 0) }
        }
        return PublicProfile(person: person, bio: p.at("bio").str ?? "", joined: p.at("joined").int64 ?? 0, friends: p.at("friends").int ?? 0,
                             relation: p.at("relation").str ?? "none", community: p.at("community").bool ?? false,
                             recent: recent, lastActive: p.at("lastActive").int64)
    }

    func addFriend(_ id: String) async throws { _ = try await call("POST", "/v1/friends/\(id)"); await refreshFriends() }
    func removeFriend(_ id: String) async throws { _ = try await call("DELETE", "/v1/friends/\(id)"); await refreshFriends() }
    func block(_ id: String) async throws { _ = try await call("POST", "/v1/blocks/\(id)"); await refreshFriends() }
    func unblock(_ id: String) async throws { _ = try await call("DELETE", "/v1/blocks/\(id)"); await refreshFriends() }

    func report(_ target: String, reason: String, note: String, messageId: String? = nil) async throws {
        var body: JSONObject = ["target": target, "reason": reason, "note": note]
        if let messageId { body["messageId"] = messageId }
        _ = try await call("POST", "/v1/reports", body)
    }

    // MARK: Community

    func refreshCommunity() async {
        guard let r = try? await call("GET", "/v1/community") else { return }
        member = r.at("member").bool ?? false
        banned = r.at("banned").bool ?? false
        memberCount = r.at("members").int ?? 0
        channels = r.at("channels").arr.compactMap { c in
            guard let id = c.at("id").str else { return nil }
            return Channel(id: id, name: c.at("name").str ?? id, topic: c.at("topic").str ?? "", kind: c.at("kind").str ?? "chat",
                           slowS: c.at("slowS").int ?? c.at("slow_s").int ?? 0)
        }
    }

    func joinCommunity() async throws { _ = try await call("POST", "/v1/community/join"); await refreshCommunity() }
    func leaveCommunity() async throws { _ = try await call("POST", "/v1/community/leave"); await refreshCommunity() }

    func members(_ query: String = "") async -> [Person] {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return (try? await call("GET", "/v1/community/members?q=" + q))?.at("members").arr.compactMap(Person.init) ?? []
    }

    // MARK: Chat

    private func message(_ m: JSON) -> ChatMessage? {
        guard let id = m.at("id").str, let conv = m.at("conv").str, let from = Person(m.at("from")) else { return nil }
        var reactions: [String: [String]] = [:]
        if let dict = m.at("reactions").obj {
            for (emoji, ids) in dict { reactions[emoji] = (ids as? [Any])?.compactMap { $0 as? String } ?? [] }
        }
        let r = m.at("reply")
        let quote = r.exists ? ChatMessage.Quote(id: r.at("id").str ?? "", fromId: r.at("from", "id").str ?? "",
                                                 fromName: r.at("from", "name").str ?? "Someone", body: r.at("body").str ?? "") : nil
        return ChatMessage(id: id, conv: conv, from: from, kind: m.at("kind").str ?? "text", body: m.at("body").str ?? "",
                           song: Cloud.shared.songFrom(m.at("song")), reply: quote, reactions: reactions, at: m.at("at").int64 ?? 0,
                           hasVoice: m.at("voice").exists,
                           voiceKey: m.at("voice", "key").str, voiceMs: m.at("voice", "ms").int ?? 0,
                           images: m.at("attach", "images").arr.compactMap { $0.at("key").str }.compactMap { URL(string: CloudAPI.base + "/v1/" + $0) },
                           link: Self.linkOf(m.at("attach", "link")))
    }

    private func store(_ msg: ChatMessage, countUnread: Bool) {
        var list = messages[msg.conv] ?? []
        if let i = list.firstIndex(where: { $0.id == msg.id }) { list[i] = msg; messages[msg.conv] = list; return }
        list.append(msg)
        list.sort { $0.at < $1.at }
        if list.count > 500 { list.removeFirst(list.count - 500) }
        messages[msg.conv] = list
        if countUnread, msg.from.id != me, msg.at > (reads[msg.conv] ?? 0) { unread[msg.conv, default: 0] += 1 }
    }

    private static func linkOf(_ j: JSON) -> LinkCard? {
        guard let url = j.at("url").str.flatMap(URL.init(string:)) else { return nil }
        return LinkCard(url: url, title: j.at("title").str ?? url.host() ?? "",
                        image: j.at("image", "key").str.flatMap { URL(string: CloudAPI.base + "/v1/" + $0) })
    }

    func path(of conv: String) -> String {
        if conv.hasPrefix("dm:") {
            let other = conv.dropFirst(3).split(separator: ":").map(String.init).first { $0 != me } ?? ""
            return "/v1/chat/dm/" + other
        }
        return "/v1/chat/ch/" + conv.dropFirst(3)
    }

    /// The latest page of a conversation.
    func loadLatest(_ conv: String) async {
        guard let r = try? await call("GET", path(of: conv)) else { return }
        for m in r.at("messages").arr { if let msg = message(m) { store(msg, countUnread: false) } }
    }

    /// The page before the oldest message here; false when there's no more.
    func loadOlder(_ conv: String) async -> Bool {
        guard let oldest = messages[conv]?.first?.at, let r = try? await call("GET", path(of: conv) + "?before=\(oldest)") else { return false }
        for m in r.at("messages").arr { if let msg = message(m) { store(msg, countUnread: false) } }
        return r.at("more").bool == true
    }

    func markRead(_ conv: String) {
        unread[conv] = nil
        let at = messages[conv]?.last?.at ?? nowMs()
        reads[conv] = at
        send(["t": "read", "conv": conv, "at": NSNumber(value: at)])
    }

    /// Links can't be sent on hidara; the hub refuses them, so it's said before sending.
    static func hasLink(_ text: String) -> Bool {
        text.regexMatches(#"(?i)(https?://|www\.|\b[a-z0-9-]+\.(com|net|org|io|me|gg|ly|co|app|dev|xyz|link|site|tv)\b)"#)
    }

    func sendText(_ conv: String, body: String, song: Song? = nil, replyTo: ChatMessage.Quote? = nil) {
        let text = body.trimmed
        guard !text.isEmpty || song != nil, let me, let mine = Cloud.shared.profile else { return }
        if Self.hasLink(text) { lastError = "Links can't be sent on hidara."; return }
        let cid = UUID().uuidString.lowercased()
        var payload: JSONObject = ["cid": cid, "body": text]
        if let song { payload["song"] = ["id": song.id, "data": Cloud.shared.songData(song)] as JSONObject }
        if let replyTo { payload["replyTo"] = replyTo.id }
        if conv.hasPrefix("dm:") {
            payload["t"] = "dm"
            payload["to"] = conv.dropFirst(3).split(separator: ":").map(String.init).first { $0 != me } ?? ""
        } else {
            payload["t"] = "ch"
            payload["channel"] = String(conv.dropFirst(3))
        }
        let local = ChatMessage(id: "local-" + cid, conv: conv, from: Person(id: me, name: mine.name, handle: mine.handle, av: mine.avatarVersion),
                                kind: song == nil ? "text" : "song", body: text, song: song, reply: replyTo, reactions: [:], at: nowMs(),
                                hasVoice: false, pending: true)
        store(local, countUnread: false)
        if !send(payload) {
            markFailed(cid, "Not connected. It will need sending again.")
        }
    }

    func retry(_ msg: ChatMessage) {
        messages[msg.conv]?.removeAll { $0.id == msg.id }
        sendText(msg.conv, body: msg.body, song: msg.song, replyTo: msg.reply)
    }

    func discard(_ msg: ChatMessage) { messages[msg.conv]?.removeAll { $0.id == msg.id } }

    func unsend(_ msg: ChatMessage) { send(["t": "del", "id": msg.id]) }

    /// A voice message's audio, kept in the cache folder.
    func voiceFile(_ key: String) async -> URL? {
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("voice-" + stableKey(key))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard let token = Cloud.shared.token,
              case let (data, status)? = try? await HTTP.get(URL(string: CloudAPI.base + "/v1/" + key)!, headers: ["Authorization": "Bearer \(token)"]),
              status == 200 else { return nil }
        try? data.write(to: file)
        return file
    }

    func react(_ msg: ChatMessage, emoji: String) { send(["t": "react", "id": msg.id, "emoji": emoji]) }

    func typingIn(_ conv: String) {
        if conv.hasPrefix("dm:") {
            let other = conv.dropFirst(3).split(separator: ":").map(String.init).first { $0 != me } ?? ""
            send(["t": "typing", "to": other])
        } else {
            send(["t": "typing", "channel": String(conv.dropFirst(3))])
        }
    }

    private func markFailed(_ cid: String, _ why: String) {
        for (conv, list) in messages {
            if let i = list.firstIndex(where: { $0.id == "local-" + cid }) {
                messages[conv]?[i].pending = false
                messages[conv]?[i].failed = why
            }
        }
    }

    /// What arrived while this phone wasn't connected.
    func catchUp() async {
        let since = nowMs() - 7 * 86_400_000
        if let r = try? await call("GET", "/v1/chat/reads"), let dict = r.at("reads").obj {
            for (conv, at) in dict { reads[conv] = (at as? NSNumber)?.int64Value ?? 0 }
        }
        if let r = try? await call("GET", "/v1/chat/inbox?since=\(since)") {
            for m in r.at("messages").arr { if let msg = message(m) { store(msg, countUnread: true) } }
        }
        if let r = try? await call("GET", "/v1/chat/mentions?since=\(since)") {
            for m in r.at("messages").arr { if let msg = message(m) { store(msg, countUnread: true) } }
        }
    }

    // MARK: Wrapped on the profile

    /// This year's Wrapped, for the profile (friends see it unless the person hides it). At most once a day.
    func publishWrapped(force: Bool = false) async {
        let d = UserDefaults.standard
        if !force, Date().timeIntervalSince1970 - d.double(forKey: "social.wrappedAt") < 20 * 3600 { return }
        let year = Calendar.current.component(.year, from: Date())
        let w = WrappedStats.make(since: Calendar.current.date(from: DateComponents(year: year)))
        guard w.plays > 0 else { return }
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
        if (try? await call("PUT", "/v1/me/wrapped", body)) != nil { d.set(Date().timeIntervalSince1970, forKey: "social.wrappedAt") }
    }

    // MARK: Presence

    func presenceOf(_ id: String) -> Presence? { presence[id] }

    /// What's playing here, for friends (only when the person shares it).
    func nowPlaying(_ song: Song?, playing: Bool) {
        guard AppSettings.shared.sharePresence, !(song?.id.hasPrefix(LocalMusic.prefix) ?? false) else { return }
        guard lastNp.0 != song?.id || lastNp.1 != playing else { return }
        lastNp = (song?.id, playing)
        let s: Any = song.map { ["id": $0.id, "data": Cloud.shared.songData($0)] as JSONObject } ?? NSNull()
        send(["t": "np", "song": s, "playing": playing])
    }

    private func askWhoIsOnline() {
        let ids = friends.map(\.person.id)
        if !ids.isEmpty { send(["t": "who", "ids": ids]) }
    }

    private func applyPresence(_ e: JSON) {
        guard let uid = e.at("uid").str else { return }
        let np = e.at("np")
        presence[uid] = Presence(online: e.at("online").bool ?? false, song: Cloud.shared.songFrom(np.at("song")),
                                 playing: np.at("playing").bool ?? false, lastActive: e.at("lastActive").int64)
    }

    // MARK: The hub

    /// Opens the live connection when signed in with a handle; closes it otherwise.
    func connect() {
        guard ready, let token = Cloud.shared.token else { disconnect(); return }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.run(token)
                if Task.isCancelled { break }
                self.attempt += 1
                let wait = min(60.0, pow(2.0, Double(min(self.attempt - 1, 5))))
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        Task {
            await refreshFriends()
            await refreshCommunity()
            await catchUp()
            await publishWrapped()
        }
    }

    func disconnect() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        online = false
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
        defer { keepAlive.cancel(); online = false; if socket === task { socket = nil } }
        while !Task.isCancelled {
            guard let message = try? await task.receive() else { return }
            guard case .string(let text) = message, text != "pong" else { continue }
            handle(JSON.parse(Data(text.utf8)))
        }
    }

    @discardableResult
    private func send(_ payload: JSONObject) -> Bool {
        guard online, let socket, let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return false }
        socket.send(.string(text)) { _ in }
        return true
    }

    private func handle(_ e: JSON) {
        switch e.at("t").str {
        case "hello":
            online = true
            attempt = 0
            for p in e.at("online").arr { applyPresence(p) }
            askWhoIsOnline()
            if let song = Player.shared.current { lastNp = (nil, false); nowPlaying(song, playing: Player.shared.isPlaying) }
        case "presence":
            applyPresence(e)
        case "who":
            for p in e.at("online").arr { applyPresence(p) }
        case "msg":
            if let msg = message(e.at("msg")) {
                messages[msg.conv]?.removeAll { $0.pending && $0.from.id == msg.from.id && $0.body == msg.body }
                store(msg, countUnread: true)
                typing[msg.conv] = nil
                if msg.from.id != me, UIApplication.shared.applicationState != .active,
                   msg.conv.hasPrefix("dm:") || msg.body.contains("@" + (Cloud.shared.profile?.handle ?? "\u{0}")) {
                    MessageAlerts.show(title: msg.from.name, body: msg.body.isEmpty ? (msg.song.map { "♫ " + $0.title } ?? "Sent you something") : msg.body,
                                       thread: msg.conv)
                }
            }
        case "ack":
            if let cid = e.at("cid").str, let msg = message(e.at("msg")) {
                messages[msg.conv]?.removeAll { $0.id == "local-" + cid }
                store(msg, countUnread: false)
            }
        case "error":
            let why = e.at("message").str ?? "That didn't go through."
            if let cid = e.at("cid").str { markFailed(cid, why) } else { lastError = why }
        case "deleted":
            if let id = e.at("id").str, let conv = e.at("conv").str { messages[conv]?.removeAll { $0.id == id } }
        case "react":
            if let id = e.at("id").str, let conv = e.at("conv").str, let i = messages[conv]?.firstIndex(where: { $0.id == id }) {
                var reactions: [String: [String]] = [:]
                for (emoji, ids) in e.at("reactions").obj ?? [:] { reactions[emoji] = (ids as? [Any])?.compactMap { $0 as? String } ?? [] }
                messages[conv]?[i].reactions = reactions
            }
        case "read":
            if let conv = e.at("conv").str { unread[conv] = nil; reads[conv] = e.at("at").int64 ?? nowMs() }
        case "typing":
            if let from = e.at("from").str, let me { typing[Self.dmConv(me, from)] = Date() }
        case "chtyping":
            if let channel = e.at("channel").str { typing["ch:" + channel] = Date() }
        case "friends":
            Task { await refreshFriends() }
        case "member", "channels":
            Task { await refreshCommunity() }
        case "me":
            Task { await Cloud.shared.refresh() }
        case "hold":
            AppHold.shared.apply(e.at("hold"))
        case "kicked":
            disconnect()
            lastError = "Friends and chat were turned off for this account."
        default:
            break
        }
    }
}
