import Foundation
import Observation

/// A playlist hidara makes for the person, rebuilt every day.
struct Mix: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case daily, mood, custom }
    var id: String
    var kind: Kind
    var title: String
    var subtitle: String
    var songs: [Song]
    var ask: String?
}

/// Daily mixes, mood and era mixes, and mixes the person asks for, made on the phone from their own
/// plays and YouTube Music radios (no server). The same rules as Android's Mixes.kt.
@MainActor
@Observable
final class Mixes {
    static let shared = Mixes()

    private(set) var mixes: [Mix] = []
    private(set) var building = false
    @ObservationIgnored private var recent: [String: [String]] = [:]
    @ObservationIgnored private var builtDay = -1
    @ObservationIgnored private var asks: [(String, String)] = []
    @ObservationIgnored private var songsSinceBuild = 0
    @ObservationIgnored private let startedAt = Date()

    private struct Stored: Codable {
        var mixes: [Mix]
        var recent: [String: [String]]
        var day: Int
        var asks: [[String]]
    }

    private static let mixSize = 30, familiar = 6, dailyMixes = 4, maxMoods = 8

    private struct Mood {
        let key: String, title: String, labels: [String], words: [String], era: Bool
    }

    private static let moods: [Mood] = [
        Mood(key: "energetic", title: "Energetic", labels: ["Pump-up", "Upbeat", "Party", "Workout"],
             words: ["energetic", "energy", "hype", "pump", "pump-up", "upbeat", "workout", "gym", "party", "dance"], era: false),
        Mood(key: "calm", title: "Calm", labels: ["Chill", "Downbeat", "Sleep", "Relax"],
             words: ["calm", "chill", "relax", "relaxing", "soft", "slow", "sleep", "sad", "lofi", "lo-fi"], era: false),
        Mood(key: "90s", title: "90s", labels: ["1990s"], words: ["90s", "90's", "1990s", "nineties"], era: true),
        Mood(key: "2000s", title: "2000s", labels: ["2000s"], words: ["2000", "2000s", "00s", "2000's"], era: true),
        Mood(key: "2010s", title: "2010s", labels: ["2010s"], words: ["2010", "2010s", "10s"], era: true),
        Mood(key: "80s", title: "80s", labels: ["1980s"], words: ["80s", "80's", "1980s", "eighties"], era: true),
        Mood(key: "romance", title: "Romance", labels: ["Romance"], words: ["romance", "romantic", "love"], era: false),
        Mood(key: "focus", title: "Focus", labels: ["Focus"], words: ["focus", "study", "studying", "work"], era: false),
        Mood(key: "2020s", title: "2020s", labels: ["2020s"], words: ["2020s", "new", "latest"], era: true),
    ]

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("mixes.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Stored.self, from: data) {
            mixes = s.mixes
            recent = s.recent
            builtDay = s.day
            asks = s.asks.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
        }
    }

    private static var today: Int { Int(Date().timeIntervalSince1970 / 86_400) }

    func mix(_ id: String) -> Mix? { mixes.first { $0.id == id } }

    /// Home opened: made here only the very first time; the daily remake waits until music plays.
    func refreshIfEmpty() {
        if mixes.isEmpty { Task { await rebuild() } }
    }

    /// A new song started: remake the mixes when they're a day old or enough was heard since.
    func songStarted() {
        songsSinceBuild += 1
        guard Date().timeIntervalSince(startedAt) > 240, !building else { return }
        if builtDay != Self.today || songsSinceBuild >= 40 { Task { await rebuild() } }
    }

    func create(_ ask: String) async -> Mix? {
        let words = ask.trimmed.regexReplace(#"\s+"#, with: " ")
        guard !words.isEmpty else { return nil }
        let id = "c\(nowMs())"
        asks.append((id, words))
        guard let mix = await buildCustom(id: id, ask: words, previous: []) else { save(); return nil }
        mixes.append(mix)
        save()
        return mix
    }

    func delete(_ id: String) {
        asks.removeAll { $0.0 == id }
        mixes.removeAll { $0.id == id }
        save()
    }

    func rebuild() async {
        guard !building else { return }
        building = true
        defer { building = false }
        let made = await buildAll()
        guard !made.isEmpty else { return }
        for mix in made {
            recent[mix.id] = Array((mix.songs.map(\.id) + (recent[mix.id] ?? [])).uniqued().prefix(Self.mixSize * 2))
        }
        mixes = made
        builtDay = Self.today
        songsSinceBuild = 0
        save()
    }

    private func save() {
        let stored = Stored(mixes: mixes, recent: recent, day: builtDay, asks: asks.map { [$0.0, $0.1] })
        let url = Self.file
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(stored) { try? data.write(to: url, options: .atomic) }
        }
    }

    // MARK: Building

    private func stats(from: Int64, to: Int64) -> [(String, Int)] {
        var counts: [String: Int] = [:]
        for p in Library.shared.plays where p.at >= from && p.at < to && !p.skipped { counts[p.songId, default: 0] += 1 }
        return counts.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    private func buildAll() async -> [Mix] {
        let day = Self.today
        let now = nowMs()
        let dayMs: Int64 = 86_400_000
        let library = Library.shared
        let quarter = stats(from: now - 90 * dayMs, to: now + dayMs)
        let plays = Dictionary(uniqueKeysWithValues: quarter)
        let played = quarter.prefix(400).compactMap { library.song($0.0) }
        let favourites = (played + library.likedSongs).uniqued(by: \.id)
        var out: [Mix] = []
        var tuners: [Tuner] = []
        if favourites.count >= 3 {
            let dailies = await dailyMixes(day: day, favourites: favourites, plays: plays)
            out += dailies.map(\.0)
            tuners = dailies.flatMap(\.1)
        }
        out += localMixes(now: now, day: day)
        out += await moodMixes(day: day, tuners: tuners)
        for (id, ask) in asks {
            if let mix = await buildCustom(id: id, ask: ask, previous: Set(recent[id] ?? [])) { out.append(mix) }
        }
        return out
    }

    private func localMixes(now: Int64, day: Int) -> [Mix] {
        let dayMs: Int64 = 86_400_000
        let library = Library.shared
        var out: [Mix] = []
        let month = stats(from: now - 30 * dayMs, to: now + dayMs)
        let onRepeat = month.filter { $0.1 >= 2 }.prefix(Self.mixSize).compactMap { library.song($0.0) }
        if onRepeat.count >= 8 { out.append(Mix(id: "on-repeat", kind: .daily, title: "On repeat", subtitle: artistLine(onRepeat), songs: onRepeat)) }
        let lately = Set(month.map(\.0))
        var rng = SeededRandom(seed: UInt64(day))
        let rediscover = stats(from: now - 365 * dayMs, to: now - 30 * dayMs)
            .filter { $0.1 >= 2 && !lately.contains($0.0) }.prefix(80).compactMap { library.song($0.0) }
            .shuffled(using: &rng).prefix(Self.mixSize)
        if rediscover.count >= 8 {
            out.append(Mix(id: "rediscover", kind: .daily, title: "Rediscover", subtitle: artistLine(Array(rediscover)), songs: Array(rediscover)))
        }
        return out
    }

    private func radio(_ videoId: String?, _ playlistId: String? = nil, _ params: String? = nil) async -> ([Song], [Tuner])? {
        guard let page = try? await YouTubeMusic.shared.next(videoId: videoId, playlistId: playlistId, params: params) else { return nil }
        return (page.songs, page.tuners)
    }

    private func dailyMixes(day: Int, favourites: [Song], plays: [String: Int]) async -> [(Mix, [Tuner])] {
        var groups: [String: [Song]] = [:]
        var order: [String] = []
        for song in favourites {
            guard let artist = song.artists.first?.name.lowercased(), !artist.isEmpty else { continue }
            if groups[artist] == nil { order.append(artist) }
            groups[artist, default: []].append(song)
        }
        var weight: [String: Int] = [:]
        for artist in order {
            var total = 0
            for song in groups[artist] ?? [] { total += (plays[song.id] ?? 0) + 1 }
            weight[artist] = total
        }
        let top = order.sorted { (weight[$0] ?? 0) > (weight[$1] ?? 0) }.prefix(Self.dailyMixes)
        var out: [(Mix, [Tuner])] = []
        for (i, artist) in top.enumerated() {
            let songs = groups[artist] ?? []
            let id = "daily-\(i + 1)"
            let seeds = Array(songs.prefix(6))
            let seed = seeds[(day + i) % seeds.count]
            guard let first = await radio(seed.id) else { continue }
            var discover: [Song] = []
            if day % 2 == 1, let tuner = first.1.first(where: { $0.label == "Discover" }) {
                discover = await radio(nil, tuner.playlistId, tuner.params)?.0 ?? []
            }
            let others: [Song] = songs.filter { $0.id != seed.id }
            let rotated: [Song] = rotate(others, day)
            let familiar: [Song] = Array(rotated.prefix(Self.familiar))
            var second: [Song] = []
            if first.0.count + discover.count < Self.mixSize, seeds.count > 1 {
                let other = seeds[(day + i + 1) % seeds.count]
                if other.id != seed.id { second = await radio(other.id)?.0 ?? [] }
            }
            let known: Set<String> = Set(songs.map { $0.id })
            let fresh = (first.0 + discover + second).filter { !known.contains($0.id) }
            let list = blend(known: [seed] + familiar, fresh: fresh, previous: Set(recent[id] ?? []))
            if list.count >= 10 {
                out.append((Mix(id: id, kind: .daily, title: "Daily Mix \(i + 1)", subtitle: artistLine(list), songs: list), first.1))
            }
        }
        return out
    }

    private func moodMixes(day: Int, tuners: [Tuner]) async -> [Mix] {
        var out: [Mix] = []
        for mood in Self.moods {
            guard out.count < Self.maxMoods else { break }
            let options = tuners.filter { mood.labels.contains($0.label) }.uniqued(by: \.playlistId)
            guard !options.isEmpty else { continue }
            var songs: [Song] = []
            for tuner in rotate(options, day).prefix(2) { songs += await radio(nil, tuner.playlistId, tuner.params)?.0 ?? [] }
            let id = "mood-\(mood.key)"
            let list = blend(known: [], fresh: songs, previous: Set(recent[id] ?? []))
            if list.count >= 10 { out.append(Mix(id: id, kind: .mood, title: mood.title, subtitle: artistLine(list), songs: list)) }
        }
        return out
    }

    /// "calm 90s tamil": search it, then tune the radios of what came up to the words that name a mood or era.
    private func buildCustom(id: String, ask: String, previous: Set<String>) async -> Mix? {
        let words = ask.lowercased()
        func said(_ w: String) -> Bool { words.regexMatches("(?<![\\w'])" + NSRegularExpression.escapedPattern(for: w) + "(?![\\w'])") }
        let asked = Self.moods.filter { $0.words.contains(where: said) }
        let wanted = asked.sorted { !$0.era && $1.era }.flatMap(\.labels)
        var topic = words
        for w in asked.filter({ !$0.era }).flatMap(\.words) {
            topic = topic.regexReplace("(?<![\\w'])" + NSRegularExpression.escapedPattern(for: w) + "(?![\\w'])", with: " ")
        }
        topic = topic.regexReplace(#"\b(mix|songs?|music|playlist)\b"#, with: " ").regexReplace(#"\s+"#, with: " ").trimmed
        let query = (topic.isEmpty ? words : topic) + " songs"
        guard let page = try? await YouTubeMusic.shared.search(query, filter: .songs) else { return nil }
        let found = page.shelves.flatMap(\.items).compactMap(\.song)
        guard !found.isEmpty else { return nil }
        var radios: [Song] = []
        for seed in found.prefix(3) {
            guard let plain = await radio(seed.id) else { continue }
            if let tuned = plain.1.first(where: { wanted.contains($0.label) }), let songs = await radio(nil, tuned.playlistId, tuned.params)?.0 {
                radios += songs
            } else {
                radios += plain.0
            }
        }
        let list = blend(known: Array(found.prefix(Self.familiar)), fresh: radios, previous: previous)
        guard !list.isEmpty else { return nil }
        return Mix(id: id, kind: .custom, title: ask.prefix(1).uppercased() + ask.dropFirst(), subtitle: artistLine(list), songs: list, ask: ask)
    }

    private func rotate<T>(_ list: [T], _ day: Int) -> [T] {
        guard !list.isEmpty else { return list }
        let start = day % list.count
        return Array(list[start...] + list[..<start])
    }

    private func artistLine(_ songs: [Song]) -> String {
        var counts: [String: Int] = [:]
        for s in songs { if let n = s.artists.first?.name.nilIfBlank { counts[n, default: 0] += 1 } }
        let names = counts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        return names.count >= 3 ? "\(names[0]), \(names[1]), \(names[2]) and more" : names.joined(separator: ", ")
    }
}

/// The mix: a few known songs spread through new ones. Songs from the last two days are left out
/// while there are enough others; no artist more than three times.
func blend(known: [Song], fresh: [Song], previous: Set<String>, size: Int = 30) -> [Song] {
    let knownIds = Set(known.map(\.id))
    let candidates = fresh.uniqued(by: \.id).filter { !knownIds.contains($0.id) }
    let unheard = candidates.filter { !previous.contains($0.id) }
    let pool = unheard.count >= size - known.count ? unheard : unheard + candidates.filter { previous.contains($0.id) }
    var perArtist: [String: Int] = [:]
    let newOnes = pool.filter { song in
        guard let artist = song.artists.first?.name.lowercased() else { return true }
        let count = perArtist[artist] ?? 0
        if count >= 3 { return false }
        perArtist[artist] = count + 1
        return true
    }
    var out: [Song] = []
    var k = 0, n = 0
    while out.count < size && (k < known.count || n < newOnes.count) {
        if k < known.count && (out.count % 5 == 0 || n >= newOnes.count) { out.append(known[k]); k += 1 }
        else if n < newOnes.count { out.append(newOnes[n]); n += 1 }
    }
    return out
}

/// A repeatable shuffle (the same order all day).
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

extension Sequence {
    func uniqued<K: Hashable>(by key: (Element) -> K) -> [Element] {
        var seen = Set<K>()
        return filter { seen.insert(key($0)).inserted }
    }
}
