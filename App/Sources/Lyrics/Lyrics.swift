import Foundation

struct LyricLine: Hashable, Identifiable {
    var id: Int
    var start: Double   // seconds
    var end: Double
    var text: String
}

enum Lyrics: Equatable {
    case synced([LyricLine], source: String)
    case plain(String, source: String)
    case none

    var source: String? {
        switch self {
        case .synced(_, let s), .plain(_, let s): return s
        case .none: return nil
        }
    }
}

/// LRC parsing, the same rules as Android's Lrc.kt (line level; word tags are read and dropped).
enum Lrc {
    private static let time = #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#

    private static func seconds(_ min: String, _ sec: String) -> Double {
        (Double(min) ?? 0) * 60 + (Double(sec.replacingOccurrences(of: ":", with: ".")) ?? 0)
    }

    static func parse(_ source: String, duration: Double?) -> [LyricLine] {
        let offsetMs = source.regexFirst(#"(?m)^\[offset:\s*([+-]?\d+)\s*\]"#, options: .caseInsensitive).flatMap(Double.init) ?? 0
        guard let stamp = try? NSRegularExpression(pattern: time) else { return [] }
        var raw: [(Double, String)] = []
        for line in source.components(separatedBy: .newlines) {
            let ns = line as NSString
            let marks = stamp.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let lastMark = marks.last else { continue }
            var body = ns.substring(from: lastMark.range.location + lastMark.range.length)
            body = body.regexReplace(#"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>"#, with: "").regexReplace(#"\s+"#, with: " ").trimmed
            for m in marks {
                let start = max(0, seconds(ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2))) - offsetMs / 1000)
                raw.append((start, body))
            }
        }
        raw.sort { $0.0 < $1.0 }
        return raw.enumerated().map { i, line in
            let end = i + 1 < raw.count ? raw[i + 1].0 : max(line.0 + 4, duration ?? line.0 + 6)
            return LyricLine(id: i, start: line.0, end: end, text: line.1)
        }
    }

    /// The line playing at `time`: the last one that has started. -1 before the first.
    static func active(_ lines: [LyricLine], at time: Double) -> Int {
        var lo = 0, hi = lines.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].start <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }

    /// Strip decorations that never appear in lyric databases' track names.
    static func cleanTitle(_ title: String) -> String {
        title
            .regexReplace(#"\s*[(\[]\s*(feat\.?|ft\.?|with)\s[^)\]]*[)\]]"#, with: "", options: .caseInsensitive)
            .regexReplace(#"\s*[(\[][^)\]]*(official|video|audio|lyrics?|visualizer|remaster(ed)?|mono|stereo)[^)\]]*[)\]]"#, with: "", options: .caseInsensitive)
            .regexReplace(#"\s+-\s+(\d{4}\s+)?remaster(ed)?.*$"#, with: "", options: .caseInsensitive)
            .regexReplace(#"\s+-\s+(single|radio) (version|edit)$"#, with: "", options: .caseInsensitive)
            .trimmed
    }
}

/// Finds lyrics: every source at once, the first timed answer wins (LRCLIB, SimpMusic), else plain words.
actor LyricsService {
    static let shared = LyricsService()
    private var cache: [String: Lyrics] = [:]
    private let agent = ["User-Agent": "hidara/0.1 (iOS; https://hidara.pages.dev)"]

    func lyrics(for song: Song) async -> Lyrics {
        if let hit = cache[song.id] { return hit }
        let found = await fetch(song)
        cache[song.id] = found
        return found
    }

    private func fetch(_ song: Song) async -> Lyrics {
        let title = Lrc.cleanTitle(song.title).nilIfBlank ?? song.title
        let artist = (song.artists.first?.name ?? "").replacingOccurrences(of: " - Topic", with: "").trimmed
        let duration = song.durationMs.map { Double($0) / 1000 }
        return await withTaskGroup(of: (Int, Lyrics).self) { group in
            group.addTask { (0, await self.lrclib(title: title, artist: artist, album: song.album?.title, duration: duration)) }
            group.addTask { (1, await self.simpMusic(song.id, duration: duration)) }
            group.addTask { (2, await self.youtube(song.id)) }
            var answers: [Int: Lyrics] = [:]
            for await (rank, answer) in group {
                answers[rank] = answer
                // A timed answer from the first-ranked source that has one ends the wait
                if case .synced = answer, (0..<rank).allSatisfy({ answers[$0] != nil }) {
                    group.cancelAll()
                    return answer
                }
            }
            for rank in 0..<3 { if case .synced = answers[rank] { return answers[rank]! } }
            for rank in 0..<3 { if case .plain = answers[rank] { return answers[rank]! } }
            return .none
        }
    }

    private func make(_ text: String, synced: Bool, source: String, duration: Double?) -> Lyrics {
        if synced {
            let lines = Lrc.parse(text, duration: duration)
            if lines.contains(where: { !$0.text.isEmpty }), !lines.allSatisfy({ $0.start == 0 }) { return .synced(lines, source: source) }
            let words = lines.map(\.text).joined(separator: "\n").trimmed
            return words.isEmpty ? .none : .plain(words, source: source)
        }
        return text.trimmed.isEmpty ? .none : .plain(text.trimmed, source: source)
    }

    private func lrclib(title: String, artist: String, album: String?, duration: Double?) async -> Lyrics {
        guard !artist.isEmpty else { return .none }
        let seconds = duration.map { String(Int($0)) }
        let exact = URL.make("https://lrclib.net/api/get", [("track_name", title), ("artist_name", artist), ("album_name", album), ("duration", seconds)])
        if let record = await HTTP.json(exact, headers: agent, session: HTTP.quick), let found = lrclibRecord(record, duration: duration) { return found }
        let search = URL.make("https://lrclib.net/api/search", [("track_name", title), ("artist_name", artist)])
        guard let results = await HTTP.json(search, headers: agent, session: HTTP.quick) else { return .none }
        let fitting = results.arr.filter { r in
            guard let d = r.at("duration").double, let duration else { return true }
            return abs(d - duration) <= 5
        }.sorted { a, _ in a.at("syncedLyrics").str != nil }
        for r in fitting { if let found = lrclibRecord(r, duration: duration) { return found } }
        return .none
    }

    private func lrclibRecord(_ r: JSON, duration: Double?) -> Lyrics? {
        if r.at("instrumental").bool == true { return nil }
        if let synced = r.at("syncedLyrics").str?.nilIfBlank { return make(synced, synced: true, source: "LRCLIB", duration: duration) }
        if let plain = r.at("plainLyrics").str?.nilIfBlank { return make(plain, synced: false, source: "LRCLIB", duration: duration) }
        return nil
    }

    private func simpMusic(_ videoId: String, duration: Double?) async -> Lyrics {
        guard let root = await HTTP.json(URL(string: "https://api-lyrics.simpmusic.org/v1/\(videoId)")!, headers: agent, session: HTTP.quick) else { return .none }
        let entries = root.at("data").isArray ? root.at("data").arr : [root.at("data")]
        for e in entries {
            if let synced = e.at("syncedLyrics").str?.nilIfBlank { return make(synced, synced: true, source: "SimpMusic", duration: duration) }
        }
        for e in entries {
            if let plain = e.at("plainLyric").str?.nilIfBlank ?? e.at("plainLyrics").str?.nilIfBlank {
                return make(plain, synced: false, source: "SimpMusic", duration: duration)
            }
        }
        return .none
    }

    private func youtube(_ videoId: String) async -> Lyrics {
        guard let page = try? await YouTubeMusic.shared.next(videoId: videoId), let id = page.lyricsBrowseId,
              let text = try? await YouTubeMusic.shared.lyrics(id) else { return .none }
        return make(text, synced: false, source: "YouTube Music", duration: nil)
    }
}
