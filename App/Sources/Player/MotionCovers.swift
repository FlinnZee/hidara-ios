import AVFoundation
import SwiftUI

/// Moving covers: the short looping clips some albums have in place of a still cover, as Apple Music's
/// catalog lists them. Found by asking the catalog for the song by name and artist, keeping only a close
/// match (a wrong clip is worse than none). The catalog answers to the anonymous token Apple's web player
/// gives every visitor, read from the player's script. Unofficial, so it can stop working.
actor MotionCovers {
    static let shared = MotionCovers()

    private var token: String?
    private var tokenAt = Date.distantPast
    private var cache: [String: URL?] = [:]
    private static let api = "https://amp-api.music.apple.com/v1/catalog/us"
    private static let browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    func clip(for song: Song) async -> URL? {
        if let hit = cache[song.id] { return hit }
        let artist = song.artists.first?.name.replacingOccurrences(of: " - Topic", with: "") ?? ""
        let url = await lookup(title: song.title, artist: artist, album: song.album?.title)
        cache[song.id] = url
        return url
    }

    private func bearer() async -> String? {
        if let token, Date().timeIntervalSince(tokenAt) < 12 * 3600 { return token }
        guard let page = await fetch("https://music.apple.com/us/new"),
              let script = page.regexFirst(#"(/assets/index[^"' ]*\.js)"#),
              let code = await fetch("https://music.apple.com" + script),
              let found = code.regexFirst(#"(eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,})"#) else { return nil }
        token = found
        tokenAt = Date()
        return found
    }

    private func fetch(_ url: String) async -> String? {
        guard case let (data, status)? = try? await HTTP.get(URL(string: url)!, headers: ["User-Agent": Self.browser]), status == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func get(_ url: URL, _ bearer: String) async -> JSON? {
        guard case let (data, status)? = try? await HTTP.get(url, headers: ["Authorization": "Bearer \(bearer)", "Origin": "https://music.apple.com",
                                                                           "User-Agent": Self.browser]) else { return nil }
        if status == 401 { token = nil }
        return status == 200 ? JSON.parse(data) : nil
    }

    private func lookup(title: String, artist: String, album: String?) async -> URL? {
        guard let bearer = await bearer() else { return nil }
        let url = URL.make(Self.api + "/search", [("term", "\(artist) \(Self.clean(title))"), ("types", "songs"), ("limit", "8")])
        let songs = await get(url, bearer)?.at("results", "songs", "data").arr ?? []
        let best = songs.compactMap { hit -> (Int, JSON)? in
            let attrs = hit.at("attributes")
            let s = Self.score(attrs, title: title, artist: artist, album: album)
            return s >= 70 ? (s, attrs) : nil
        }.max { $0.0 < $1.0 }?.1
        guard let best, let albumId = best.at("url").str?.regexFirst(#"/album/[^/]+/(\d+)"#) else { return nil }
        let albumURL = URL(string: Self.api + "/albums/\(albumId)?extend=editorialVideo")!
        let video = await get(albumURL, bearer)?.at("data", 0, "attributes", "editorialVideo")
        let clip = video?.at("motionSquareVideo1x1", "video").str ?? video?.at("motionDetailSquare", "video").str
        return clip.flatMap(URL.init(string:))
    }

    static func clean(_ title: String) -> String {
        title.regexReplace(#"\s*[(\[]\s*(feat\.?|ft\.?|featuring|with)\s[^)\]]*[)\]]"#, with: "", options: .caseInsensitive)
            .regexReplace(#"\s*[(\[][^)\]]*(official|video|audio|lyrics?|visuali[sz]er)[^)\]]*[)\]]"#, with: "", options: .caseInsensitive)
            .trimmed
    }

    static func norm(_ text: String) -> String {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "&", with: "and")
            .regexReplace(#"[^\p{L}\p{N}]+"#, with: " ").trimmed
    }

    private static func score(_ attrs: JSON, title: String, artist: String, album: String?) -> Int {
        let name = norm(attrs.at("name").str ?? ""), by = norm(attrs.at("artistName").str ?? "")
        let wanted = norm(clean(title)), who = norm(artist)
        var score = 0
        if name == wanted { score += 50 } else if name.hasPrefix(wanted) || wanted.hasPrefix(name) { score += 30 } else { return 0 }
        if by == who { score += 40 } else if by.contains(who) || who.contains(by) { score += 25 } else { return 0 }
        if let album, norm(attrs.at("albumName").str ?? "").contains(norm(album)) { score += 10 }
        return score
    }
}

/// A looping, muted clip that fills its frame. It never makes a sound, so it never touches the music.
struct LoopingVideo: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
        var queue: AVQueuePlayer?
        var current: URL?
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        guard view.current != url else { return }
        view.current = url
        let item = AVPlayerItem(url: url)
        let queue = AVQueuePlayer()
        queue.isMuted = true
        queue.preventsDisplaySleepDuringVideoPlayback = false
        queue.allowsExternalPlayback = false
        view.looper = AVPlayerLooper(player: queue, templateItem: item)
        view.queue = queue
        view.playerLayer.player = queue
        queue.play()
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.queue?.pause()
        view.looper = nil
        view.playerLayer.player = nil
    }
}
