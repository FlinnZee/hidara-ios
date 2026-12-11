import Foundation

struct ResolvedStream: Equatable {
    var videoId: String
    var url: URL
    var mimeType: String
    var kbps: Int
    var expiresAt: Date
    var durationMs: Int64
    var headers: [String: String]
    /// Which route served it ("visionos", "ios_producer", "jiosaavn"...).
    var via: String
}

enum StreamError: LocalizedError {
    case botCheck
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .botCheck: return "YouTube is asking to confirm you're not a bot. Try again in a few minutes, or switch network."
        case .unavailable(let why): return why
        }
    }
}

/// Turns a video id into an address AVPlayer can play.
///
/// AVPlayer can't play Opus/WebM, so only MP4 audio (itag 140/141, AAC) is taken, or the 360p MP4 with sound
/// (itag 18) when a client offers nothing else. The ladder is the Android one minus the routes that need
/// YouTube's player JavaScript: VISIONOS, ANDROID_VR, IOS_PRODUCER, ANDROID, then JioSaavn when YouTube refuses.
actor StreamResolver {
    static let shared = StreamResolver()

    struct Client {
        let name: String
        let version: String
        let id: Int
        let userAgent: String
        let extra: [String: Any]
    }

    static let visionOS = Client(
        name: "VISIONOS", version: "1.02", id: 101,
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
        extra: ["deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471"])
    static let androidVR = Client(
        name: "ANDROID_VR", version: "1.65.10", id: 28,
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        extra: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32])
    static let iosProducer = Client(
        name: "IOS_PRODUCER", version: "0.147.945", id: 92,
        userAgent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        extra: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"])
    static let android = Client(
        name: "ANDROID", version: "21.26.364", id: 3,
        userAgent: "com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip",
        extra: ["osName": "Android", "osVersion": "11", "androidSdkVersion": 30])

    // ANDROID_VR last: its addresses refuse the open-ended ranges AVPlayer asks for
    static let ladder = [visionOS, iosProducer, android, androidVR]
    static let browserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0"

    private var cache: [String: ResolvedStream] = [:]
    private var inFlight: [String: Task<ResolvedStream, Error>] = [:]
    private var winner: String?
    private var winnerAt = Date.distantPast
    private var allFailedAt = Date.distantPast
    private var visitor: String?
    private var visitorAt = Date.distantPast
    /// Song info for the JioSaavn fallback (it searches by title and artist).
    private var info: [String: (title: String, artist: String, ms: Int64?)] = [:]

    func remember(_ song: Song) {
        info[song.id] = (song.title, song.artists.map(\.name).joined(separator: " "), song.durationMs)
    }

    func cached(_ videoId: String) -> ResolvedStream? {
        guard let s = cache[videoId], s.expiresAt.timeIntervalSinceNow > 600 else { return nil }
        return s
    }

    func forget(_ videoId: String) { cache[videoId] = nil }

    func resolve(_ song: Song) async throws -> ResolvedStream {
        remember(song)
        if let hit = cached(song.id) { return hit }
        if let running = inFlight[song.id] { return try await running.value }
        let task = Task { try await self.extract(song.id) }
        inFlight[song.id] = task
        defer { inFlight[song.id] = nil }
        let stream = try await task.value
        cache[song.id] = stream
        if cache.count > 60 { cache = cache.filter { $0.value.expiresAt > Date() } }
        return stream
    }

    private func routes() -> [Client] {
        guard let w = winner, Date().timeIntervalSince(winnerAt) < 1800, let c = Self.ladder.first(where: { $0.name == w }) else { return Self.ladder }
        return [c] + Self.ladder.filter { $0.name != w }
    }

    /// The quality setting, read without the main actor.
    nonisolated static var quality: String { UserDefaults.standard.string(forKey: "quality") ?? "normal" }

    private func extract(_ videoId: String) async throws -> ResolvedStream {
        // High: JioSaavn's 320 kbps AAC first, YouTube after
        if Self.quality == "high", let s = await jioSaavn(videoId) { return s }
        if Date().timeIntervalSince(allFailedAt) < 300 {
            if let s = await jioSaavn(videoId) { return s }
            throw StreamError.botCheck
        }
        var botCheck = false
        var last: Error?
        let first = routes().map { ($0, false) }
        let second = Self.ladder.map { ($0, true) }
        for (client, fresh) in first + second {
            if fresh && !botCheck { break }
            if fresh && client.name == Self.ladder.first?.name { _ = await visitorId(fresh: true) }
            do {
                let stream = try await player(client, videoId: videoId)
                try await probe(stream)
                if winner != client.name { winner = client.name; winnerAt = Date() }
                allFailedAt = .distantPast
                trace("stream \(videoId) via \(stream.via) \(stream.kbps) kbps \(stream.mimeType)")
                return stream
            } catch {
                last = error
                trace("route \(client.name)\(fresh ? " (fresh)" : ""): \(error.localizedDescription)")
                if case StreamError.botCheck = error { botCheck = true }
            }
        }
        if botCheck { allFailedAt = Date() }
        if let s = await jioSaavn(videoId) { return s }
        if botCheck { throw StreamError.botCheck }
        throw StreamError.unavailable("Couldn't get this song from YouTube: \(last?.localizedDescription ?? "no route answered")")
    }

    private func jioSaavn(_ videoId: String) async -> ResolvedStream? {
        guard let song = info[videoId] else { return nil }
        guard let found = await JioSaavn.resolve(title: song.title, artist: song.artist, durationMs: song.ms) else { return nil }
        let stream = ResolvedStream(videoId: videoId, url: found.url, mimeType: "audio/mp4", kbps: found.kbps ?? 320,
                                    expiresAt: Date().addingTimeInterval(86_400), durationMs: Int64(found.seconds ?? 0) * 1000,
                                    headers: [:], via: "jiosaavn")
        do { try await probe(stream) } catch { return nil }
        trace("stream \(videoId) via jiosaavn")
        return stream
    }

    /// A visitor id from YouTube itself, cached for a few hours.
    private func visitorId(fresh: Bool = false) async -> String? {
        if !fresh, let v = visitor, Date().timeIntervalSince(visitorAt) < 6 * 3600 { return v }
        guard case let (data, _)? = try? await HTTP.get(URL(string: "https://www.youtube.com/sw.js_data")!, headers: ["User-Agent": Self.browserAgent]),
              let text = String(data: data, encoding: .utf8),
              let id = text.regexFirst(#""(Cg[A-Za-z0-9_%-]{20,})""#) else { return visitor }
        visitor = id
        visitorAt = Date()
        return id
    }

    private func player(_ c: Client, videoId: String) async throws -> ResolvedStream {
        let visitorData = await visitorId()
        var client: JSONObject = ["clientName": c.name, "clientVersion": c.version, "hl": "en", "gl": "US"]
        if let visitorData { client["visitorData"] = visitorData }
        c.extra.forEach { client[$0] = $1 }
        let body: JSONObject = [
            "context": ["client": client],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        var headers = [
            "X-YouTube-Client-Name": String(c.id),
            "X-YouTube-Client-Version": c.version,
            "Origin": "https://www.youtube.com",
            "User-Agent": c.userAgent,
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        let (data, status) = try await HTTP.post(URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!, body: body, headers: headers)
        guard (200..<300).contains(status) else { throw StreamError.unavailable("\(c.name) answered \(status)") }
        let response = JSON.parse(data)
        let playability = response.at("playabilityStatus")
        let state = playability.at("status").str
        if state != "OK" {
            let reason = playability.at("reason").str ?? state ?? "unknown"
            if state == "LOGIN_REQUIRED" || reason.lowercased().contains("bot") { throw StreamError.botCheck }
            throw StreamError.unavailable("\(c.name): \(reason)")
        }
        let streaming = response.at("streamingData")
        let addressed = streaming.at("adaptiveFormats").arr.filter { $0.at("url").str != nil }
        // MP4 audio only: AVPlayer can't open WebM/Opus
        var audio = addressed.filter { ($0.at("mimeType").str ?? "").hasPrefix("audio/mp4") }
            .sorted { ($0.at("bitrate").int ?? 0) > ($1.at("bitrate").int ?? 0) }
        // Low: the smallest audio (itag 139, about 48 kbps)
        if Self.quality == "low" { audio.reverse() }
        let muxed = streaming.at("formats").arr.first { $0.at("itag").int == 18 && $0.at("url").str != nil }
        guard let chosen = audio.first ?? muxed, let urlText = chosen.at("url").str, let url = URL(string: urlText) else {
            throw StreamError.unavailable("\(c.name): no MP4 audio")
        }
        let duration = chosen.at("approxDurationMs").int64 ?? ((response.at("videoDetails", "lengthSeconds").int64 ?? 0) * 1000)
        let expire = urlText.regexFirst(#"[?&]expire=(\d+)"#).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            ?? Date().addingTimeInterval(5 * 3600)
        return ResolvedStream(
            videoId: videoId, url: url,
            mimeType: (chosen.at("mimeType").str ?? "").components(separatedBy: ";").first ?? "audio/mp4",
            kbps: (chosen.at("bitrate").int ?? 0) / 1000,
            expiresAt: expire, durationMs: duration,
            headers: ["User-Agent": c.userAgent],
            via: c.name.lowercased())
    }

    /// A music video with its picture and sound together, for video mode (MusicVideos.swift): YouTube's
    /// HLS stream when a client gives one, else the 360p MP4 with sound.
    func video(_ videoId: String) async throws -> ResolvedStream {
        var last: Error?
        for c in routes() {
            do {
                let visitorData = await visitorId()
                var client: JSONObject = ["clientName": c.name, "clientVersion": c.version, "hl": "en", "gl": "US"]
                if let visitorData { client["visitorData"] = visitorData }
                c.extra.forEach { client[$0] = $1 }
                let body: JSONObject = ["context": ["client": client], "videoId": videoId, "contentCheckOk": true, "racyCheckOk": true]
                var headers = ["X-YouTube-Client-Name": String(c.id), "X-YouTube-Client-Version": c.version,
                               "Origin": "https://www.youtube.com", "User-Agent": c.userAgent]
                if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
                let (data, status) = try await HTTP.post(URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!, body: body, headers: headers)
                guard (200..<300).contains(status) else { throw StreamError.unavailable("\(c.name) answered \(status)") }
                let response = JSON.parse(data)
                guard response.at("playabilityStatus", "status").str == "OK" else { throw StreamError.unavailable("\(c.name): not playable") }
                let streaming = response.at("streamingData")
                let duration = (response.at("videoDetails", "lengthSeconds").int64 ?? 0) * 1000
                if let hls = streaming.at("hlsManifestUrl").str, let url = URL(string: hls) {
                    trace("video \(videoId) via \(c.name.lowercased()) hls")
                    return ResolvedStream(videoId: videoId, url: url, mimeType: "application/x-mpegURL", kbps: 0,
                                          expiresAt: Date().addingTimeInterval(5 * 3600), durationMs: duration,
                                          headers: ["User-Agent": c.userAgent], via: "video")
                }
                if let muxed = streaming.at("formats").arr.first(where: { $0.at("itag").int == 18 }), let text = muxed.at("url").str, let url = URL(string: text) {
                    trace("video \(videoId) via \(c.name.lowercased()) 360p")
                    return ResolvedStream(videoId: videoId, url: url, mimeType: "video/mp4", kbps: 0,
                                          expiresAt: Date().addingTimeInterval(5 * 3600), durationMs: duration,
                                          headers: ["User-Agent": c.userAgent], via: "video")
                }
                throw StreamError.unavailable("\(c.name): no video stream")
            } catch {
                last = error
            }
        }
        throw last ?? StreamError.unavailable("No video stream")
    }

    /// A candidate must serve bytes the way AVPlayer asks for them (an open-ended range, from past the
    /// first megabyte) before it's trusted. Only the answer's status is read; the body is dropped.
    private func probe(_ stream: ResolvedStream) async throws {
        let size = stream.url.absoluteString.regexFirst(#"[?&]clen=(\d+)"#).flatMap(Int64.init) ?? 0
        let at: Int64 = size > 1_100_002 ? 1_100_000 : 0
        var request = URLRequest(url: stream.url)
        request.timeoutInterval = 8
        stream.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=\(at)-", forHTTPHeaderField: "Range")
        let (bytes, response) = try await HTTP.quick.bytes(for: request)
        bytes.task.cancel()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206 || status == 200 else { throw StreamError.unavailable("\(stream.via) stream answered \(status)") }
    }
}
