import Foundation
import SwiftUI

/// Brings a Spotify playlist or album into hidara. Spotify's public share page lists a playlist's songs
/// without signing in; each song is then looked up on YouTube Music by title and artist, keeping only a
/// close match (a wrong song is worse than a missing one).
enum SpotifyImport {
    struct Track { var title: String; var artists: [String]; var durationMs: Int64? }
    struct List { var kind: String; var id: String; var name: String; var cover: String?; var tracks: [Track] }

    private static let browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    /// The kind and id in a Spotify link ("playlist" or "album").
    static func parse(_ text: String) -> (String, String)? {
        let t = text.trimmed
        if let kind = t.regexFirst(#"spotify:(playlist|album):([A-Za-z0-9]{10,})"#), let id = t.regexFirst(#"spotify:(playlist|album):([A-Za-z0-9]{10,})"#, group: 2) {
            return (kind, id)
        }
        let web = #"open\.spotify\.com/(?:intl-[a-z]{2,3}(?:-[a-z]+)?/)?(playlist|album)/([A-Za-z0-9]{10,})"#
        if let kind = t.regexFirst(web), let id = t.regexFirst(web, group: 2) { return (kind, id) }
        return nil
    }

    static func resolve(_ text: String) async -> (String, String)? {
        if let direct = parse(text) { return direct }
        guard let short = text.regexFirst(#"(https?://(?:spotify\.link|spoti\.fi)/\S+)"#), let url = URL(string: short) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(browser, forHTTPHeaderField: "User-Agent")
        guard case let (_, response)? = try? await HTTP.session.data(for: request), let landed = response.url?.absoluteString else { return nil }
        return parse(landed)
    }

    static func fetch(kind: String, id: String) async throws -> List {
        var request = URLRequest(url: URL(string: "https://open.spotify.com/embed/\(kind)/\(id)")!)
        request.setValue(browser, forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await HTTP.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw HTTPError(status: 404, message: "Spotify has no public \(kind) with that link.") }
        guard status == 200, let page = String(data: data, encoding: .utf8),
              let blob = page.regexFirst(#"<script id="__NEXT_DATA__" type="application/json">(.*?)</script>"#, options: .dotMatchesLineSeparators) else {
            throw HTTPError(status: status, message: "That page couldn't be read. Is the \(kind) public?")
        }
        let entity = JSON.parse(Data(blob.utf8)).at("props", "pageProps", "state", "data", "entity")
        let tracks: [Track] = entity.at("trackList").arr.compactMap { t in
            guard let title = t.at("title").str else { return nil }
            let artists = (t.at("subtitle").str ?? "").components(separatedBy: ",").map(\.trimmed).filter { !$0.isEmpty }
            return Track(title: title, artists: artists, durationMs: t.at("duration").int64)
        }
        guard !tracks.isEmpty else { throw HTTPError(status: 0, message: "There are no songs to bring in from that \(kind).") }
        let cover = entity.at("coverArt", "sources").arr.max { ($0.at("width").int ?? 0) < ($1.at("width").int ?? 0) }?.at("url").str
        return List(kind: kind, id: id, name: entity.at("name").str ?? entity.at("title").str ?? "Spotify \(kind)", cover: cover, tracks: tracks)
    }

    /// Finds each song on YouTube Music, a few at a time.
    static func match(_ list: List, progress: @escaping @MainActor (Int, Int) -> Void) async -> ([Song], [Track]) {
        var found = [Song?](repeating: nil, count: list.tracks.count)
        var done = 0
        await withTaskGroup(of: (Int, Song?).self) { group in
            var next = 0
            func add() {
                guard next < list.tracks.count else { return }
                let i = next, track = list.tracks[i]
                next += 1
                group.addTask { (i, await find(track)) }
            }
            for _ in 0..<4 { add() }
            for await (i, song) in group {
                found[i] = song
                done += 1
                let d = done, total = list.tracks.count
                await progress(d, total)
                add()
            }
        }
        var songs: [Song] = []
        var seen = Set<String>()
        var missed: [Track] = []
        for (i, track) in list.tracks.enumerated() {
            if let song = found[i] { if seen.insert(song.id).inserted { songs.append(song) } } else { missed.append(track) }
        }
        return (songs, missed)
    }

    private static func find(_ track: Track) async -> Song? {
        let query = "\(track.artists.first ?? "") \(track.title)".trimmed
        guard let page = try? await YouTubeMusic.shared.search(query, filter: .songs) else { return nil }
        let candidates = page.shelves.flatMap(\.items).compactMap(\.song).filter { !$0.isVideo }.prefix(8)
        return candidates.map { ($0, score(track, $0)) }.filter { $0.1 >= 70 }.max { $0.1 < $1.1 }?.0
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .regexReplace(#"[^\p{L}\p{N}]+"#, with: " ").trimmed
    }

    private static func score(_ track: Track, _ song: Song) -> Int {
        let wanted = norm(Lrc.cleanTitle(track.title)), got = norm(Lrc.cleanTitle(song.title))
        var score: Int
        if got == wanted { score = 60 }
        else if got.hasPrefix(wanted) || wanted.hasPrefix(got) { score = 40 }
        else if got.contains(wanted) || wanted.contains(got) { score = 25 }
        else { return 0 }
        let artists = track.artists.map(norm)
        let have = song.artists.map { norm($0.name.replacingOccurrences(of: " - Topic", with: "")) }
        if artists.isEmpty { score += 10 }
        else if artists.contains(where: { a in have.contains { h in h == a || h.contains(a) || a.contains(h) } }) { score += 30 }
        else { return 0 }
        if let length = track.durationMs, let ours = song.durationMs {
            let gap = abs(length - ours)
            if gap <= 4000 { score += 15 } else if gap <= 12_000 { score += 5 } else if gap > 40_000 { score -= 25 }
        }
        return score
    }
}

struct SpotifyImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @State private var link = ""
    @State private var stage = ""
    @State private var progress: (Int, Int)?
    @State private var error: String?
    @State private var result: (UserPlaylist, Int, Int)?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if let r = result {
                    let playlist = r.0, got = r.1, missed = r.2
                    Section {
                        Text("\(got) songs brought in" + (missed > 0 ? ", \(missed) not found on YouTube Music." : "."))
                        Button("Open \(playlist.name)") { dismiss(); router.open(.userPlaylist(playlist.uid)) }
                    }
                } else {
                    Section {
                        TextField("open.spotify.com/playlist/…", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button(busy ? stage : "Bring it in") { Task { await run() } }.disabled(link.trimmed.isEmpty || busy)
                        if let p = progress { ProgressView(value: Double(p.0), total: Double(p.1)) { Text("Finding songs: \(p.0) of \(p.1)") } }
                        if let error { Text(error).foregroundStyle(Theme.danger) }
                    } footer: {
                        Text("Paste a link to a public Spotify playlist or album. hidara finds each song on YouTube Music and keeps only close matches.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg1)
            .navigationTitle("Import from Spotify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(result == nil ? "Cancel" : "Done") { dismiss() } } }
            .tint(Theme.accent)
        }
        .preferredColorScheme(.dark)
    }

    private func run() async {
        busy = true
        error = nil
        defer { busy = false }
        stage = "Reading the link…"
        guard let target = await SpotifyImport.resolve(link) else { error = "That isn't a Spotify playlist or album link."; return }
        let (kind, id) = target
        do {
            stage = "Reading the \(kind)…"
            let list = try await SpotifyImport.fetch(kind: kind, id: id)
            stage = "Finding songs…"
            let (songs, missed) = await SpotifyImport.match(list) { done, total in progress = (done, total) }
            guard !songs.isEmpty else { error = "None of those songs were found on YouTube Music."; return }
            let playlist = Library.shared.createPlaylist(list.name, songs: songs)
            result = (playlist, songs.count, missed.count)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
