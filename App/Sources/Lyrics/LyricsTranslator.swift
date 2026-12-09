import Foundation

/// Lyric translation and romanisation through Google Translate's public web endpoint (no key, the
/// same one the desktop and Android apps use). Many lines go in one request, joined by a pilcrow,
/// which comes back in both the translation and the romanisation so each maps back to its line.
actor LyricsTranslator {
    static let shared = LyricsTranslator()

    struct Extras: Equatable {
        var translated: [String?]
        var romanised: [String?]
    }

    private var cache: [String: Extras] = [:]
    private static let mark = "¶"

    static func needsRomanising(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            s.properties.isAlphabetic && !(s.value < 0x250 || (0x1E00...0x1EFF).contains(s.value))
        }
    }

    /// Romanisation on the phone itself, for when Google can't be reached.
    static func offline(_ text: String) -> String? {
        guard let latin = text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false),
              !latin.trimmed.isEmpty, !needsRomanising(latin) else { return nil }
        return latin
    }

    func extras(key: String, lines: [String], to: String) async -> Extras? {
        let id = key + "\n" + to
        if let hit = cache[id] { return hit }
        var translated = [String?](repeating: nil, count: lines.count)
        var romanised = [String?](repeating: nil, count: lines.count)
        let todo = lines.enumerated().filter { !$0.element.trimmed.isEmpty }
        var start = 0
        while start < todo.count {
            var end = start, size = 0
            while end < todo.count && size + todo[end].element.count < 1800 { size += todo[end].element.count + 3; end += 1 }
            end = max(end, start + 1)
            let batch = Array(todo[start..<end])
            guard let answer = await request(batch.map { $0.element.trimmed }, to: to) else { break }
            for (j, line) in batch.enumerated() {
                translated[line.offset] = j < answer.0.count ? answer.0[j] : nil
                romanised[line.offset] = j < answer.1.count ? answer.1[j] : nil
            }
            start = end
        }
        let result = Extras(
            translated: lines.indices.map { i in
                guard let t = translated[i]?.nilIfBlank, t.trimmed.caseInsensitiveCompare(lines[i].trimmed) != .orderedSame else { return nil }
                return t
            },
            romanised: lines.indices.map { i in
                guard Self.needsRomanising(lines[i]) else { return nil }
                if let r = romanised[i]?.nilIfBlank, !Self.needsRomanising(r) { return r }
                return Self.offline(lines[i])
            }
        )
        cache[id] = result
        return result
    }

    private func request(_ lines: [String], to: String) async -> ([String?], [String?])? {
        var request = URLRequest(url: URL(string: "https://translate.googleapis.com/translate_a/single?client=gtx&dt=t&dt=rm&sl=auto&tl=\(to)")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "q", value: lines.joined(separator: "\n\(Self.mark)\n"))]
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        guard case let (data, response)? = try? await HTTP.quick.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let root = JSON.parse(data)
        var text = ""
        var roman: String?
        for segment in root.at(0).arr {
            if let first = segment.at(0).str { text += first } else if let r = segment.at(3).str { roman = r }
        }
        func split(_ value: String?) -> [String?] {
            guard let parts = value?.components(separatedBy: Self.mark).map(\.trimmed), parts.count == lines.count else {
                return Array(repeating: nil, count: lines.count)
            }
            return parts
        }
        return (split(text), split(roman))
    }
}

/// The Best Part: the moment people replay most, from YouTube's "most replayed" heat map.
enum BestPart {
    nonisolated(unsafe) private static var cache: [String: Double?] = [:]
    private static let lock = NSLock()

    static func find(_ videoId: String, durationMs: Int64?) async -> Double? {
        if let hit = lock.withLock({ cache[videoId] }) { return hit }
        let value = await fetch(videoId, durationMs: durationMs)
        lock.withLock { cache[videoId] = value }
        return value
    }

    private static func fetch(_ videoId: String, durationMs: Int64?) async -> Double? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        let version = "2." + formatter.string(from: Date().addingTimeInterval(-86_400)) + ".01.00"
        let body: JSONObject = ["context": ["client": ["clientName": "WEB", "clientVersion": version, "hl": "en", "gl": "US"]], "videoId": videoId]
        let headers = ["User-Agent": InnerTube.userAgent, "Origin": "https://www.youtube.com", "Referer": "https://www.youtube.com/",
                       "X-YouTube-Client-Name": "1", "X-YouTube-Client-Version": version]
        guard case let (data, status)? = try? await HTTP.post(URL(string: "https://www.youtube.com/youtubei/v1/next?prettyPrint=false")!,
                                                             body: body, headers: headers), status == 200 else { return nil }
        let next = JSON.parse(data)
        guard let list = next.at("frameworkUpdates", "entityBatchUpdate", "mutations").arr
            .map({ $0.at("payload", "macroMarkersListEntity", "markersList") })
            .first(where: { $0.at("markerType").str == "MARKER_TYPE_HEATMAP" }) else { return nil }
        struct Bucket { let start: Double, length: Double, heat: Double }
        let buckets: [Bucket] = list.at("markers").arr.compactMap { m in
            guard let s = m.at("startMillis").double, let l = m.at("durationMillis").double, let h = m.at("intensityScoreNormalized").double else { return nil }
            return Bucket(start: s, length: l, heat: h)
        }
        guard buckets.count >= 10 else { return nil }
        let total = durationMs.map(Double.init).flatMap { $0 > 0 ? $0 : nil } ?? buckets.map { $0.start + $0.length }.max()!
        let earliest = max(8000, total * 0.04), latest = total - 5000
        func heat(_ ms: Double) -> Double { buckets.first { ms >= $0.start && ms < $0.start + $0.length }?.heat ?? 0 }
        let marked = list.at("markersDecoration", "timedMarkerDecorations").arr.compactMap { $0.at("decorationTimeMillis").double }
            .filter { $0 >= earliest && $0 <= latest }
        if let best = marked.max(by: { heat($0) < heat($1) }) { return best / 1000 }
        let later = buckets.filter { $0.start >= earliest && $0.start + $0.length <= latest }
        guard let hottest = later.max(by: { $0.heat < $1.heat }) else { return nil }
        let typical = later.map(\.heat).sorted()[later.count / 2]
        guard hottest.heat >= 0.5, hottest.heat - typical >= 0.2 else { return nil }
        return (hottest.start + hottest.length / 2) / 1000
    }
}
