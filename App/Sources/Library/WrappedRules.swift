import Foundation

/// The rules every hidara app counts Wrapped by, so a phone, an iPhone and a PC on one account show
/// the same numbers. The desktop app has them in src/shared/wrappedRules.ts, the Android app in
/// WrappedStats.kt, the account server's leaderboards in boards.js; change them all together.
///
/// - Periods are calendar ones in local time: this week from Monday, this month from the 1st, this
///   year from 1 January, and all time.
/// - A play counts when it wasn't skipped. It counts for what was heard, but never more than the
///   song's length and ten seconds (15 minutes when the length isn't known), and never past an hour.
/// - Plays read back from YouTube Music's history ("ytmusic", "takeout") are not hidara listening:
///   each device reads that history itself, so it's left out unless the person counts it.
/// - Two devices playing at once count once, and a day counts for at most 18 hours (`credited`),
///   the same as on the leaderboards.
/// - Top songs and artists are ranked by plays, then by time.
enum WrappedRules {
    static let unknownLengthCapMs: Int64 = 15 * 60_000
    static let playMaxMs: Int64 = 60 * 60_000
    static let dayCapMs: Double = 18 * 3_600_000
    private static let hour: Int64 = 3_600_000
    private static let day: Int64 = 86_400_000
    /// Sri Lanka's clock (UTC+5:30), where the leaderboards' days turn.
    private static let sl: Int64 = 330 * 60_000

    static func fromHistory(_ source: String) -> Bool { source == "ytmusic" || source == "takeout" }

    /// What a play is worth in Wrapped and on the leaderboards.
    static func heardMs(_ ms: Int64, _ durationMs: Int64?) -> Int64 {
        let length = (durationMs ?? 0) > 0 ? durationMs! + 10_000 : unknownLengthCapMs
        return max(0, min(ms, length, playMaxMs))
    }

    static func hourOf(_ at: Int64) -> Int64 { Int64((Double(at) / Double(hour)).rounded(.down)) }
    static func boardDayOf(_ at: Int64) -> Int64 { Int64((Double(at + sl) / Double(day)).rounded(.down)) }

    /// What each play counts for:
    /// - In a clock hour, plays from more than one device (`source`) count for at most an hour, or for
    ///   what the busiest device played on its own when that is more. One device is never cut.
    /// - A day (Sri Lanka time) counts for at most 18 hours; a longer one counts in proportion.
    static func credited(_ plays: [(at: Int64, ms: Double, source: String)]) -> [Double] {
        var totals: [Int64: Double] = [:]
        var bySource: [Int64: [String: Double]] = [:]
        for p in plays {
            let h = hourOf(p.at)
            totals[h, default: 0] += p.ms
            bySource[h, default: [:]][p.source, default: 0] += p.ms
        }
        var scale: [Int64: Double] = [:]
        for (h, total) in totals {
            let most = bySource[h]?.values.max() ?? total
            scale[h] = total > Double(hour) ? min(total, max(Double(hour), most)) / total : 1
        }
        var days: [Int64: Double] = [:]
        for p in plays { days[boardDayOf(p.at), default: 0] += p.ms * (scale[hourOf(p.at)] ?? 1) }
        return plays.map { p in
            let total = days[boardDayOf(p.at)] ?? 0
            return p.ms * (scale[hourOf(p.at)] ?? 1) * (total > dayCapMs ? dayCapMs / total : 1)
        }
    }

    /// Where a period starts, in local time; nil for all time.
    static func periodStart(_ period: WrappedPeriod, now: Date = Date()) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        cal.firstWeekday = 2
        let today = cal.startOfDay(for: now)
        switch period {
        case .week: return cal.dateInterval(of: .weekOfYear, for: today)?.start
        case .month: return cal.date(from: cal.dateComponents([.year, .month], from: today))
        case .year: return cal.date(from: cal.dateComponents([.year], from: today))
        case .all: return nil
        }
    }

    /// Where a play was heard: "phone", "pc", or the history it was read from.
    static func deviceOf(_ source: String) -> String {
        switch source {
        case "ytmusic", "takeout": return source
        case "phone", "iphone": return "phone"
        default: return "pc"
        }
    }

    /// A song played in hidara is also reported to YouTube Music, so it comes back in that history
    /// as a second play. On each day, a song's history plays only count past the number hidara recorded.
    static func withoutEchoes(_ plays: [Play]) -> [Play] {
        let cal = Calendar.current
        func key(_ p: Play) -> String { "\(cal.startOfDay(for: Date(timeIntervalSince1970: Double(p.at) / 1000)).timeIntervalSince1970)|\(p.songId)" }
        var own: [String: Int] = [:]
        for p in plays where !fromHistory(p.source) { own[key(p), default: 0] += 1 }
        return plays.filter { p in
            guard fromHistory(p.source) else { return true }
            let k = key(p)
            let left = own[k] ?? 0
            if left == 0 { return true }
            own[k] = left - 1
            return false
        }
    }
}

enum WrappedPeriod: String, CaseIterable, Identifiable {
    case week = "This week", month = "This month", year = "This year", all = "All time"
    var id: String { rawValue }
}

/// What kind of song something is, worked out by the account server: its genre, its language, and
/// whether it's a love song. Kept on the phone, asked for a few at a time.
struct SongTag: Codable, Equatable {
    var g: String
    var l: String
    var love: Bool
}

@MainActor
final class SongTags {
    static let shared = SongTags()
    private(set) var tags: [String: SongTag] = [:]
    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("song-tags.json")
    private var asking = false

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: SongTag].self, from: data) { tags = saved }
    }

    /// Asks the server about the songs of a period that have no kind yet, most played first.
    func learn(_ plays: [Play]) async {
        guard !asking, !Samples.on else { return }
        asking = true
        defer { asking = false }
        var count: [String: Int] = [:]
        for p in plays where !p.skipped && !WrappedRules.fromHistory(p.source) && tags[p.songId] == nil && !p.songId.hasPrefix(LocalMusic.prefix) {
            count[p.songId, default: 0] += 1
        }
        let ids = count.sorted { $0.value > $1.value }.prefix(120).map(\.key)
        guard !ids.isEmpty else { return }
        let library = Library.shared
        let songs: [JSONObject] = ids.compactMap { id in
            guard let s = library.song(id) else { return nil }
            return ["id": id, "title": s.title, "artist": s.artists.map(\.name).joined(separator: ", "), "album": s.album?.title ?? ""]
        }
        guard let answer = try? await CloudAPI.call("POST", "/v1/tags", token: nil, body: ["songs": songs]) else { return }
        guard let found = answer.at("tags").obj else { return }
        for (id, value) in found {
            let t = JSON(value)
            guard let g = t.at("g").str else { continue }
            tags[id] = SongTag(g: g, l: t.at("l").str ?? "", love: (t.at("love").bool ?? false) || (t.at("love").int ?? 0) == 1)
        }
        if let data = try? JSONEncoder().encode(tags) { try? data.write(to: file, options: .atomic) }
    }
}

/// The genres and languages the server tags songs with, in words.
enum Kinds {
    static let genres: [String: String] = [
        "hiphop": "Hip-hop", "pop": "Pop", "rnb": "R&B and soul", "rock": "Rock", "indie": "Indie",
        "electronic": "Electronic", "latin": "Latin", "afro": "Afro", "kpop": "K-pop", "jpop": "J-pop",
        "sinhala": "Sinhala", "tamil": "Tamil", "indian": "Indian", "country": "Country and folk",
        "jazz": "Jazz and blues", "classical": "Classical", "reggae": "Reggae", "soundtrack": "Soundtracks", "other": "Other",
    ]
    static let languages: [String: String] = [
        "en": "English", "si": "Sinhala", "ta": "Tamil", "hi": "Hindi", "bn": "Bengali", "pa": "Punjabi",
        "gu": "Gujarati", "te": "Telugu", "kn": "Kannada", "ml": "Malayalam", "ko": "Korean", "ja": "Japanese",
        "zh": "Chinese", "th": "Thai", "ar": "Arabic", "ru": "Russian", "es": "Spanish", "pt": "Portuguese",
        "fr": "French", "de": "German", "it": "Italian", "id": "Indonesian",
    ]
    static func genre(_ id: String) -> String { genres[id] ?? id }
    static func language(_ id: String) -> String { languages[id] ?? id }
}
