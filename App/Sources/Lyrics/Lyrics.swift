import Foundation

/// One sung word and when it's sung, in milliseconds.
struct LyricWord: Hashable {
    var text: String
    var start: Int
    var end: Int
}

struct LyricLine: Hashable, Identifiable {
    var id: Int
    var start: Int
    var end: Int
    var words: [LyricWord]
    var text: String

    init(id: Int, start: Int, end: Int, words: [LyricWord]) {
        self.id = id
        self.start = start
        self.end = end
        self.words = words
        text = words.map(\.text).joined(separator: " ")
    }
}

enum Lyrics: Equatable {
    /// `raw` is the LRC text the lines came from, kept for the offline cache.
    case synced([LyricLine], wordLevel: Bool, source: String, raw: String)
    case plain(String, source: String)
    case none

    var source: String? {
        switch self {
        case .synced(_, _, let s, _), .plain(_, let s): return s
        case .none: return nil
        }
    }

    /// The text, line by line, in the order the panel numbers them.
    var lines: [String] {
        switch self {
        case .synced(let lines, _, _, _): return lines.map(\.text)
        case .plain(let text, _): return text.components(separatedBy: .newlines)
        case .none: return []
        }
    }
}

/// Where lyrics can come from. Auto asks all of them and takes the best answer.
enum LyricsSource: String, CaseIterable, Identifiable {
    case auto, betterlyrics, lyricsplus, simpmusic, lrclib, kugou, unison, youtube

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .betterlyrics: return "BetterLyrics"
        case .lyricsplus: return "LyricsPlus"
        case .simpmusic: return "SimpMusic"
        case .lrclib: return "LRCLIB"
        case .kugou: return "KuGou"
        case .unison: return "Unison"
        case .youtube: return "YouTube Music"
        }
    }

    static func name(_ key: String) -> String { LyricsSource(rawValue: key)?.label ?? key }
}

/// LRC parsing and word timing, the same rules as the desktop and Android apps: real word tags
/// when the file has them, otherwise words are spread across the line weighted by a syllable
/// estimate. Times are in milliseconds.
enum Lrc {
    private static let time = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
    private static let wordTime = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)>"#)
    private static let cjk = try! NSRegularExpression(pattern: "[\u{3040}-\u{30FF}\u{3400}-\u{9FFF}\u{AC00}-\u{D7AF}]")
    private static let vowels = try! NSRegularExpression(pattern: "[aeiouyàáâäãåèéêëìíîïòóôöõùúûüýÿæœ]+")
    private static let syllableMs = 340.0

    private static func ms(_ min: String, _ sec: String) -> Int {
        Int((Double(min) ?? 0) * 60_000 + (Double(sec.replacingOccurrences(of: ":", with: ".")) ?? 0) * 1000)
    }

    /// Rough syllable count; good enough to weight word durations.
    static func syllables(_ word: String) -> Int {
        let clean = String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        if clean.isEmpty { return 0 }
        let range = NSRange(location: 0, length: (clean as NSString).length)
        if cjk.firstMatch(in: clean, range: range) != nil { return clean.count }
        let groups = vowels.numberOfMatches(in: clean, range: range)
        let silentE = clean.count > 2 && clean.hasSuffix("e") && !clean.regexMatches("[aeiouy]e$") ? 1 : 0
        return max(1, groups - silentE)
    }

    static func interpolate(_ text: String, start: Int, end: Int) -> [LyricWord] {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.isEmpty { return [] }
        let weights = tokens.map { Double(syllables($0)) + 0.35 }
        let total = weights.reduce(0, +)
        // Don't smear a short line across a long instrumental gap that follows it
        let span = max(200, min(Double(end - start), max(1100, total * syllableMs)))
        var cursor = Double(start)
        var out: [LyricWord] = []
        for (i, token) in tokens.enumerated() {
            let duration = span * weights[i] / total
            out.append(LyricWord(text: token, start: Int(cursor), end: Int(cursor + duration)))
            cursor += duration
        }
        return out
    }

    private static func wordTags(_ body: String, lineStart: Int) -> (String, [LyricWord]?) {
        let ns = body as NSString
        let marks = wordTime.matches(in: body, range: NSRange(location: 0, length: ns.length))
        guard let first = marks.first else { return (body.trimmed, nil) }
        var words: [LyricWord] = []
        let lead = ns.substring(to: first.range.location).trimmed
        if !lead.isEmpty { words.append(LyricWord(text: lead, start: lineStart, end: lineStart)) }
        for (i, mark) in marks.enumerated() {
            let from = mark.range.location + mark.range.length
            let to = i + 1 < marks.count ? marks[i + 1].range.location : ns.length
            let start = ms(ns.substring(with: mark.range(at: 1)), ns.substring(with: mark.range(at: 2)))
            for piece in ns.substring(with: NSRange(location: from, length: max(to - from, 0))).split(whereSeparator: \.isWhitespace) {
                words.append(LyricWord(text: String(piece), start: start, end: start))
            }
        }
        for i in words.indices {
            words[i].end = i + 1 < words.count ? max(words[i].start, words[i + 1].start) : words[i].start + 600
        }
        return (words.map(\.text).joined(separator: " "), words)
    }

    static func parse(_ source: String, durationMs: Int?) -> (lines: [LyricLine], wordLevel: Bool) {
        let offset = source.regexFirst(#"(?m)^\[offset:\s*([+-]?\d+)\s*\]"#, options: .caseInsensitive).flatMap { Int($0) } ?? 0
        var raw: [(start: Int, text: String, words: [LyricWord]?)] = []
        var wordLevel = false
        for line in source.components(separatedBy: .newlines) {
            let ns = line as NSString
            let stamps = time.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let last = stamps.last else { continue }
            let body = ns.substring(from: last.range.location + last.range.length)
            for stamp in stamps {
                // A positive LRC offset means lyrics should appear earlier
                let start = max(0, ms(ns.substring(with: stamp.range(at: 1)), ns.substring(with: stamp.range(at: 2))) - offset)
                let (text, words) = wordTags(body, lineStart: start)
                if words != nil { wordLevel = true }
                raw.append((start, text, words))
            }
        }
        raw.sort { $0.start < $1.start }
        var lines: [LyricLine] = []
        for (i, line) in raw.enumerated() {
            let end = i + 1 < raw.count ? raw[i + 1].start : max(line.start + 4000, durationMs ?? (line.start + 6000))
            let words = line.words.map { $0.map { LyricWord(text: $0.text, start: $0.start, end: min($0.end, end)) } }
                ?? interpolate(line.text, start: line.start, end: end)
            lines.append(LyricLine(id: i, start: line.start, end: end, words: words))
        }
        return (lines, wordLevel)
    }

    /// The line playing at `ms`: the last one that has started. -1 before the first.
    static func active(_ lines: [LyricLine], at ms: Int) -> Int {
        var lo = 0, hi = lines.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].start <= ms { found = mid; lo = mid + 1 } else { hi = mid - 1 }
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
