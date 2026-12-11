import Foundation

/// A place on a profile: in the first ten of a board.
struct BoardRank: Hashable {
    var period: String
    var cat: String
    var rank: Int
}

struct BoardEntry: Identifiable, Hashable {
    var rank: Int
    var ms: Int64
    var person: Person
    var id: String { person.id }
}

struct BoardMe {
    var listed = false
    /// Why they aren't listed: "handle", "hidden" (their choice) or "off"; nil when they are.
    var why: String?
    var rank: Int?
    var ms: Int64 = 0
    var toNext: Int64?
    /// Listening still needed to reach the first ten, and the first three.
    var toZone: Int64?
    var toPodium: Int64?
    /// Today's 18 hours are counted: more listening counts from midnight.
    var full = false
}

/// A leaderboard: the first fifty, and where this person stands.
struct Boards {
    var period: String
    var cat: String
    var week = 0
    var endsAt: Int64 = 0
    var top: [BoardEntry] = []
    var total = 0
    var me = BoardMe()
    /// Their place on every board of the period.
    var mine: [String: Int] = [:]
    /// Last week's first three on the main board.
    var last: [BoardEntry] = []

    init(period: String, cat: String) {
        self.period = period
        self.cat = cat
    }

    init(_ o: JSON, period: String, cat: String) {
        self.period = o.at("period").str ?? period
        self.cat = o.at("cat").str ?? cat
        week = o.at("season", "week").int ?? 0
        endsAt = o.at("season", "endsAt").int64 ?? 0
        func entries(_ list: JSON) -> [BoardEntry] {
            list.arr.compactMap { e in
                guard let rank = e.at("rank").int, let person = Person(e) else { return nil }
                return BoardEntry(rank: rank, ms: e.at("ms").int64 ?? 0, person: person)
            }
        }
        top = entries(o.at("top"))
        last = entries(o.at("last"))
        total = o.at("total").int ?? 0
        let m = o.at("me")
        me = BoardMe(listed: m.at("listed").bool ?? false, why: m.at("why").str, rank: m.at("rank").int, ms: m.at("ms").int64 ?? 0,
                     toNext: m.at("toNext").int64, toZone: m.at("toZone").int64, toPodium: m.at("toPodium").int64,
                     full: m.at("full").bool ?? false)
        for (key, value) in o.at("mine").obj ?? [:] {
            if let rank = JSON(value).at("rank").int { mine[key] = rank }
        }
    }
}

/// The boards in the order they're offered, with what each counts.
enum BoardCats {
    static let all: [(id: String, label: String)] = [
        ("all", "Everything"), ("en", "English"), ("si", "Sinhala"), ("hip", "Hip-hop"),
        ("love", "Love songs"), ("night", "After midnight"), ("jam", "In Jams"),
    ]
    static func label(_ id: String) -> String { all.first { $0.id == id }?.label ?? id }

    /// The first ten are the zone everyone is chasing.
    static let zone = 10

    /// Listening time in minutes, like Wrapped: "4,739 min"
    static func listened(_ ms: Int64) -> String {
        let minutes = ms / 60_000
        return minutes < 1 ? "under a minute" : "\(Int(minutes).formatted()) min"
    }

    /// How long until a time, roughly: "2 days 6 h", "5 h 20 m", "12 m"
    static func until(_ at: Int64, now: Int64 = nowMs()) -> String {
        let ms = max(at - now, 0)
        let days = ms / 86_400_000, hours = (ms % 86_400_000) / 3_600_000, minutes = (ms % 3_600_000) / 60_000
        if days > 0 { return "\(days) \(days == 1 ? "day" : "days") \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) m" }
        return "\(minutes) m"
    }
}
