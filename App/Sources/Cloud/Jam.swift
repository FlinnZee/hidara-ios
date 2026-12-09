import Foundation
import Observation

// Jams: rooms on hidara's hub where everyone hears the same song at the same moment. No
// sound comes from the server: the room says which song is on and where it was at a moment
// of the server's time, and every phone plays it itself and keeps to that clock.

/// A Jam as a chat shows it: an invitation with a Join button.
struct JamCard: Hashable, Codable {
    var id: String
    var title: String
    var access: String
    var hostName: String
    var hostHandle: String?
}

/// A Jam in a list: enough to decide whether to walk in.
struct JamSummary: Identifiable, Hashable {
    var id: String
    var title: String
    var access: String
    var host: Person
    var count: Int
    var song: Song?
    var playing: Bool
    var startedAt: Int64
}

/// One song in a Jam's queue; `qid` tells two copies of a song apart.
struct JamItem: Identifiable, Hashable {
    var qid: String
    var song: Song
    var byId: String
    var byName: String
    var id: String { qid }
}

/// A line in the room's chat: something said ("say"), or someone coming, going or taking over ("joined", "left", "host").
struct JamLine: Identifiable, Hashable {
    var id: String
    var kind: String
    var from: Person
    var body: String
    var at: Int64
}

/// The room this phone is in. At server time `at` the song was `pos` ms in, and runs on from
/// there while `playing`; `skew` is the server's time minus this phone's.
struct JamState: Equatable {
    var id: String
    var title: String
    var access: String
    var hostId: String
    var mine: Bool
    var members: [Person]
    var queue: [JamItem]
    var index: Int
    var playing: Bool
    var pos: Int64
    var at: Int64
    var done: Bool
    var skew: Int64
    var lines: [JamLine]
    var startedAt: Int64
    var connected: Bool

    var current: JamItem? { queue.indices.contains(index) ? queue[index] : nil }
    var host: Person? { members.first { $0.id == hostId } }
}

/// The Jams this person may walk into, and how many more they may start today.
struct JamList {
    var jams: [JamSummary]
    var left: Int
    var again: Int64
    var perDay: Int
    var max: Int
    var on: Bool
}

/// Keeping to a Jam's clock. Everything here is plain arithmetic.
enum JamClock {
    /// How far off the room's position is heard as "not together".
    static let driftMs: Int64 = 400
    /// A jump needs this long to land before it's judged.
    static let seekRestMs: Int64 = 3_000
    /// The most a jump aims ahead to make up for the time it takes.
    static let leadMaxMs: Int64 = 1_500
    /// A song that's ended here isn't started again for the room's last moments.
    private static let tailMs: Int64 = 1_500

    private static let letters = Set("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// Where the room's song is at this phone's time `now`; below zero, it starts that long from now.
    static func roomPosition(_ jam: JamState, _ now: Int64) -> Int64 {
        jam.playing ? jam.pos + (now + jam.skew - jam.at) : jam.pos
    }

    enum Move: Equatable {
        case none, play, pause
        /// Jump there; when the room is playing, play on from it.
        case seek(Int64)
    }

    /// What this player should do, right now, to be where the room is. `room` is the room's
    /// position now, `here` this player's; `ready` says the song is loaded and can be steered;
    /// `sinceSeek` is how long ago this player last jumped and `lead` how far ahead a jump aims.
    static func syncMove(room: Int64, roomPlaying: Bool, done: Bool, here: Int64, herePaused: Bool, ready: Bool,
                         durationMs: Int64, sinceSeek: Int64, lead: Int64) -> Move {
        if done { return herePaused ? .none : .pause }
        if !roomPlaying {
            if !herePaused { return .pause }
            if ready, abs(here - room) > driftMs { return .seek(max(room, 0)) }
            return .none
        }
        // The song starts in a moment: everyone waits at its beginning
        if room < 0 {
            if !herePaused { return .pause }
            if ready, here > 250 { return .seek(0) }
            return .none
        }
        if !ready { return .none }
        // The room is at the song's end (its host says so in a moment)
        if durationMs > 0, room > durationMs - (herePaused ? tailMs : 0) { return .none }
        let off = abs(here - room)
        if herePaused { return off > driftMs ? .seek(room + lead) : .play }
        if off > driftMs, sinceSeek > seekRestMs { return .seek(room + lead) }
        return .none
    }

    /// A jump takes time, so it lands behind where it aimed. `behind` is how far behind the room
    /// the last jump left this player (negative: ahead); the next one aims that much further.
    static func nextLead(_ lead: Int64, behind: Int64) -> Int64 {
        // Further off than a jump's own delay explains: the song stalled, nothing to learn
        if abs(behind) > 2_500 { return lead }
        return min(max(Int64((Double(lead) + Double(behind) * 0.8).rounded()), 0), leadMaxMs)
    }

    /// A Jam's code the way it's written down and said: JAM-7K2Q9F
    static func code(_ id: String) -> String { "JAM-" + id }

    /// The Jam a typed code names ("jam-7k2q9f", "7K2 Q9F"), or nil when it can't be one.
    static func idOf(_ text: String) -> String? {
        let id = text.trimmed.uppercased().regexReplace(#"^JAM\b"#, with: "").regexReplace(#"[\s\-_.#]"#, with: "")
        return id.count == 6 && id.allSatisfy(letters.contains) ? id : nil
    }

    /// Whether everyone in a Jam could play this song: a song from YouTube Music, not a file on this phone.
    static func streamable(_ song: Song) -> Bool {
        !song.id.hasPrefix(LocalMusic.prefix) && song.id.regexMatches(#"^[A-Za-z0-9_-]{11}$"#)
    }
}

/// This phone's side of Jams. It holds the room as the hub last described it and this phone's
/// measure of the server's clock; the player does the playing. It rides on the live
/// connection: `send` passes a message to the hub, false when there's none.
@MainActor
@Observable
final class JamClient {
    /// The Jam this phone is in, or nil.
    private(set) var state: JamState? {
        didSet { if state != oldValue { onChange(state) } }
    }

    /// The room changed, or was left: the player follows.
    @ObservationIgnored var onChange: (JamState?) -> Void = { _ in }

    @ObservationIgnored var send: (JSONObject) -> Bool = { _ in false }
    /// Something to tell the person, such as why the hub refused, or why a Jam ended.
    @ObservationIgnored var onNotice: (String) -> Void = { _ in }

    @ObservationIgnored private var room: JamState?
    /// The server's time minus this phone's, from the quickest answer so far.
    @ObservationIgnored private var skew: Int64 = 0
    @ObservationIgnored private var bestTrip = Int64.max
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var lineCount = 0
    @ObservationIgnored private var lastAddNote: Int64 = 0
    @ObservationIgnored private var waiting: [String: [Waiter]] = [:]
    @ObservationIgnored private var asked = 0

    private struct Waiter {
        let id: Int
        let continuation: CheckedContinuation<Any, Error>
    }

    private static let access: Set<String> = ["open", "friends", "invite"]
    private static let linesKept = 100
    private static let addMax = 10

    private var me: String? { Cloud.shared.profile?.id }
    var active: Bool { room != nil }

    func notice(_ text: String) { onNotice(text) }

    private func announce() {
        guard var r = room else { state = nil; return }
        r.mine = r.hostId == me
        r.skew = skew
        r.connected = connected
        state = r
    }

    /// The connection is up: set the clock again, and walk back into the room this phone was in.
    func online() {
        connected = true
        bestTrip = .max
        syncClock()
        if let r = room {
            _ = send(message("join", ["id": r.id]))
            announce()
        }
    }

    /// The connection dropped: the song carries on by the clock; the room is asked for again once it's back.
    func offline() {
        guard connected else { return }
        connected = false
        for key in Array(waiting.keys) { refuse(key, Words.offline) }
        if room != nil { announce() }
    }

    /// Signed out, or another account: the room isn't this person's any more.
    func reset() {
        guard room != nil else { return }
        room = nil
        announce()
    }

    /// A few quick questions about the time; the fastest round trip gives the truest answer.
    private func syncClock() {
        Task {
            for _ in 0..<4 {
                _ = send(message("time", ["c": NSNumber(value: nowMs())]))
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func message(_ op: String, _ more: JSONObject = [:]) -> JSONObject {
        var m = more
        m["t"] = "jam"
        m["op"] = op
        return m
    }

    /// Asks the hub and waits for its answer. `share`: the question is the same whoever asks (the
    /// list of Jams), so two screens asking at once wait for one answer instead of one being dropped.
    private func ask<T>(_ key: String, _ message: JSONObject, share: Bool = false) async throws -> T {
        if !(share && !(waiting[key] ?? []).isEmpty) {
            refuse(key, Words.again)
            guard send(message) else { throw CloudError(message: Words.offline, status: 0) }
        }
        asked += 1
        let id = asked
        let value = try await withCheckedThrowingContinuation { (c: CheckedContinuation<Any, Error>) in
            waiting[key, default: []].append(Waiter(id: id, continuation: c))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.timedOut(key, id)
            }
        }
        guard let typed = value as? T else { throw CloudError(message: Words.failed, status: 0) }
        return typed
    }

    private func timedOut(_ key: String, _ id: Int) {
        guard let i = waiting[key]?.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiting[key]?.remove(at: i)
        waiter?.continuation.resume(throwing: CloudError(message: Words.noAnswer, status: 0))
    }

    @discardableResult
    private func settle(_ key: String, _ value: Any) -> Bool {
        guard let list = waiting.removeValue(forKey: key), !list.isEmpty else { return false }
        list.forEach { $0.continuation.resume(returning: value) }
        return true
    }

    @discardableResult
    private func refuse(_ key: String, _ text: String) -> Bool {
        guard let list = waiting.removeValue(forKey: key), !list.isEmpty else { return false }
        list.forEach { $0.continuation.resume(throwing: CloudError(message: text, status: 0)) }
        return true
    }

    // MARK: What the hub says

    private func itemOf(_ o: JSON) -> JamItem? {
        guard let qid = o.at("qid").str, let track = Cloud.shared.songFrom(o.at("song")) else { return nil }
        return JamItem(qid: qid, song: track, byId: o.at("by", "id").str ?? "", byName: o.at("by", "name").str ?? "Someone")
    }

    private func summaryOf(_ o: JSON) -> JamSummary? {
        guard let id = o.at("id").str, let host = Person(o.at("host")), let access = o.at("access").str, Self.access.contains(access) else { return nil }
        return JamSummary(id: id, title: o.at("title").str ?? "Jam", access: access, host: host, count: o.at("count").int ?? 0,
                          song: Cloud.shared.songFrom(o.at("song")), playing: o.at("playing").bool ?? false, startedAt: o.at("startedAt").int64 ?? 0)
    }

    private func people(_ e: JSON) -> [Person] { e.at("members").arr.compactMap(Person.init) }

    /// Where the room is: the song by its id in the queue (a song may have been dropped ahead of it).
    private func clocked(_ r: JamState, _ e: JSON) -> JamState {
        var next = r
        let at = e.at("qid").str.flatMap { qid in r.queue.firstIndex { $0.qid == qid } }
        let last = max(r.queue.count - 1, 0)
        next.index = at ?? min(max(e.at("index").int ?? 0, 0), last)
        next.playing = e.at("playing").bool ?? false
        next.pos = e.at("pos").int64 ?? 0
        next.at = e.at("at").int64 ?? (nowMs() + skew)
        next.done = e.at("done").bool ?? false
        return next
    }

    private func lined(_ r: JamState, _ kind: String, _ from: Person, _ body: String, _ at: Int64) -> JamState {
        var next = r
        lineCount += 1
        next.lines = Array((r.lines + [JamLine(id: "\(at):\(from.id):\(lineCount)", kind: kind, from: from, body: body, at: at)]).suffix(Self.linesKept))
        return next
    }

    /// A message from the hub about Jams ({t: "jam", ev: …}).
    func onEvent(_ e: JSON) {
        let r = room
        switch e.at("ev").str {
        case "time":
            guard let sent = e.at("c").int64, let server = e.at("s").int64 else { return }
            let t = nowMs()
            let trip = t - sent
            if trip < 0 || trip >= bestTrip { return }
            bestTrip = trip
            skew = server + trip / 2 - t
            if r != nil { announce() }
        case "state":
            let j = e.at("jam")
            guard let id = j.at("id").str, let access = j.at("access").str, Self.access.contains(access) else { return }
            let fresh = r?.id != id
            let next = JamState(
                id: id, title: j.at("title").str ?? "Jam", access: access, hostId: j.at("host").str ?? "", mine: false,
                members: people(j), queue: j.at("queue").arr.compactMap(itemOf),
                index: 0, playing: false, pos: 0, at: 0, done: false, skew: skew,
                // Walking back in after the connection dropped keeps what was said
                lines: fresh ? [] : (r?.lines ?? []),
                startedAt: j.at("startedAt").int64 ?? nowMs(), connected: connected)
            room = clocked(next, j)
            if fresh { syncClock() }
            announce()
            if let state { settle("state", state) }
        case "play":
            guard let r, e.at("id").str == r.id else { return }
            room = clocked(r, e)
            announce()
        case "queue":
            guard var r, e.at("id").str == r.id else { return }
            if let drop = e.at("drop").str { r.queue.removeAll { $0.qid == drop } }
            if let remove = e.at("remove").str { r.queue.removeAll { $0.qid == remove } }
            let add = e.at("add")
            if let item = itemOf(add.at("item")), !r.queue.contains(where: { $0.qid == item.qid }) {
                let at = min(max(add.at("at").int ?? r.queue.count, 0), r.queue.count)
                r.queue.insert(item, at: at)
                // Whoever added it hears that it went in (once for a handful added together)
                let t = nowMs()
                if item.byId == me, t - lastAddNote > 2_000 {
                    lastAddNote = t
                    notice(Words.added)
                }
            }
            room = clocked(r, e)
            announce()
        case "people":
            guard let r, e.at("id").str == r.id else { return }
            let members = people(e)
            var next = r
            next.members = members
            next.hostId = e.at("host").str ?? r.hostId
            let t = nowMs()
            if let joined = Person(e.at("joined")), !r.members.contains(where: { $0.id == joined.id }) {
                next = lined(next, "joined", joined, "", t)
            }
            if let left = r.members.first(where: { $0.id == e.at("left").str }), !members.contains(where: { $0.id == left.id }) {
                next = lined(next, "left", left, "", t)
            }
            if next.hostId != r.hostId, let host = next.host { next = lined(next, "host", host, "", t) }
            room = next
            announce()
        case "say":
            guard let r, e.at("id").str == r.id, let from = Person(e.at("from")), let body = e.at("body").str else { return }
            room = lined(r, "say", from, body, e.at("at").int64 ?? nowMs())
            announce()
        case "ended":
            guard let r, e.at("id").str == r.id else { return }
            room = nil
            announce()
            if let words = endedWords(e.at("reason").str, mine: r.hostId == me) { notice(words) }
        case "list":
            settle("list", JamList(jams: e.at("jams").arr.compactMap(summaryOf), left: e.at("left").int ?? 0, again: e.at("again").int64 ?? 0,
                                   perDay: e.at("perDay").int ?? 4, max: e.at("max").int ?? 50, on: e.at("on").bool ?? true))
        case "peek":
            var found: [String: JamSummary] = [:]
            for (id, value) in e.at("jams").obj ?? [:] {
                if let summary = summaryOf(JSON(value)) { found[id] = summary }
            }
            settle("peek", found)
        case "error":
            let text = e.at("message").str ?? Words.failed
            let op = e.at("op").str
            let code = e.at("code").str
            // The room this phone was in is gone (it ended while the connection was down)
            if op == "join", r != nil, (waiting["state"] ?? []).isEmpty, code == "jam_gone" || code == "jam_no" {
                room = nil
                announce()
                notice(Words.ended)
                return
            }
            let key: String? = op == "start" || op == "join" ? "state" : op == "list" ? "list" : op == "peek" ? "peek" : nil
            if let key, refuse(key, text) { return }
            notice(text)
        default:
            break
        }
    }

    /// Why a Jam ended, in words; nil when it needs none (this person moved to another room or
    /// device). `mine`: this person was its host, so "the host" is them.
    private func endedWords(_ reason: String?, mine: Bool) -> String? {
        switch reason {
        case "moved": return nil
        case "host": return mine ? Words.endedMine : Words.endedHost
        case "kicked": return Words.endedKicked
        case "admin": return Words.endedAdmin
        default: return Words.ended
        }
    }

    // MARK: What this person does

    func list() async throws -> JamList { try await ask("list", message("list"), share: true) }

    /// How the Jams of some invitations are doing now; a Jam that's over is left out.
    func peek(_ ids: [String]) async throws -> [String: JamSummary] {
        if ids.isEmpty { return [:] }
        return try await ask("peek", message("peek", ["ids": Array(ids.prefix(30))]))
    }

    /// Opens a Jam; `track` (what's playing here) carries on in it at `positionMs`.
    @discardableResult
    func start(title: String, access: String, track: Song?, positionMs: Int64, playing: Bool) async throws -> JamState {
        let first = track.flatMap { JamClock.streamable($0) ? $0 : nil }
        return try await ask("state", message("start", [
            "title": title.trimmed,
            "access": access,
            "song": first.map { ["id": $0.id, "data": Cloud.shared.songData($0)] as JSONObject } ?? NSNull(),
            "pos": NSNumber(value: first != nil ? max(positionMs, 0) : 0),
            "playing": first != nil && playing,
        ]))
    }

    @discardableResult
    func join(_ id: String) async throws -> JamState { try await ask("state", message("join", ["id": id])) }

    func leave() {
        guard room != nil else { return }
        _ = send(message("leave"))
        room = nil
        announce()
    }

    private func act(_ message: JSONObject) {
        guard room != nil else { return }
        if !send(message) { notice(Words.offline) }
    }

    /// The host steers: "play", "pause", "seek" (to `positionMs`), "next", "prev" or "jump" (to `qid`).
    func control(_ action: String, positionMs: Int64? = nil, qid: String? = nil, ended: Bool = false) {
        var m: JSONObject = ["do": action]
        if let positionMs { m["pos"] = NSNumber(value: max(positionMs, 0)) }
        if let qid { m["qid"] = qid }
        if ended { m["ended"] = true }
        act(message("ctl", m))
    }

    /// Adds songs to the room's queue (`next`: straight after the one playing). Returns how many went.
    @discardableResult
    func add(_ songs: [Song], next: Bool = false) -> Int {
        guard room != nil else { return 0 }
        let playable = Array(songs.filter(JamClock.streamable).prefix(Self.addMax))
        if playable.count < min(songs.count, Self.addMax) { notice(songs.count == 1 ? Words.localOne : Words.localSome) }
        // Played next, the last one sent ends up first: send them backwards to keep their order
        for song in next ? playable.reversed() : playable {
            var m: JSONObject = ["song": ["id": song.id, "data": Cloud.shared.songData(song)] as JSONObject]
            if next { m["next"] = true }
            act(message("add", m))
        }
        return playable.count
    }

    func remove(_ qid: String) { act(message("remove", ["qid": qid])) }

    func say(_ body: String) {
        let text = body.trimmed
        if !text.isEmpty { act(message("say", ["body": text])) }
    }

    func kick(_ uid: String) { act(message("kick", ["uid": uid])) }

    func end() { act(message("end")) }

    /// What the Jam client says to the person.
    enum Words {
        static let offline = "Jams need a connection. Check yours and try again."
        static let noAnswer = "hidara didn\u{2019}t answer. Try again."
        static let again = "That was asked again."
        static let failed = "That didn\u{2019}t work. Try again."
        static let endedHost = "The host ended the Jam."
        static let endedMine = "You ended the Jam."
        static let endedKicked = "The host took you out of the Jam."
        static let endedAdmin = "This Jam was ended by hidara."
        static let ended = "The Jam has ended."
        static let localOne = "Only songs everyone can stream go in a Jam, not files from this phone."
        static let localSome = "Songs from this phone were left out: everyone in a Jam has to be able to stream them."
        static let added = "Added to the Jam"
    }
}
