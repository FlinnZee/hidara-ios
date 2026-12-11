import Foundation

/// Made-up friends, chats and a community, so CI can take screenshots of the Friends tab
/// without an account (`-screen chat`, see DemoRoute). The app asks these in place of the
/// account server; nothing is sent anywhere and nothing is kept.
@MainActor
enum Samples {
    private(set) static var on = false
    private static var celebrating = false

    private static let me: JSONObject = ["id": "u-me", "name": "Alex", "handle": "alex", "av": 0]
    private static let maya: JSONObject = ["id": "u-maya", "name": "Maya", "handle": "maya.k", "av": 0]
    private static let leo: JSONObject = ["id": "u-leo", "name": "Leo", "handle": "leo", "av": 0]
    private static let sana: JSONObject = ["id": "u-sana", "name": "Sana", "handle": "sana_r", "av": 0]
    private static let ravi: JSONObject = ["id": "u-ravi", "name": "Ravi", "handle": "ravi", "av": 0, "badge": "staff"]
    private static let hidara: JSONObject = ["id": "hidara", "name": "hidara", "handle": "hidara", "av": 0, "badge": "official"]

    private static let minute: Int64 = 60_000
    private static let day: Int64 = 86_400_000

    private static func song(_ id: String, _ title: String, _ artist: String, _ ms: Int) -> JSONObject {
        ["id": id, "data": ["title": title, "artists": artist, "artistIds": "", "durationMs": ms,
                            "thumbnail": "https://i.ytimg.com/vi/\(id)/hqdefault.jpg", "isVideo": false] as JSONObject]
    }

    private static let lights = song("4NRXx6U8ABQ", "Blinding Lights", "The Weeknd", 200_000)
    private static let lucky = song("5NV6Rdv1a3I", "Get Lucky", "Daft Punk", 248_000)
    private static let levitating = song("TUVcZfQe-Kw", "Levitating", "Dua Lipa", 203_000)

    /// `celebrate`: the community has just passed a round number of members.
    static func start(celebrate: Bool = false) {
        guard !on else { return }
        celebrating = celebrate
        on = true
        Cloud.shared.showSample(Profile(JSON([
            "id": "u-me", "email": "", "name": "Alex", "bio": "Mostly synths.", "handle": "alex", "avatarVersion": 0,
            "createdAt": NSNumber(value: nowMs() - 90 * day),
        ] as JSONObject)))
        let social = Social.shared
        social.chatNoticeSeen = true
        social.welcomed = true
        social.milestoneSeen = celebrate ? 0 : 1_000_000
        // The hub's greeting: who's around, and what they're playing
        social.receive(JSON([
            "t": "hello",
            "online": [
                ["uid": "u-maya", "online": true, "platform": "android", "np": ["song": lights, "playing": true] as JSONObject] as JSONObject,
                ["uid": "u-leo", "online": true, "platform": "desktop", "np": ["song": lucky, "playing": true] as JSONObject] as JSONObject,
                ["uid": "u-ravi", "online": true, "platform": "ios"] as JSONObject,
            ],
        ] as JSONObject))
        Task {
            for conv in ["dm:u-maya:u-me", "dm:u-leo:u-me", "ch:general", "ch:announcements"] { _ = await social.loadLatest(conv) }
        }
    }

    private static func room(host: Bool, _ now: Int64) -> JSONObject {
        [
            "id": "7K2Q9F", "title": "Friday night", "access": "friends", "host": host ? "u-me" : "u-maya",
            "members": host ? [me, maya, leo, sana] : [maya, me, leo, sana],
            "queue": [
                ["qid": "q1", "song": lights, "by": host ? me : maya] as JSONObject,
                ["qid": "q2", "song": lucky, "by": leo] as JSONObject,
                ["qid": "q3", "song": levitating, "by": host ? maya : me] as JSONObject,
                ["qid": "q4", "song": song("fHI8X4OXluQ", "Save Your Tears", "The Weeknd", 215_000), "by": host ? me : maya, "auto": true] as JSONObject,
            ],
            "perms": ["add": true, "control": !host, "remove": false] as JSONObject,
            "lines": [
                ["kind": "joined", "from": leo, "body": "", "at": NSNumber(value: now - 15 * minute)] as JSONObject,
                ["kind": "list", "from": host ? me : maya, "body": "24", "at": NSNumber(value: now - 14 * minute)] as JSONObject,
                ["kind": "added", "from": leo, "body": "Get Lucky", "at": NSNumber(value: now - 10 * minute)] as JSONObject,
            ],
            "index": 0, "qid": "q1", "playing": true, "pos": 42_000, "at": NSNumber(value: now), "startedAt": NSNumber(value: now - 20 * minute),
        ]
    }

    /// A Jam with a few people in it, hosted by a friend or by this phone.
    static func startJam(host: Bool) {
        let jams = Social.shared.jams
        jams.onEvent(JSON(["t": "jam", "ev": "state", "jam": room(host: host, nowMs())] as JSONObject))
        for (from, body) in [(maya, "turn it up"), (me, "this one never gets old"), (leo, "adding Daft Punk next")] {
            jams.onEvent(JSON(["t": "jam", "ev": "say", "id": "7K2Q9F", "from": from, "body": body, "at": NSNumber(value: nowMs())] as JSONObject))
        }
    }

    private static func summary(_ id: String, _ title: String, _ access: String, _ host: JSONObject, _ count: Int, _ song: JSONObject) -> JSONObject {
        ["id": id, "title": title, "access": access, "host": host, "count": count, "song": song, "playing": true,
         "startedAt": NSNumber(value: nowMs() - 20 * minute)]
    }

    /// What the hub would answer to something sent up the live connection: only questions about Jams get one.
    static func hub(_ payload: JSONObject) -> Bool {
        guard payload["t"] as? String == "jam", let op = payload["op"] as? String else { return true }
        let friday = summary("7K2Q9F", "Friday night", "friends", maya, 4, lights)
        var answer: JSONObject?
        switch op {
        case "list":
            answer = ["ev": "list", "jams": [friday, summary("LOF1AM", "Late night lo-fi", "open", sana, 12, levitating)],
                      "left": 3, "again": 0, "perDay": 4, "max": 50, "on": true]
        case "peek":
            answer = ["ev": "peek", "jams": ["7K2Q9F": friday] as JSONObject]
        default:
            break
        }
        if var answer {
            answer["t"] = "jam"
            let event = JSON(answer)
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                Social.shared.jams.onEvent(event)
            }
        }
        return true
    }

    /// What the account server would answer.
    static func answer(_ method: String, _ path: String) -> JSON {
        guard method == "GET" else { return JSON([:] as JSONObject) }
        let route = path.components(separatedBy: "?")[0]
        let now = nowMs()
        switch route {
        case "/v1/friends":
            return JSON([
                "friends": [friend(maya, lights, now), friend(leo, lucky, now), friend(ravi, nil, now - 3 * 3_600_000), friend(sana, levitating, now - 2 * day)],
                "incoming": [["id": "u-noor", "name": "Noor", "handle": "noor", "av": 0, "since": NSNumber(value: now)] as JSONObject],
                "outgoing": [] as [JSONObject], "blocked": [] as [JSONObject],
            ] as JSONObject)
        case "/v1/community":
            var community: JSONObject = [
                "member": true, "banned": false, "members": celebrating ? 5_000 : 1_284,
                "channels": [
                    channel("announcements", "News from hidara", "announce"), channel("general", "Say hello", "text"),
                    channel("help", "Ask anything about the app", "text"), channel("bug-reports", "Something broke? Tell us", "text"),
                    channel("feature-requests", "What should hidara do next", "text"), channel("music", "What are you listening to", "text"),
                ],
                "pins": ["general": [message("p1", "ch:general", hidara, "Welcome. Be kind, and share songs with song cards.", now - 20 * day)]] as JSONObject,
            ]
            if celebrating { community["milestone"] = ["n": 5_000, "at": NSNumber(value: now)] as JSONObject }
            return JSON(community)
        case "/v1/community/members":
            return JSON(["members": [maya, leo, ravi, sana, me]] as JSONObject)
        case "/v1/chat/dm/u-maya":
            return JSON(["messages": mayaChat(now), "more": false] as JSONObject)
        case "/v1/chat/dm/u-leo":
            return JSON(["messages": [message("l1", "dm:u-leo:u-me", leo, "that playlist you sent is so good", now - 5 * 3_600_000)], "more": false] as JSONObject)
        case "/v1/chat/ch/general":
            return JSON(["messages": general(now), "more": false] as JSONObject)
        case "/v1/chat/ch/announcements":
            return JSON(["messages": [
                message("a1", "ch:announcements", hidara, "hidara 0.17 is out: Jams, voice messages and reactions. https://hidara.pages.dev", now - 2 * day,
                        more: ["kind": "image", "attach": ["images": [["key": "media/sample", "w": 1600, "h": 900] as JSONObject]] as JSONObject,
                               "reactions": ["u-maya": "❤️", "u-leo": "❤️", "u-sana": "👍"] as JSONObject]),
            ], "more": false] as JSONObject)
        case "/v1/boards":
            return JSON(boards(now))
        case "/v1/users/u-maya":
            return JSON(["profile": [
                "id": "u-maya", "name": "Maya", "handle": "maya.k", "av": 0, "bio": "Night drives and long albums.",
                "joined": NSNumber(value: now - 200 * day), "friends": 23, "relation": "friends", "community": true,
                "recent": [["song": lucky, "at": NSNumber(value: now - 3_600_000)] as JSONObject,
                           ["song": levitating, "at": NSNumber(value: now - 2 * 3_600_000)] as JSONObject],
                "wrapped": ["period": "2026", "minutes": 18_432, "plays": 5_210, "streak": 12,
                            "topSongs": [["title": "Blinding Lights", "artist": "The Weeknd"], ["title": "Get Lucky", "artist": "Daft Punk"],
                                         ["title": "Levitating", "artist": "Dua Lipa"]],
                            "topArtists": [["name": "The Weeknd"], ["name": "Daft Punk"], ["name": "Dua Lipa"]]] as JSONObject,
            ] as JSONObject] as JSONObject)
        default:
            return JSON([:] as JSONObject)
        }
    }

    /// A week's main board: Maya first, you sixth, a long list under the podium.
    private static func boards(_ now: Int64) -> JSONObject {
        var people: [(JSONObject, Int)] = [(maya, 9_348), (leo, 8_711), (sana, 6_570), (ravi, 4_010)]
        let names = ["Nethmi", "Kavindu", "Dilini", "Isuru", "Tharu", "Sahan", "Ishara", "Nadee", "Pasan", "Hiru", "Chamod", "Yasas"]
        for (i, name) in names.enumerated() {
            people.append((["id": "u-\(i)", "name": name, "handle": name.lowercased(), "av": 0, "og": i % 4 == 0] as JSONObject, 3_200 - i * 190))
        }
        people.insert((me, 3_150), at: 5)
        let top: [JSONObject] = people.enumerated().map { i, p in
            var row = p.0
            row["rank"] = i + 1
            row["ms"] = NSNumber(value: Int64(p.1) * minute)
            return row
        }
        return [
            "period": "week", "cat": "all", "total": 2_255,
            "season": ["week": 2_919, "startsAt": NSNumber(value: now - 3 * day), "endsAt": NSNumber(value: now + 2 * day + 9 * 3_600_000)] as JSONObject,
            "top": top,
            "me": ["listed": true, "rank": 6, "ms": NSNumber(value: Int64(3_150) * minute), "toNext": NSNumber(value: Int64(51) * minute),
                   "toPodium": NSNumber(value: Int64(3_421) * minute)] as JSONObject,
            "mine": ["all": ["rank": 6], "en": ["rank": 3], "si": ["rank": 12], "love": ["rank": 2]] as JSONObject,
            "last": [] as [JSONObject],
        ]
    }

    private static func friend(_ person: JSONObject, _ last: JSONObject?, _ active: Int64) -> JSONObject {
        var entry = person
        entry["since"] = NSNumber(value: active - 30 * day)
        entry["lastActive"] = NSNumber(value: active)
        if let last { entry["recent"] = [["song": last] as JSONObject] }
        return entry
    }

    private static func channel(_ id: String, _ topic: String, _ kind: String) -> JSONObject {
        ["id": id, "name": id, "topic": topic, "kind": kind, "slowS": 0]
    }

    private static func message(_ id: String, _ conv: String, _ from: JSONObject, _ body: String, _ at: Int64, more: JSONObject = [:]) -> JSONObject {
        var m: JSONObject = ["id": id, "conv": conv, "from": from, "kind": "text", "body": body, "at": NSNumber(value: at)]
        for (key, value) in more { m[key] = value }
        return m
    }

    private static func mayaChat(_ now: Int64) -> [JSONObject] {
        let conv = "dm:u-maya:u-me"
        return [
            message("m1", conv, maya, "have you heard the new one?", now - day - 50 * minute),
            message("m2", conv, maya, "this is on repeat", now - day - 49 * minute, more: ["kind": "song", "song": lights]),
            message("m3", conv, me, "ok this is great", now - day - 40 * minute,
                    more: ["reply": ["id": "m2", "from": maya, "body": "this is on repeat"] as JSONObject, "reactions": ["u-maya": "❤️"] as JSONObject]),
            message("m4", conv, maya, "", now - 30 * minute, more: ["kind": "voice", "voice": ["key": "voice/sample", "ms": 12_000] as JSONObject]),
            message("m5", conv, me, "sending you one back", now - 26 * minute, more: ["kind": "song", "song": lucky]),
            message("m6", conv, maya, "perfect, that bass line", now - 25 * minute, more: ["reactions": ["u-me": "😂"] as JSONObject]),
            message("m7", conv, maya, "", now - 4 * minute, more: ["kind": "jam", "jam": [
                "id": "7K2Q9F", "title": "Friday night", "access": "friends", "host": maya,
            ] as JSONObject]),
            message("m8", conv, me, "in. give me two minutes", now - 3 * minute),
        ]
    }

    private static func general(_ now: Int64) -> [JSONObject] {
        let conv = "ch:general"
        return [
            message("g1", conv, sana, "morning everyone", now - 3 * 3_600_000),
            message("g2", conv, ravi, "Morning. The update is rolling out today, tell us how the lyrics feel.", now - 3 * 3_600_000 + 2 * minute,
                    more: ["reactions": ["u-sana": "👍", "u-leo": "👍", "u-me": "🙏"] as JSONObject]),
            message("g3", conv, leo, "@alex you have to try 8D with headphones", now - 50 * minute,
                    more: ["mentions": ["ids": ["u-me"]] as JSONObject]),
            message("g4", conv, me, "doing it right now", now - 48 * minute, more: ["reply": ["id": "g3", "from": leo, "body": "@alex you have to try 8D with headphones"] as JSONObject]),
            message("g5", conv, maya, "what a song", now - 12 * minute, more: ["kind": "song", "song": levitating]),
            message("g6", conv, maya, "anyone up for a Jam later?", now - 11 * minute),
        ]
    }
}
