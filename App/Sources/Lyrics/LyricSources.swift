import Foundation
import os

/// What a song is called, cleaned for a lyrics search.
struct LyricsQuery: Sendable {
    let title: String
    let artist: String
    let album: String?
    let durationMs: Int?
    let videoId: String?

    var seconds: Int { (durationMs ?? 0) / 1000 }
}

/// A source's answer: LRC text when it was timed, plain text when not.
struct FoundLyrics: Sendable {
    let text: String
    let synced: Bool
}

/// A timed word, before it's written out as LRC.
struct TimedWord {
    var text: String
    var start: Int
    var end: Int
}

/// A timed line: its words when the source had them, or just its text.
struct TimedLine {
    var start: Int
    var text: String
    var words: [TimedWord] = []
}

enum LrcWriter {
    static func stamp(_ ms: Int) -> String {
        let t = max(ms, 0)
        return String(format: "%02d:%02d.%02d", t / 60_000, (t / 1000) % 60, (t % 1000) / 10)
    }

    /// Lines as LRC: "[mm:ss.xx]<mm:ss.xx>word <mm:ss.xx>word", or plain line stamps when untimed.
    static func write(_ lines: [TimedLine]) -> String {
        lines.sorted { $0.start < $1.start }.map { line in
            if line.words.isEmpty { return "[\(stamp(line.start))]\(line.text)" }
            return "[\(stamp(line.start))]" + line.words.map { "<\(stamp($0.start))>\($0.text)" }.joined(separator: " ")
        }.joined(separator: "\n")
    }
}

/// Word-timed TTML as timed lines. Each <p> is a line; the timed <span>s in it are syllables,
/// and a word is a run of them with no space in between ("e" + "nough"). Translations,
/// romanisations and backing vocals are left out.
enum Ttml {
    private static let skipped: Set<String> = ["x-translation", "x-roman", "x-bg"]

    private final class Node {
        enum Child {
            case element(Node)
            case text(String)
        }

        let name: String
        let attributes: [String: String]
        var children: [Child] = []
        weak var parent: Node?

        init(name: String, attributes: [String: String], parent: Node?) {
            self.name = name
            self.attributes = attributes
            self.parent = parent
        }

        /// An attribute by its name without a prefix ("role" finds ttm:role).
        func named(_ local: String) -> String? {
            for (key, value) in attributes {
                let bare = key.split(separator: ":").last.map(String.init) ?? key
                if bare == local { return value }
            }
            return nil
        }

        var textContent: String {
            children.map { child -> String in
                switch child {
                case .element(let node): return node.textContent
                case .text(let text): return text
                }
            }.joined()
        }

        var hasTimedInside: Bool {
            children.contains { child in
                if case .element(let node) = child { return node.named("begin") != nil || node.hasTimedInside }
                return false
            }
        }

        func collect(_ tag: String, into out: inout [Node]) {
            for child in children {
                guard case .element(let node) = child else { continue }
                if node.name == tag { out.append(node) }
                node.collect(tag, into: &out)
            }
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let root = Node(name: "", attributes: [:], parent: nil)
        private lazy var current = root

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            let node = Node(name: name, attributes: attributes, parent: current)
            current.children.append(.element(node))
            current = node
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            current = current.parent ?? root
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            current.children.append(.text(string))
        }
    }

    /// Collects syllables into words as the line is read.
    private struct Words {
        var done: [TimedWord] = []
        private var text = ""
        private var start = -1
        private var end = -1

        mutating func close() {
            let word = text.trimmed
            if !word.isEmpty, start >= 0 { done.append(TimedWord(text: word, start: start, end: end)) }
            text = ""
            start = -1
        }

        mutating func syllable(_ piece: String, from: Int, to: Int) {
            if piece.first?.isWhitespace == true { close() }
            if start < 0 { start = from }
            text += piece.trimmed
            end = to
            if piece.last?.isWhitespace == true { close() }
        }

        /// Text between spans: a space ends the word, anything else (a comma) sticks to it.
        mutating func between(_ piece: String) {
            if piece.trimmed.isEmpty { close() } else if start >= 0 { text += piece.trimmed }
        }
    }

    static func parse(_ ttml: String) -> [TimedLine] {
        guard let data = ttml.data(using: .utf8) else { return [] }
        let parser = XMLParser(data: data)
        let reader = Reader()
        parser.delegate = reader
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return [] }
        var paragraphs: [Node] = []
        reader.root.collect("p", into: &paragraphs)
        return paragraphs.compactMap(readLine).sorted { $0.start < $1.start }
    }

    private static func readLine(_ p: Node) -> TimedLine? {
        var words = Words()
        walk(p, &words)
        words.close()
        let begin = p.named("begin").flatMap(time)
        guard let first = words.done.first else {
            // Timed by the line only
            let text = p.textContent.trimmed
            guard !text.isEmpty, let begin else { return nil }
            return TimedLine(start: begin, text: text)
        }
        return TimedLine(start: min(begin ?? first.start, first.start), text: words.done.map(\.text).joined(separator: " "), words: words.done)
    }

    private static func walk(_ node: Node, _ words: inout Words) {
        for child in node.children {
            switch child {
            case .text(let text):
                words.between(text)
            case .element(let element):
                if let role = element.named("role"), skipped.contains(role) { continue }
                if let from = element.named("begin").flatMap(time), let to = element.named("end").flatMap(time), !element.hasTimedInside {
                    let text = element.textContent
                    if !text.trimmed.isEmpty { words.syllable(text, from: from, to: to) }
                } else {
                    walk(element, &words)
                }
            }
        }
    }

    /// Clock values in milliseconds: 27.395, 1:05.20, 1:02:03.4, 500ms or 2.5s.
    static func time(_ value: String) -> Int? {
        var raw = value.trimmed
        if raw.isEmpty { return nil }
        if raw.hasSuffix("ms") { return Double(raw.dropLast(2)).map { Int($0) } }
        if raw.hasSuffix("s") { raw.removeLast() }
        var seconds = 0.0
        for part in raw.split(separator: ":", omittingEmptySubsequences: false) {
            guard let n = Double(part) else { return nil }
            seconds = seconds * 60 + n
        }
        return Int(seconds * 1000)
    }
}

/// The sources themselves. Each answers nil when it has nothing.
enum LyricSources {
    private static let agent = ["User-Agent": "hidara/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1") (iOS; https://hidara.pages.dev)",
                                "Accept": "application/json"]

    private static func text(_ url: URL) async -> String? {
        guard let (data, status) = try? await HTTP.get(url, headers: agent, session: HTTP.quick), (200..<300).contains(status) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func json(_ url: URL) async -> JSON? {
        guard let body = await text(url), let data = body.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else { return nil }
        return JSON.parse(data)
    }

    private static func isTrue(_ value: JSON) -> Bool { value.bool == true || value.str == "true" }

    /// Glues timed syllables into words, the source's own spaces marking where words end.
    private static func syllablesToWords(_ syllables: [TimedWord]) -> [TimedWord] {
        var out: [TimedWord] = []
        var current = ""
        var start = 0, end = 0
        func flush() {
            let text = current.trimmed
            if !text.isEmpty { out.append(TimedWord(text: text, start: start, end: end)) }
            current = ""
        }
        for s in syllables {
            if s.text.trimmed.isEmpty { flush(); continue }
            if s.text.first?.isWhitespace == true { flush() }
            if current.isEmpty { start = s.start }
            current += s.text.trimmed
            end = s.end
            if s.text.last?.isWhitespace == true { flush() }
        }
        flush()
        return out
    }

    static func decodeEntities(_ text: String) -> String {
        var out = text
        for pattern in ["&#x([0-9a-fA-F]+);", "&#(\\d+);"] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let radix = pattern.contains("x") ? 16 : 10
            let ns = out as NSString
            var result = ""
            var at = 0
            for match in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: at, length: match.range.location - at))
                if let code = UInt32(ns.substring(with: match.range(at: 1)), radix: radix), let scalar = Unicode.Scalar(code) {
                    result.unicodeScalars.append(scalar)
                }
                at = match.range.location + match.range.length
            }
            out = result + ns.substring(from: at)
        }
        return out
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// What a body of text turned out to be: TTML, LRC (word stamped or not), or plain words.
    static func classify(_ text: String) -> FoundLyrics? {
        var content = text.replacingOccurrences(of: "\u{FEFF}", with: "").trimmed
        if content.range(of: "&lt;tt", options: .caseInsensitive) != nil {
            content = content.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
        }
        if content.isEmpty { return nil }
        if content.regexMatches(#"<tt[\s>]"#, options: .caseInsensitive) {
            let lines = Ttml.parse(content)
            return lines.isEmpty ? nil : FoundLyrics(text: LrcWriter.write(lines), synced: true)
        }
        if content.regexMatches(#"(?m)^\[\d{1,3}:\d{1,2}"#) { return FoundLyrics(text: decodeEntities(content), synced: true) }
        if content.hasPrefix("<") { return nil }
        return FoundLyrics(text: content, synced: false)
    }

    // MARK: BetterLyrics

    /// Apple Music TTML for a name and length, no key or login.
    static func betterLyrics(_ q: LyricsQuery) async -> FoundLyrics? {
        let url = URL.make("https://lyrics-api.boidu.dev/getLyrics", [
            ("s", q.title), ("a", q.artist),
            ("d", q.seconds > 0 ? String(q.seconds) : nil),
            ("al", q.album?.nilIfBlank),
        ])
        guard let body = await text(url) else { return nil }
        var ttml: String? = body
        if let data = body.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            let root = JSON.parse(data)
            ttml = root.at("ttml").str ?? root.at("lyrics").str
        }
        guard let ttml, let found = classify(ttml), found.synced else { return nil }
        return found
    }

    // MARK: LyricsPlus

    private static let plusMirrors = [
        "https://lyricsplus.prjktla.my.id",
        "https://lyricsplus.atomix.one",
        "https://lyricsplus.binimum.org",
        "https://lyricsplus.prjktla.workers.dev",
        "https://lyricsplus-seven.vercel.app",
        "https://lyrics-plus-backend.vercel.app",
    ]
    private static let plusLastGood = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// Every mirror at once, the first real answer wins, and the winner is asked first next time.
    static func lyricsPlus(_ q: LyricsQuery) async -> FoundLyrics? {
        var hosts = plusMirrors
        if let good = plusLastGood.withLock({ $0 }) { hosts = [good] + plusMirrors.filter { $0 != good } }
        return await withTaskGroup(of: (String, FoundLyrics?).self) { group in
            for host in hosts { group.addTask { (host, await plus(host, q)) } }
            for await (host, found) in group {
                guard let found else { continue }
                plusLastGood.withLock { $0 = host }
                group.cancelAll()
                return found
            }
            return nil
        }
    }

    private static func plus(_ host: String, _ q: LyricsQuery) async -> FoundLyrics? {
        let url = URL.make("\(host)/v2/lyrics/get", [
            ("title", q.title), ("artist", q.artist),
            ("duration", q.seconds > 0 ? String(q.seconds) : nil),
            ("album", q.album?.nilIfBlank),
        ])
        guard let root = await json(url) else { return nil }
        var lines: [TimedLine] = []
        for line in root.at("lyrics").arr {
            guard let start = line.at("time").double.map({ Int($0) }) else { continue }
            var syllables: [TimedWord] = []
            for s in line.at("syllabus").arr {
                guard let text = s.at("text").str, let t = s.at("time").double.map({ Int($0) }) else { continue }
                syllables.append(TimedWord(text: text, start: t, end: t + Int(s.at("duration").double ?? 0)))
            }
            let words = syllablesToWords(syllables)
            if let first = words.first {
                lines.append(TimedLine(start: min(start, first.start), text: words.map(\.text).joined(separator: " "), words: words))
            } else if let text = line.at("text").str?.nilIfBlank {
                lines.append(TimedLine(start: start, text: text.trimmed))
            }
        }
        if !lines.contains(where: { !$0.text.trimmed.isEmpty }) { return nil }
        // Line-synced answers come back stamped zero when the source has no timing at all
        if lines.allSatisfy({ $0.start == 0 }) { return FoundLyrics(text: lines.map(\.text).joined(separator: "\n"), synced: false) }
        return FoundLyrics(text: LrcWriter.write(lines), synced: true)
    }

    // MARK: KuGou

    private static let kuGouStamp = #"\[\d{1,3}:\d{2}[.:]\d{2,3}\]"#

    private static func stripBrackets(_ s: String) -> String {
        s.regexReplace("[(（].*?[)）]", with: "").trimmed.nilIfBlank ?? s
    }

    /// Find the recording's hash, find lyrics for it, download them (base64 LRC).
    static func kuGou(_ q: LyricsQuery) async -> FoundLyrics? {
        let keyword = "\(stripBrackets(q.title)) - \(stripBrackets(q.artist))"
        var candidate: (String, String)?
        for hash in await kuGouHashes(keyword, seconds: q.seconds) {
            if let first = await kuGouCandidates(hash: hash).first { candidate = first; break }
        }
        if candidate == nil { candidate = await kuGouCandidates(keyword: keyword, seconds: q.seconds).first }
        guard let candidate, let lrc = await kuGouDownload(id: candidate.0, key: candidate.1) else { return nil }
        return FoundLyrics(text: lrc, synced: true)
    }

    private static func kuGouHashes(_ keyword: String, seconds: Int) async -> [String] {
        let url = URL.make("https://mobileservice.kugou.com/api/v3/search/song", [
            ("version", "9108"), ("plat", "0"), ("pagesize", "8"), ("showtype", "0"), ("keyword", keyword),
        ])
        guard let root = await json(url) else { return [] }
        var found: [(String, Int)] = []
        for item in root.at("data", "info").arr {
            guard let hash = item.at("hash").str else { continue }
            let duration = item.at("duration").int ?? -1
            if seconds > 0, abs(duration - seconds) > 8 { continue }
            found.append((hash, abs(duration - seconds)))
        }
        return found.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private static func kuGouCandidates(hash: String? = nil, keyword: String? = nil, seconds: Int = 0) async -> [(String, String)] {
        var query: [(String, String?)] = [("ver", "1"), ("man", "yes"), ("client", "pc")]
        if let hash {
            query.append(("hash", hash))
        } else if let keyword {
            query.append(("keyword", keyword))
            if seconds > 0 { query.append(("duration", String(seconds * 1000))) }
        } else {
            return []
        }
        guard let root = await json(URL.make("https://lyrics.kugou.com/search", query)) else { return [] }
        return root.at("candidates").arr.compactMap { c in
            guard let id = c.at("id").str ?? c.at("id").int.map(String.init), let key = c.at("accesskey").str else { return nil }
            return (id, key)
        }
    }

    private static func kuGouDownload(id: String, key: String) async -> String? {
        let url = URL.make("https://lyrics.kugou.com/download", [
            ("fmt", "lrc"), ("charset", "utf8"), ("client", "pc"), ("ver", "1"), ("id", id), ("accesskey", key),
        ])
        guard let content = await json(url)?.at("content").str, let data = Data(base64Encoded: content),
              let lrc = String(data: data, encoding: .utf8) else { return nil }
        let clean = stripCredits(lrc)
        return clean.trimmed.isEmpty || isInstrumentalNotice(clean) ? nil : clean
    }

    /// Credits and the title line at either end of a file aren't sung; they go. Never more than a dozen lines from each end.
    static func stripCredits(_ lrc: String) -> String {
        let rows = lrc.components(separatedBy: .newlines).map(\.trimmed).filter { $0.regexMatches(kuGouStamp) }
        func sung(_ row: String) -> String { row.regexReplace(kuGouStamp, with: "").trimmed }
        func credit(_ row: String, opening: Bool) -> Bool {
            let said = sung(row)
            // "作词 : Name", "Composer: Name": a short label, a colon, a name. Or the "Artist - Song" title line.
            return said.isEmpty || said.regexMatches(#"^[^:：]{1,16}\s*[:：]\s*\S"#) || (opening && said.regexMatches(#"^.+\s-\s.+$"#))
        }
        var from = 0
        while from < rows.count, from < 12, credit(rows[from], opening: from == 0) { from += 1 }
        var to = rows.count
        while to > from, rows.count - to < 12, credit(rows[to - 1], opening: false) { to -= 1 }
        return rows[from..<to].joined(separator: "\n")
    }

    /// For a song without words KuGou sends a one-line "纯音乐，请欣赏" (instrumental, enjoy).
    static func isInstrumentalNotice(_ lrc: String) -> Bool {
        let said = lrc.components(separatedBy: .newlines).map { $0.regexReplace(kuGouStamp, with: "").trimmed }.filter { !$0.isEmpty }
        return !said.isEmpty && said.allSatisfy { $0.contains("纯音乐") }
    }

    // MARK: Unison

    /// Listener-contributed lyrics, as TTML, LRC or plain text.
    static func unison(_ q: LyricsQuery) async -> FoundLyrics? {
        let url = URL.make("https://unison.boidu.dev/lyrics", [
            ("song", q.title), ("artist", q.artist), ("album", q.album?.nilIfBlank),
            ("duration", q.seconds > 0 ? String(q.seconds) : nil),
        ])
        guard let root = await json(url), isTrue(root.at("success")) else { return nil }
        let data = root.at("data")
        guard let text = data.at("lyrics").str?.nilIfBlank else { return nil }
        if data.at("syncType").str?.lowercased() == "plain" { return FoundLyrics(text: text, synced: false) }
        return classify(text)
    }

    // MARK: SimpMusic

    /// Keyed on the YouTube video, so it can't hand back another edit's words.
    static func simpMusic(_ q: LyricsQuery) async -> FoundLyrics? {
        guard let video = q.videoId?.nilIfBlank, let url = URL(string: "https://api-lyrics.simpmusic.org/v1/\(video)"),
              let root = await json(url), isTrue(root.at("success")) else { return nil }
        let seconds = q.seconds
        let tracks = root.at("data").arr.filter { seconds <= 0 || abs(($0.at("duration").int ?? 0) - seconds) <= 10 }
        guard let track = tracks.min(by: { abs(($0.at("duration").int ?? 0) - seconds) < abs(($1.at("duration").int ?? 0) - seconds) }) else { return nil }
        if let rich = track.at("richSyncLyrics").str?.nilIfBlank, let found = classify(rich), found.synced { return found }
        if let synced = track.at("syncedLyrics").str?.nilIfBlank { return FoundLyrics(text: decodeEntities(synced), synced: true) }
        if let plain = track.at("plainLyrics").str?.nilIfBlank { return FoundLyrics(text: plain, synced: false) }
        return nil
    }

    // MARK: LRCLIB

    static func lrclib(_ q: LyricsQuery) async -> FoundLyrics? {
        let seconds = q.durationMs.map { String($0 / 1000) }
        let exact = URL.make("https://lrclib.net/api/get", [
            ("track_name", q.title), ("artist_name", q.artist), ("album_name", q.album), ("duration", seconds),
        ])
        if let record = await json(exact), let found = lrclibRecord(record) { return found }
        let search = URL.make("https://lrclib.net/api/search", [("track_name", q.title), ("artist_name", q.artist)])
        guard let results = await json(search) else { return nil }
        let fitting = results.arr.filter { r in
            guard let d = r.at("duration").double, let ms = q.durationMs else { return true }
            return abs(d - Double(ms / 1000)) <= 5
        }
        let timedFirst = fitting.filter { $0.at("syncedLyrics").str != nil } + fitting.filter { $0.at("syncedLyrics").str == nil }
        for r in timedFirst { if let found = lrclibRecord(r) { return found } }
        return nil
    }

    private static func lrclibRecord(_ r: JSON) -> FoundLyrics? {
        if isTrue(r.at("instrumental")) { return nil }
        if let synced = r.at("syncedLyrics").str?.nilIfBlank { return FoundLyrics(text: synced, synced: true) }
        if let plain = r.at("plainLyrics").str?.nilIfBlank { return FoundLyrics(text: plain, synced: false) }
        return nil
    }

    // MARK: YouTube Music

    static func youtube(_ videoId: String?) async -> FoundLyrics? {
        guard let videoId, let page = try? await YouTubeMusic.shared.next(videoId: videoId), let id = page.lyricsBrowseId,
              let text = try? await YouTubeMusic.shared.lyrics(id) else { return nil }
        return FoundLyrics(text: text, synced: false)
    }
}

/// Lyrics from seven places, kept on the phone so they work offline: BetterLyrics and LyricsPlus
/// (word timing), SimpMusic (matched on the video), LRCLIB and KuGou (line timing), Unison
/// (contributed by listeners) and YouTube Music (plain words).
///
/// Auto asks every source at the same time but takes their answers in order, so a quick answer
/// from a lower source never beats a better one still on its way; the first timed answer wins,
/// plain words only when nobody had timing. A miss is remembered for a week.
actor LyricsService {
    static let shared = LyricsService()

    struct Result: Sendable {
        var lyrics: Lyrics
        var offsetMs: Int
    }

    private struct Stored: Codable {
        var source: String
        var text: String?
        var synced: Bool
        var fetchedAt: Int64
        var offsetMs: Int
    }

    /// Auto's order: word timing first, then line timing, plain words last.
    static let order: [LyricsSource] = [.betterlyrics, .lyricsplus, .unison, .lrclib, .kugou, .simpmusic, .youtube]
    private static let week: Int64 = 7 * 24 * 3600 * 1000

    private var memory: [String: Stored] = [:]
    private let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private func file(_ songId: String) -> URL { folder.appendingPathComponent("\(stableKey(songId)).json") }

    private func stored(_ songId: String) -> Stored? {
        if let hit = memory[songId] { return hit }
        guard let data = try? Data(contentsOf: file(songId)), let found = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        memory[songId] = found
        return found
    }

    private func store(_ songId: String, _ found: Lyrics, offsetMs: Int) {
        var text: String?
        var synced = false
        switch found {
        case .synced(_, _, _, let raw): text = raw; synced = true
        case .plain(let words, _): text = words
        case .none: break
        }
        let entry = Stored(source: found.source ?? "none", text: text, synced: synced, fetchedAt: nowMs(), offsetMs: offsetMs)
        memory[songId] = entry
        if let data = try? JSONEncoder().encode(entry) { try? data.write(to: file(songId), options: .atomic) }
    }

    func get(_ song: Song, preference: LyricsSource = .auto, refresh: Bool = false) async -> Result {
        let cached = stored(song.id)
        if !refresh, let cached, cached.source != "none" || nowMs() - cached.fetchedAt < Self.week {
            return Result(lyrics: lyrics(from: cached, song), offsetMs: cached.offsetMs)
        }
        let found = await fetch(song, preference)
        // A failed lookup while offline shouldn't wipe words already kept
        if case .none = found, let cached, cached.source != "none" { return Result(lyrics: lyrics(from: cached, song), offsetMs: cached.offsetMs) }
        store(song.id, found, offsetMs: cached?.offsetMs ?? 0)
        return Result(lyrics: found, offsetMs: cached?.offsetMs ?? 0)
    }

    /// Fetch from one named source, for the source picker; kept only when it found something.
    func from(_ song: Song, source: LyricsSource) async -> Lyrics {
        let found = source == .auto ? await fetch(song, source) : await ask(source, song)
        if found != .none { store(song.id, found, offsetMs: stored(song.id)?.offsetMs ?? 0) }
        return found
    }

    func setOffset(_ songId: String, _ offsetMs: Int) {
        guard var entry = stored(songId) else { return }
        entry.offsetMs = offsetMs
        memory[songId] = entry
        if let data = try? JSONEncoder().encode(entry) { try? data.write(to: file(songId), options: .atomic) }
    }

    /// Everyone at once, answers taken in order: a preferred source first, then the rest.
    private func fetch(_ song: Song, _ preference: LyricsSource) async -> Lyrics {
        var order = Self.order.filter { $0 != preference }
        if preference != .auto { order.insert(preference, at: 0) }
        let asked = order.map { source in (source, Task { await self.ask(source, song) }) }
        defer { asked.forEach { $0.1.cancel() } }
        var plain: Lyrics?
        for (source, answer) in asked {
            let found = await answer.value
            // A source picked by name wins with whatever it has, timed or not
            if source == preference, found != .none { return found }
            switch found {
            case .synced: return found
            case .plain: if plain == nil { plain = found }
            case .none: break
            }
        }
        return plain ?? .none
    }

    /// One source's answer, as hidara lyrics.
    private nonisolated func ask(_ source: LyricsSource, _ song: Song) async -> Lyrics {
        let local = song.id.hasPrefix("local:")
        if local, source == .simpmusic || source == .youtube { return .none }
        guard let query = Self.query(song) else { return .none }
        let found: FoundLyrics?
        switch source {
        case .auto: found = nil
        case .betterlyrics: found = await LyricSources.betterLyrics(query)
        case .lyricsplus: found = await LyricSources.lyricsPlus(query)
        case .simpmusic: found = await LyricSources.simpMusic(query)
        case .lrclib: found = await LyricSources.lrclib(query)
        case .kugou: found = await LyricSources.kuGou(query)
        case .unison: found = await LyricSources.unison(query)
        case .youtube: found = await LyricSources.youtube(query.videoId)
        }
        guard let found else { return .none }
        return Self.lyrics(found.text, synced: found.synced, source: source.rawValue, song)
    }

    private static func lyrics(_ text: String, synced: Bool, source: String, _ song: Song) -> Lyrics {
        if !synced {
            let words = text.trimmed
            return words.isEmpty ? .none : .plain(words, source: source)
        }
        let (lines, wordLevel) = Lrc.parse(text, durationMs: song.durationMs.map { Int($0) })
        if !lines.contains(where: { !$0.text.trimmed.isEmpty }) { return .none }
        // Plain words stamped all at zero aren't timed at all
        if lines.allSatisfy({ $0.start == 0 }) { return .plain(lines.map(\.text).joined(separator: "\n"), source: source) }
        return .synced(lines, wordLevel: wordLevel, source: source, raw: text)
    }

    private func lyrics(from entry: Stored, _ song: Song) -> Lyrics {
        guard let text = entry.text else { return .none }
        return Self.lyrics(text, synced: entry.synced, source: entry.source, song)
    }

    private static func query(_ song: Song) -> LyricsQuery? {
        var artist = (song.artists.first?.name ?? "").trimmed
        if artist.hasSuffix(" - Topic") { artist = String(artist.dropLast(8)).trimmed }
        if artist.isEmpty { return nil }
        let local = song.id.hasPrefix("local:")
        return LyricsQuery(title: Lrc.cleanTitle(song.title).nilIfBlank ?? song.title, artist: artist, album: song.album?.title,
                           durationMs: song.durationMs.map { Int($0) }, videoId: local ? nil : song.id)
    }
}
