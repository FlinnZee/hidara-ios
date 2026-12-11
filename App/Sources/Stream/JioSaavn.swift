import CommonCrypto
import Foundation

/// JioSaavn: 320 kbps AAC found by title and artist. Used when YouTube refuses a song.
enum JioSaavn {
    struct Found {
        let url: URL
        let kbps: Int?
        var seconds: Int? = nil
    }

    private static let base = String(data: Data(base64Encoded: "aHR0cHM6Ly93d3cuamlvc2Fhdm4uY29tL2FwaS5waHA=")!, encoding: .utf8)!
    private static let minimumKbps = 96

    private static func request(_ call: String, _ params: [(String, String?)]) -> URLRequest {
        let url = URL.make(base, [("__call", call), ("_format", "json"), ("_marker", "0"), ("api_version", "4"), ("ctx", "android")] + params)
        var r = URLRequest(url: url)
        r.timeoutInterval = 8
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        r.setValue("49.36.0.1", forHTTPHeaderField: "X-Forwarded-For")
        r.setValue("49.36.0.1", forHTTPHeaderField: "X-Real-IP")
        r.setValue("en-IN,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        r.setValue("explicit_content=1", forHTTPHeaderField: "Cookie")
        return r
    }

    private static func fetch(_ request: URLRequest) async -> JSON? {
        guard case let (data, response)? = try? await HTTP.quick.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return nil }
        let json = JSON.parse(data)
        return json.exists ? json : nil
    }

    static func decrypt(_ encrypted: String) -> String? {
        guard let input = Data(base64Encoded: encrypted, options: .ignoreUnknownCharacters) else { return nil }
        let key = Array("38346591".utf8)
        var out = [UInt8](repeating: 0, count: input.count + kCCBlockSizeDES)
        var written = 0
        let status = input.withUnsafeBytes { raw in
            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                    key, kCCKeySizeDES, nil, raw.baseAddress, input.count, &out, out.count, &written)
        }
        guard status == kCCSuccess else { return nil }
        return String(bytes: out.prefix(written), encoding: .utf8)?.trimmed
    }

    /// The best rendition: 320 kbps when the song offers it, never under 96.
    static func best(_ url: String, supports320: Bool) -> Found? {
        guard !url.isEmpty else { return nil }
        let pattern = #"_(48|96|160|320)\.(mp4|aac|mp3)(?=[?#]|$)"#
        guard let offeredText = url.regexFirst(pattern, options: .caseInsensitive), let offered = Int(offeredText),
              let ext = url.regexFirst(pattern, group: 2, options: .caseInsensitive) else {
            return URL(string: url).map { Found(url: $0, kbps: nil) }
        }
        let target = supports320 ? max(offered, 320) : offered
        let rewritten = url.regexReplace(pattern, with: "_\(target).\(ext)", options: .caseInsensitive)
        return URL(string: rewritten).map { Found(url: $0, kbps: target) }
    }

    static func resolve(title: String, artist: String, durationMs: Int64?) async -> Found? {
        let query = "\(title) \(artist)".trimmed
        guard !query.isEmpty, let search = await fetch(request("search.getResults", [("q", query), ("p", "1"), ("n", "10")])) else { return nil }
        let all = search.at("results").arr.sorted { a, b in
            let ea = a.at("explicit_content").str == "1", eb = b.at("explicit_content").str == "1"
            return ea && !eb
        }
        // Only the same song: JioSaavn's first answer is often another one (see SaavnMatch)
        let results = all.filter { song in
            let names = song.at("more_info", "artistMap", "primary_artists").arr.compactMap { $0.at("name").str }
            return SaavnMatch.matches(wantTitle: title, wantArtists: artist, wantMs: durationMs, title: song.at("title").str ?? "",
                                      artists: names.isEmpty ? [song.at("subtitle").str ?? ""] : names,
                                      seconds: Int(song.at("more_info", "duration").str ?? ""))
        }
        if results.isEmpty { trace("jiosaavn: no match for \(title) (\(all.count) other songs)") }
        for song in results.prefix(5) {
            guard let id = song.at("id").str,
                  let details = await fetch(request("song.getDetails", [("pids", id)])) else { continue }
            var item = details.at("songs", 0)
            if !item.exists, let first = details.obj?.values.first(where: { $0 is [String: Any] }) { item = JSON(first) }
            let info = item.at("more_info")
            guard let enc = info.at("encrypted_media_url").str, let plain = decrypt(enc),
                  let found = best(plain, supports320: info.at("320kbps").str?.lowercased() == "true") else { continue }
            if let k = found.kbps, k < minimumKbps { continue }
            var same = found
            same.seconds = Int(song.at("more_info", "duration").str ?? "")
            return same
        }
        return nil
    }
}
