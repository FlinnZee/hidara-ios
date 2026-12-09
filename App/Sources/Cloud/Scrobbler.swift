import CryptoKit
import Foundation
import Observation

/// Last.fm and ListenBrainz scrobbling, the same rules as Android: a song over 30 s counts once half
/// of it (or four minutes) was heard. Listens wait in a queue on disk until they're sent.
@MainActor
@Observable
final class Scrobbler {
    static let shared = Scrobbler()

    struct Listen: Codable, Hashable {
        var artist: String
        var track: String
        var album: String?
        var durationS: Int?
        var playedAt: Int64
        var videoId: String?
    }

    private static let lastfmAPI = "https://ws.audioscrobbler.com/2.0/"
    private static let lastfmAuth = "https://www.last.fm/api/auth/"
    private static let lbAPI = "https://api.listenbrainz.org"

    @ObservationIgnored private let d = UserDefaults.standard
    private(set) var lastfmUser: String?
    private(set) var lastfmProblem: String?
    private(set) var listenBrainzUser: String?
    private(set) var listenBrainzProblem: String?
    private(set) var waitingForLastfm = false
    var lastfmOn: Bool { didSet { d.set(lastfmOn, forKey: "scrobble.lastfmOn") } }
    var listenBrainzOn: Bool { didSet { d.set(listenBrainzOn, forKey: "scrobble.lbOn") } }
    @ObservationIgnored private var waitingToken: String?
    @ObservationIgnored private var lastfmQueue: [Listen] = []
    @ObservationIgnored private var lbQueue: [Listen] = []
    @ObservationIgnored private var flushing = false

    init() {
        lastfmOn = d.object(forKey: "scrobble.lastfmOn") as? Bool ?? true
        listenBrainzOn = d.object(forKey: "scrobble.lbOn") as? Bool ?? true
        lastfmUser = d.string(forKey: "scrobble.lastfmUser")
        listenBrainzUser = d.string(forKey: "scrobble.lbUser")
        lastfmQueue = load("lastfm")
        lbQueue = load("listenbrainz")
    }

    // MARK: Keys. Last.fm needs an API account; a build can carry one (Info.plist), or the person adds their own.

    var lastfmKeys: (String, String)? {
        let key = d.string(forKey: "scrobble.lastfmKey") ?? (Bundle.main.object(forInfoDictionaryKey: "LastfmKey") as? String)
        let secret = Keychain.get("lastfmSecret") ?? (Bundle.main.object(forInfoDictionaryKey: "LastfmSecret") as? String)
        guard let key, let secret, key.regexMatches("^[0-9a-fA-F]{32}$"), secret.regexMatches("^[0-9a-fA-F]{32}$") else { return nil }
        return (key, secret)
    }

    func setLastfmKeys(key: String, secret: String) -> Bool {
        let k = key.trimmed, s = secret.trimmed
        guard k.regexMatches("^[0-9a-fA-F]{32}$"), s.regexMatches("^[0-9a-fA-F]{32}$") else { return false }
        d.set(k, forKey: "scrobble.lastfmKey")
        Keychain.set(s, for: "lastfmSecret")
        return true
    }

    private var lastfmSession: String? { Keychain.get("lastfmSession") }
    private var lbToken: String? { Keychain.get("listenBrainzToken") }
    private var lastfmActive: Bool { lastfmOn && lastfmSession != nil && lastfmKeys != nil }
    private var lbActive: Bool { listenBrainzOn && lbToken != nil }

    static func signature(_ params: [String: String], secret: String) -> String {
        let base = params.filter { $0.key != "format" && $0.key != "callback" }.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined()
        return Insecure.MD5.hash(data: Data((base + secret).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func lastfmCall(_ method: String, _ params: [String: String], session: Bool = false) async throws -> JSON {
        guard let keys = lastfmKeys else { throw HTTPError(status: 0, message: "Add a Last.fm API key first.") }
        let (key, secret) = keys
        var all = params
        all["method"] = method
        all["api_key"] = key
        if session, let sk = lastfmSession { all["sk"] = sk }
        all["api_sig"] = Self.signature(all, secret: secret)
        all["format"] = "json"
        var request = URLRequest(url: URL(string: Self.lastfmAPI)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = all.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, _) = try await HTTP.session.data(for: request)
        let json = JSON.parse(data)
        if let code = json.at("error").int {
            throw HTTPError(status: code, message: json.at("message").str ?? "Last.fm answered error \(code).")
        }
        return json
    }

    /// Starts Last.fm's approval: returns the page to open; the session arrives once it's approved there.
    func connectLastfm() async -> URL? {
        guard let key = lastfmKeys?.0 else { lastfmProblem = "Add a Last.fm API key first."; return nil }
        lastfmProblem = nil
        do {
            guard let token = try await lastfmCall("auth.getToken", [:]).at("token").str else { return nil }
            waitingToken = token
            waitingForLastfm = true
            Task { await awaitApproval(token) }
            return URL(string: "\(Self.lastfmAuth)?api_key=\(key)&token=\(token)")
        } catch {
            lastfmProblem = error.localizedDescription
            return nil
        }
    }

    private func awaitApproval(_ token: String) async {
        let until = Date().addingTimeInterval(300)
        while waitingToken == token, Date() < until {
            try? await Task.sleep(for: .seconds(3))
            guard waitingToken == token else { return }
            if let session = try? await lastfmCall("auth.getSession", ["token": token]).at("session"), let key = session.at("key").str {
                Keychain.set(key, for: "lastfmSession")
                lastfmUser = session.at("name").str
                d.set(lastfmUser, forKey: "scrobble.lastfmUser")
                waitingToken = nil
                waitingForLastfm = false
                await flush()
                return
            }
        }
        if waitingToken == token {
            waitingToken = nil
            waitingForLastfm = false
            lastfmProblem = "Last.fm wasn't approved in time. Try Connect again."
        }
    }

    func disconnectLastfm() {
        Keychain.set(nil, for: "lastfmSession")
        lastfmUser = nil
        d.removeObject(forKey: "scrobble.lastfmUser")
    }

    func connectListenBrainz(_ token: String) async -> Bool {
        var request = URLRequest(url: URL(string: "\(Self.lbAPI)/1/validate-token")!)
        request.setValue("Token \(token.trimmed)", forHTTPHeaderField: "Authorization")
        guard case let (data, _)? = try? await HTTP.session.data(for: request) else {
            listenBrainzProblem = "Couldn't reach ListenBrainz."
            return false
        }
        let json = JSON.parse(data)
        guard json.at("valid").bool == true else { listenBrainzProblem = "That token isn't valid."; return false }
        Keychain.set(token.trimmed, for: "listenBrainzToken")
        listenBrainzUser = json.at("user_name").str
        d.set(listenBrainzUser, forKey: "scrobble.lbUser")
        listenBrainzProblem = nil
        await flush()
        return true
    }

    func disconnectListenBrainz() {
        Keychain.set(nil, for: "listenBrainzToken")
        listenBrainzUser = nil
        d.removeObject(forKey: "scrobble.lbUser")
    }

    // MARK: Listens

    static func names(_ song: Song) -> (String, String) {
        var title = Lrc.cleanTitle(song.title)
        var artist = (song.artists.first?.name ?? "").replacingOccurrences(of: " - Topic", with: "").trimmed
        if song.isVideo, let range = title.range(of: " - ") {
            artist = String(title[..<range.lowerBound]).trimmed
            title = String(title[range.upperBound...]).trimmed
        }
        return (artist, title)
    }

    static func counts(durationMs: Int64?, heardMs: Int64) -> Bool {
        guard let durationMs, durationMs > 0 else { return heardMs >= 4 * 60_000 }
        return durationMs > 30_000 && heardMs >= min(durationMs / 2, 4 * 60_000)
    }

    private func listen(_ song: Song, playedAt: Int64) -> Listen? {
        let (artist, track) = Self.names(song)
        guard !artist.isEmpty, !track.isEmpty else { return nil }
        return Listen(artist: artist, track: track, album: song.album?.title.nilIfBlank,
                      durationS: song.durationMs.map { Int($0 / 1000) }.flatMap { $0 > 0 ? $0 : nil }, playedAt: playedAt, videoId: song.id)
    }

    private func lbMetadata(_ l: Listen) -> JSONObject {
        var info: JSONObject = ["media_player": "hidara", "submission_client": "hidara iOS"]
        if let d = l.durationS { info["duration_ms"] = d * 1000 }
        if let v = l.videoId { info["origin_url"] = "https://music.youtube.com/watch?v=\(v)"; info["music_service"] = "music.youtube.com" }
        var meta: JSONObject = ["artist_name": l.artist, "track_name": l.track, "additional_info": info]
        if let album = l.album { meta["release_name"] = album }
        return meta
    }

    func nowPlaying(_ song: Song) {
        guard let l = listen(song, playedAt: nowMs() / 1000) else { return }
        if lastfmActive {
            var params = ["artist": l.artist, "track": l.track]
            if let album = l.album { params["album"] = album }
            if let d = l.durationS { params["duration"] = String(d) }
            Task { _ = try? await lastfmCall("track.updateNowPlaying", params, session: true) }
        }
        if lbActive {
            Task { _ = await lbPost(["listen_type": "playing_now", "payload": [["track_metadata": lbMetadata(l)]]]) }
        }
    }

    func scrobble(_ song: Song, heardMs: Int64) {
        guard lastfmActive || lbActive, Self.counts(durationMs: song.durationMs, heardMs: heardMs),
              let l = listen(song, playedAt: (nowMs() - heardMs) / 1000) else { return }
        if lastfmActive { lastfmQueue = Array((lastfmQueue + [l]).suffix(2000)); store(lastfmQueue, "lastfm") }
        if lbActive { lbQueue = Array((lbQueue + [l]).suffix(2000)); store(lbQueue, "listenbrainz") }
        Task { await flush() }
    }

    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while lastfmActive, !lastfmQueue.isEmpty {
            let batch = Array(lastfmQueue.prefix(50))
            var params: [String: String] = [:]
            for (i, l) in batch.enumerated() {
                params["artist[\(i)]"] = l.artist
                params["track[\(i)]"] = l.track
                params["timestamp[\(i)]"] = String(l.playedAt)
                if let a = l.album { params["album[\(i)]"] = a }
                if let d = l.durationS { params["duration[\(i)]"] = String(d) }
            }
            do {
                _ = try await lastfmCall("track.scrobble", params, session: true)
                lastfmQueue.removeFirst(batch.count)
                store(lastfmQueue, "lastfm")
            } catch let e as HTTPError where e.status == 9 {
                disconnectLastfm()
                lastfmProblem = "Last.fm signed hidara out. Connect again."
                break
            } catch {
                break
            }
        }
        while lbActive, !lbQueue.isEmpty {
            let batch = Array(lbQueue.prefix(100))
            let body: JSONObject = [
                "listen_type": batch.count == 1 ? "single" : "import",
                "payload": batch.map { ["listened_at": NSNumber(value: $0.playedAt), "track_metadata": lbMetadata($0)] as JSONObject },
            ]
            let status = await lbPost(body)
            if status == 200 {
                lbQueue.removeFirst(batch.count)
                store(lbQueue, "listenbrainz")
            } else {
                if status == 401 { listenBrainzProblem = "ListenBrainz refused the token. Add it again." }
                break
            }
        }
    }

    private func lbPost(_ body: JSONObject) async -> Int {
        guard let token = lbToken else { return 0 }
        let result = try? await HTTP.post(URL(string: "\(Self.lbAPI)/1/submit-listens")!, body: body, headers: ["Authorization": "Token \(token)"])
        return result?.1 ?? 0
    }

    private func file(_ name: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("scrobble-\(name).json")
    }

    private func load(_ name: String) -> [Listen] {
        (try? Data(contentsOf: file(name))).flatMap { try? JSONDecoder().decode([Listen].self, from: $0) } ?? []
    }

    private func store(_ listens: [Listen], _ name: String) {
        if let data = try? JSONEncoder().encode(listens) { try? data.write(to: file(name), options: .atomic) }
    }
}
