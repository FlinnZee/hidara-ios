import CryptoKit
import Foundation
import Observation
import SwiftUI
import WebKit

/// Which Google account in the session ("authuser") and which of its channels requests speak for.
struct YtmProfileId: Codable, Hashable {
    var authUser: Int = 0
    var pageId: String?
    var dataSyncId: String?
}

/// A signed-in YouTube Music session: the cookies the sign-in page left, and the profile in use.
struct YtmAuth: Codable, Equatable {
    var cookie: String
    var profile = YtmProfileId()

    private func value(_ name: String) -> String? {
        cookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
    }

    var sapisid: String? { value("SAPISID") ?? value("__Secure-3PAPISID") }

    /// `SAPISIDHASH <time>_<sha1(time sapisid origin)>`, as music.youtube.com sends it.
    func authorization(origin: String) -> String? {
        guard let id = sapisid else { return nil }
        let now = Int(Date().timeIntervalSince1970)
        let digest = Insecure.SHA1.hash(data: Data("\(now) \(id) \(origin)".utf8)).map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(now)_\(digest)"
    }

    func headers(origin: String) -> [String: String] {
        var h = ["Cookie": cookie, "X-Goog-AuthUser": String(profile.authUser)]
        if let a = authorization(origin: origin) { h["Authorization"] = a }
        if let page = profile.pageId { h["X-Goog-PageId"] = page }
        return h
    }
}

/// The session, readable from any thread (InnerTube runs off the main actor).
enum YtmSession {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: YtmAuth? = {
        Keychain.get("ytm.auth").flatMap { try? JSONDecoder().decode(YtmAuth.self, from: Data($0.utf8)) }
    }()

    static var current: YtmAuth? { lock.withLock { stored } }

    static func set(_ auth: YtmAuth?) {
        lock.withLock { stored = auth }
        Keychain.set(auth.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }, for: "ytm.auth")
    }
}

struct YtmProfile: Identifiable, Hashable {
    var id: YtmProfileId
    var name: String
    var detail: String?
    var photo: String?
    var selected: Bool
}

/// The person's YouTube Music account: who it is, its profiles, and keeping likes and plays in step.
/// Each app reports its own plays to the account's history and counts the others' when it reads it back.
@MainActor
@Observable
final class YouTubeAccount {
    static let shared = YouTubeAccount()

    struct Info: Codable, Equatable { var name: String; var handle: String?; var photo: String? }

    private(set) var info: Info?
    private(set) var syncing = false
    private(set) var lastSync: Date?
    private(set) var counted = 0
    private(set) var problem: String?
    private(set) var playlists: [PlaylistItem] = []
    var reportPlays: Bool { didSet { d.set(reportPlays, forKey: "ytm.reportPlays") } }
    var syncLikes: Bool { didSet { d.set(syncLikes, forKey: "ytm.syncLikes") } }
    var countElsewhere: Bool { didSet { d.set(countElsewhere, forKey: "ytm.countElsewhere") } }
    @ObservationIgnored private let d = UserDefaults.standard

    var signedIn: Bool { YtmSession.current != nil && info != nil }

    init() {
        reportPlays = d.object(forKey: "ytm.reportPlays") as? Bool ?? true
        syncLikes = d.object(forKey: "ytm.syncLikes") as? Bool ?? true
        countElsewhere = d.object(forKey: "ytm.countElsewhere") as? Bool ?? true
        if YtmSession.current != nil, let data = d.data(forKey: "ytm.info") { info = try? JSONDecoder().decode(Info.self, from: data) }
    }

    private var api: InnerTube { YouTubeMusic.shared.api }

    /// Called by the sign-in page once Google has left the session cookies.
    func adopt(cookie: String) async -> Bool {
        YtmSession.set(YtmAuth(cookie: cookie))
        guard await fetchInfo() != nil else {
            YtmSession.set(nil)
            problem = "YouTube Music didn't accept that sign-in. Try again."
            return false
        }
        d.removeObject(forKey: "ytm.snapshot")
        d.removeObject(forKey: "ytm.own")
        problem = nil
        Task { await sync() }
        return true
    }

    @discardableResult
    func fetchInfo() async -> Info? {
        guard let menu = try? await api.call("account/account_menu", [:]) else { return nil }
        let header = menu.find("activeAccountHeaderRenderer")
        guard let name = header.at("accountName").text else { return nil }
        let i = Info(name: name, handle: header.at("channelHandle").text, photo: header.at("accountPhoto", "thumbnails").last.at("url").str)
        info = i
        if let data = try? JSONEncoder().encode(i) { d.set(data, forKey: "ytm.info") }
        return i
    }

    func profiles() async -> [YtmProfile] {
        guard let answer = try? await api.call("account/accounts_list", [
            "requestType": "ACCOUNTS_LIST_REQUEST_TYPE_CHANNEL_SWITCHER", "callCircumstance": "SWITCHING_USERS_FULL",
        ]) else { return [] }
        var seen = Set<YtmProfileId>()
        return answer.findAll("accountItem").compactMap { item in
            guard item.at("isDisabled").bool != true, let name = item.at("accountName").text else { return nil }
            let tokens = item.at("serviceEndpoint", "selectActiveIdentityEndpoint", "supportedTokens").arr
            func token(_ kind: String, _ field: String) -> String? { tokens.lazy.compactMap { $0.at(kind, field).str }.first }
            let signIn = token("accountSigninToken", "signinUrl")
            let id = YtmProfileId(authUser: signIn?.regexFirst(#"[?&]authuser=(\d+)"#).flatMap(Int.init) ?? 0,
                                  pageId: token("pageIdToken", "pageId")?.nilIfBlank,
                                  dataSyncId: token("datasyncIdToken", "datasyncIdToken")?.nilIfBlank)
            guard seen.insert(id).inserted else { return nil }
            return YtmProfile(id: id, name: name, detail: item.at("channelHandle").text ?? item.at("accountByline").text,
                              photo: item.at("accountPhoto", "thumbnails").last.at("url").str, selected: item.at("isSelected").bool == true)
        }
    }

    /// Speak for another profile; what was synced from the old one is forgotten.
    func use(_ profile: YtmProfile) async -> Bool {
        guard var auth = YtmSession.current else { return false }
        let before = auth.profile
        auth.profile = profile.id
        YtmSession.set(auth)
        if await fetchInfo() == nil {
            auth.profile = before
            YtmSession.set(auth)
            await fetchInfo()
            return false
        }
        d.removeObject(forKey: "ytm.snapshot")
        d.removeObject(forKey: "ytm.own")
        counted = 0
        Task { await sync() }
        return true
    }

    func signOut() {
        YtmSession.set(nil)
        info = nil
        playlists = []
        d.removeObject(forKey: "ytm.info")
        d.removeObject(forKey: "ytm.snapshot")
        d.removeObject(forKey: "ytm.own")
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    // MARK: hidara → YouTube Music

    /// A play here: YouTube Music hears of it, so its history and recommendations include it.
    func reportPlay(_ song: Song) {
        guard signedIn, reportPlays else { return }
        var own = readOwn()
        own.append((song.id, nowMs()))
        writeOwn(Array(own.suffix(200)))
        Task {
            guard let player = try? await api.call("player", ["videoId": song.id,
                                                             "playbackContext": ["contentPlaybackContext": ["signatureTimestamp": 0]]]),
                  let base = player.at("playbackTracking", "videostatsPlaybackUrl", "baseUrl").str else { return }
            let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
            let cpn = String((0..<16).map { _ in alphabet.randomElement()! })
            if let url = URL(string: base + "&ver=2&c=WEB_REMIX&cpn=" + cpn) { _ = await api.ping(url) }
        }
    }

    func rate(_ song: Song, liked: Bool) {
        guard signedIn, syncLikes else { return }
        Task { _ = try? await api.call(liked ? "like/like" : "like/removelike", ["target": ["videoId": song.id]]) }
    }

    func add(_ songs: [Song], toPlaylist id: String) async -> Bool {
        let actions = songs.map { ["action": "ACTION_ADD_VIDEO", "addedVideoId": $0.id, "dedupeOption": "DEDUPE_OPTION_SKIP"] }
        let playlist = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
        return (try? await api.call("browse/edit_playlist", ["playlistId": playlist, "actions": actions])) != nil
    }

    // MARK: YouTube Music → hidara

    func sync() async {
        guard signedIn, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            if countElsewhere { counted += try await readHistory() }
            if syncLikes { try await readLikes() }
            playlists = (try? await libraryPlaylists()) ?? playlists
            lastSync = Date()
            problem = nil
        } catch let e as InnerTubeError where e.code == 401 || e.code == 403 {
            problem = "YouTube Music signed you out. Sign in again to keep your account in hidara."
        } catch {
            problem = "Couldn't reach YouTube Music."
        }
    }

    func libraryPlaylists() async throws -> [PlaylistItem] {
        let response = try await api.browse("FEmusic_liked_playlists")
        return response.find("gridRenderer").at("items").arr.compactMap { node -> PlaylistItem? in
            if case .playlist(let p)? = Parse.twoRowItem(node) { return p }
            return nil
        }
    }

    private func history() async throws -> [(String, Song)] {
        let response = try await api.browse("FEmusic_history")
        let sections = response.at("contents", "singleColumnBrowseResultsRenderer", "tabs", 0, "tabRenderer", "content",
                                   "sectionListRenderer", "contents").arr
        return sections.flatMap { section -> [(String, Song)] in
            let shelf = section.at("musicShelfRenderer")
            guard shelf.exists else { return [] }
            let label = shelf.at("title").text ?? ""
            return shelf.at("contents").arr.compactMap { Parse.responsiveItem($0)?.song.map { (label, $0) } }
        }
    }

    /// Counts plays that happened elsewhere since the last look (Android's PlayHistory rules).
    private func readHistory() async throws -> Int {
        let entries = try await history()
        let now = nowMs()
        let ids = entries.map(\.1.id)
        let before = d.string(forKey: "ytm.snapshot")?.split(separator: ",").map(String.init)
        d.set(ids.prefix(300).joined(separator: ","), forKey: "ytm.snapshot")
        guard let before else { return 0 }
        let count = PlayHistory.newPlayCount(before: before, now: ids)
        guard count > 0 else { return 0 }
        var fresh = Array(entries.prefix(count))
        if count == ids.count, !before.isEmpty {
            fresh = fresh.filter { now - PlayHistory.playedAt($0.0, now: now) < 2 * PlayHistory.day }
        }
        let (elsewhere, waiting) = PlayHistory.withoutOwn(fresh.map(\.1.id), own: readOwn(), now: now)
        writeOwn(waiting)
        var left = elsewhere
        var added = 0
        for (label, song) in fresh.reversed() {
            guard let i = left.lastIndex(of: song.id) else { continue }
            left.remove(at: i)
            Library.shared.addPlay(song, ms: song.durationMs ?? 180_000, source: "ytmusic", at: PlayHistory.playedAt(label, now: now))
            added += 1
        }
        return added
    }

    private func readLikes() async throws {
        let liked = try await YouTubeMusic.shared.playlist("LM", maxSongs: 1000).songs
        let now = nowMs()
        for (i, song) in liked.enumerated() where !Library.shared.isLiked(song.id) && Library.shared.likes[song.id] == nil {
            Library.shared.setLiked(song, at: now - Int64(i))
        }
    }

    private func readOwn() -> [(String, Int64)] {
        (d.string(forKey: "ytm.own") ?? "").split(separator: ",").compactMap { part in
            let bits = part.split(separator: ":")
            guard bits.count == 2, let at = Int64(bits[1]) else { return nil }
            return (String(bits[0]), at)
        }
    }

    private func writeOwn(_ own: [(String, Int64)]) {
        d.set(own.map { "\($0.0):\($0.1)" }.joined(separator: ","), forKey: "ytm.own")
    }
}

/// Counting plays from YouTube Music's own history without counting anything twice (desktop and Android rules).
enum PlayHistory {
    static let day: Int64 = 86_400_000

    /// How many entries at the top of `now` are new since `before`.
    static func newPlayCount(before: [String], now: [String]) -> Int {
        for k in 0...now.count where isSubsequence(Array(now[k...]), of: before) { return k }
        return now.count
    }

    private static func isSubsequence(_ part: [String], of whole: [String]) -> Bool {
        var i = 0
        for id in whole where i < part.count && part[i] == id { i += 1 }
        return i == part.count
    }

    /// When a play under a history group label happened: noon that day, never in the future.
    static func playedAt(_ label: String, now: Int64) -> Int64 {
        let cal = Calendar.current
        let nowDate = Date(timeIntervalSince1970: Double(now) / 1000)
        func noon(_ daysAgo: Int) -> Int64 {
            let day = cal.date(byAdding: .day, value: -daysAgo, to: nowDate) ?? nowDate
            let n = cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            return min(Int64(n.timeIntervalSince1970 * 1000), now)
        }
        let today = cal.component(.weekday, from: nowDate) - 1
        let l = label.trimmed.lowercased()
        if l == "today" || l.isEmpty { return now }
        if l == "yesterday" { return noon(1) }
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let w = weekdays.firstIndex(of: l) { let ago = (today - w + 7) % 7; return noon(ago == 0 ? 7 : ago) }
        if l == "this week" { return noon(min(3, today)) }
        if l == "last week" { return noon(today + 4) }
        return now - day
    }

    /// Takes out entries hidara reported itself (oldest first); reports older than two days are dropped.
    static func withoutOwn(_ ids: [String], own: [(String, Int64)], now: Int64) -> ([String], [(String, Int64)]) {
        var waiting = own.filter { now - $0.1 < 2 * day }
        var out: [String] = []
        for id in ids.reversed() {
            if let i = waiting.firstIndex(where: { $0.0 == id }) { waiting.remove(at: i) } else { out.append(id) }
        }
        return (out.reversed(), waiting)
    }
}

/// Google's sign-in page in a web view; done once music.youtube.com has the session cookies.
struct YouTubeSignInView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var working = false

    var body: some View {
        NavigationStack {
            ZStack {
                SignInWebView { cookie in
                    guard !working else { return }
                    working = true
                    Task {
                        if await YouTubeAccount.shared.adopt(cookie: cookie) { dismiss() }
                        working = false
                    }
                }
                if working { ProgressView().controlSize(.large).padding(24).glass(RoundedRectangle(cornerRadius: 18)) }
            }
            .navigationTitle("YouTube Music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct SignInWebView: UIViewRepresentable {
    let onSignedIn: (String) -> Void
    static let start = URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&prompt=select_account&continue=https%3A%2F%2Fmusic.youtube.com%2F")!

    func makeCoordinator() -> Coordinator { Coordinator(onSignedIn) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        // Google turns away embedded browsers that don't look like Safari
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: Self.start))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onSignedIn: (String) -> Void
        init(_ onSignedIn: @escaping (String) -> Void) { self.onSignedIn = onSignedIn }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView.url?.host?.hasSuffix("music.youtube.com") == true else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let relevant = cookies.filter { $0.domain.hasSuffix("youtube.com") }
                guard relevant.contains(where: { $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID" }) else { return }
                let header = relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                DispatchQueue.main.async { self.onSignedIn(header) }
            }
        }
    }
}
