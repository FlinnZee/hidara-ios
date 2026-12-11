import Foundation

/// Whether a JioSaavn search result is the song asked for. JioSaavn is searched by words, so its
/// first answer is often another song: a cover, a remix, the original of a slowed edit, or a song
/// that only shares the name. A result counts only when
///  - its title is the same once brackets, "feat." and anything after " - " are set aside,
///  - it is the same version (slowed, remix, live... on both or on neither),
///  - an artist is shared, when both sides name one,
///  - and its length is within a few seconds, when both are known.
/// A song with no match is simply not played from JioSaavn. The Android app has the same rule
/// (data/stream/SaavnMatch.kt); change both together.
enum SaavnMatch {
    private static let variantWords: [(String, String)] = [
        ("slowed", "slowed"), ("sped up", "sped up"), ("speed up", "sped up"), ("reverb", "reverb"),
        ("remix", "remix"), ("live", "live"), ("acoustic", "acoustic"), ("instrumental", "instrumental"),
        ("karaoke", "karaoke"), ("cover", "cover"), ("lofi", "lofi"), ("lo-fi", "lofi"), ("lo fi", "lofi"),
        ("nightcore", "nightcore"), ("8d", "8d"), ("mashup", "mashup"), ("unplugged", "unplugged"),
        ("reprise", "reprise"),
    ]

    /// JioSaavn sends some characters as HTML entities.
    static func entities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    /// Letters and digits only, in lower case, single spaces.
    static func plain(_ s: String) -> String {
        entities(s).lowercased().regexReplace(#"[^\p{L}\p{N}]+"#, with: " ").trimmed
    }

    /// The title without its brackets, "feat." part and anything after " - ".
    static func core(_ title: String) -> String {
        let t = entities(title).lowercased()
            .regexReplace(#"[(\[][^)\]]*[)\]]"#, with: " ")
            .regexReplace(#"\s(feat\.?|ft\.?|featuring)\s.*$"#, with: " ")
            .regexReplace(#"\s[-–—]\s.*$"#, with: " ")
        return plain(t)
    }

    /// The versions a title names: slowed, remix, live...
    static func variants(_ title: String) -> Set<String> {
        let t = " " + plain(title) + " "
        return Set(variantWords.filter { t.contains(" " + plain($0.0) + " ") }.map(\.1))
    }

    static func matches(wantTitle: String, wantArtists: String, wantMs: Int64?, title: String, artists: [String], seconds: Int?) -> Bool {
        let a = core(wantTitle), b = core(title)
        guard !a.isEmpty, a == b else { return false }
        guard variants(wantTitle) == variants(title) else { return false }
        let want = " " + plain(wantArtists) + " "
        let names = artists.map(plain).filter { !$0.isEmpty }
        if !want.trimmed.isEmpty, !names.isEmpty, !names.contains(where: { want.contains(" \($0) ") || " \($0) ".contains(want) }) {
            return false
        }
        if let wantMs, wantMs > 0, let seconds, seconds > 0 {
            let off = abs(Double(wantMs) / 1000 - Double(seconds))
            if off > max(6, Double(seconds) * 0.04) { return false }
        }
        return true
    }
}
