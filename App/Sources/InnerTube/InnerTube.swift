import Foundation

struct InnerTubeError: LocalizedError {
    let message: String
    let code: Int
    var errorDescription: String? { message }
}

/// YouTube Music's own web API (the WEB_REMIX client), used for everything except the audio:
/// search, home, albums, artists, playlists, up next and lyrics.
final class InnerTube: @unchecked Sendable {
    static let origin = "https://music.youtube.com"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    private let lock = NSLock()
    private var _visitorData: String?
    var visitorData: String? {
        get { lock.withLock { _visitorData } }
        set { lock.withLock { _visitorData = newValue } }
    }

    let clientVersion: String = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "1." + formatter.string(from: Date().addingTimeInterval(-86_400)) + ".01.00"
    }()

    private var language: String { Locale.current.language.languageCode?.identifier ?? "en" }
    private var country: String { Locale.current.region?.identifier ?? "US" }

    private func context(_ auth: YtmAuth?) -> JSONObject {
        var client: JSONObject = [
            "clientName": "WEB_REMIX",
            "clientVersion": clientVersion,
            "hl": language,
            "gl": country,
        ]
        if let v = visitorData { client["visitorData"] = v }
        var user: JSONObject = ["lockedSafetyMode": false]
        if let page = auth?.profile.pageId { user["onBehalfOfUser"] = page }
        return ["client": client, "user": user]
    }

    /// POST to a youtubei/v1 endpoint.
    func call(_ endpoint: String, _ body: JSONObject, anonymous: Bool = false) async throws -> JSON {
        let auth = anonymous ? nil : YtmSession.current
        var payload = body
        payload["context"] = context(auth)
        let url = URL(string: "\(Self.origin)/youtubei/v1/\(endpoint)?prettyPrint=false")!
        var headers = [
            "User-Agent": Self.userAgent,
            "Origin": Self.origin,
            "Referer": Self.origin + "/",
            "X-Origin": Self.origin,
            "X-YouTube-Client-Name": "67",
            "X-YouTube-Client-Version": clientVersion,
        ]
        if let v = visitorData { headers["X-Goog-Visitor-Id"] = v }
        if let auth { auth.headers(origin: Self.origin).forEach { headers[$0] = $1 } }
        let (data, status) = try await HTTP.post(url, body: payload, headers: headers)
        guard (200..<300).contains(status) else {
            throw InnerTubeError(message: "YouTube Music answered \(status) to \(endpoint)", code: status)
        }
        let parsed = JSON.parse(data)
        if visitorData == nil, let v = parsed.at("responseContext", "visitorData").str { visitorData = v }
        return parsed
    }

    /// A plain GET with the account's cookies, for YouTube's play-tracking addresses.
    func ping(_ url: URL) async -> Int {
        var headers = ["User-Agent": Self.userAgent, "Origin": Self.origin, "Referer": Self.origin + "/"]
        if let auth = YtmSession.current { headers["Cookie"] = auth.cookie }
        return (try? await HTTP.get(url, headers: headers))?.1 ?? 0
    }

    func browse(_ browseId: String, params: String? = nil) async throws -> JSON {
        var body: JSONObject = ["browseId": browseId]
        if let params { body["params"] = params }
        return try await call("browse", body)
    }

    func continuation(_ endpoint: String, token: String) async throws -> JSON {
        try await call(endpoint, ["continuation": token])
    }

    func search(_ query: String, params: String?) async throws -> JSON {
        var body: JSONObject = ["query": query]
        if let params { body["params"] = params }
        return try await call("search", body)
    }

    func suggestions(_ input: String) async throws -> JSON {
        try await call("music/get_search_suggestions", ["input": input])
    }

    func next(videoId: String?, playlistId: String? = nil, params: String? = nil) async throws -> JSON {
        var body: JSONObject = [
            "playlistId": playlistId ?? "RDAMVM\(videoId ?? "")",
            "isAudioOnly": true,
            "enablePersistentPlaylistPanel": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ]
        if let videoId { body["videoId"] = videoId }
        if let params { body["params"] = params }
        return try await call("next", body)
    }
}
