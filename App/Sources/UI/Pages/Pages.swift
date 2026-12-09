import SwiftUI

/// Loads a page once and shows loading and failure the same way everywhere.
struct Loader<Value, Content: View>: View {
    let load: () async throws -> Value
    let content: (Value) -> Content
    @State private var value: Value?
    @State private var error: String?

    init(load: @escaping () async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.load = load
        self.content = content
    }

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if let error {
                MessageView(title: "This page didn't load", message: error, action: ("Try again", { self.error = nil; Task { await run() } }))
                    .frame(maxHeight: .infinity)
            } else {
                ProgressView().tint(Theme.fg2).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg0)
        .task { if value == nil { await run() } }
    }

    private func run() async {
        do { value = try await load() } catch { self.error = error.localizedDescription }
    }
}

struct AlbumView: View {
    let id: String
    @Environment(Router.self) private var router

    var body: some View {
        Loader(load: { try await YouTubeMusic.shared.album(id) }) { page in
            let library = Library.shared
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    PageHeader(title: page.album.title, subtitle: page.album.artistLine, cover: page.album.thumbnail, songs: page.songs,
                               details: albumDetails(page),
                               onSubtitle: { if let id = page.album.artists.first(where: { $0.id != nil })?.id { router.open(.artist(id)) } })
                    ForEach(Array(page.songs.enumerated()), id: \.offset) { i, song in
                        SongRow(song: song, number: i + 1) { Player.shared.play(page.songs, from: i, radio: false) }
                    }
                    if let d = page.description?.nilIfBlank {
                        AboutCard(text: d, lines: 6).padding(.top, 20)
                    }
                    if !page.otherVersions.isEmpty {
                        ShelfRow(shelf: Shelf(title: "More", items: page.otherVersions.map(MusicItem.album))).padding(.top, 20)
                    }
                }
                .padding(.bottom, 24)
            }
            .underTheBar(page.album.thumbnail != nil)
            .background(Theme.bg0)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { library.toggleSaved(album: page.album) } label: {
                        Image(systemName: library.isSaved(page.album.id) ? "checkmark.circle.fill" : "plus.circle")
                    }
                    .tint(Theme.accent)
                }
            }
        }
    }
}

struct ArtistView: View {
    let id: String

    var body: some View {
        Loader(load: { try await YouTubeMusic.shared.artist(id) }) { page in
            ArtistContent(page: page)
        }
    }
}

/// "Album · 2013 · 13 songs · 74 min"
private func albumDetails(_ page: AlbumPage) -> String {
    let minutes = Int((Double(page.songs.compactMap(\.durationMs).reduce(0, +)) / 60_000).rounded())
    let count = page.songs.count == 1 ? "1 song" : "\(page.songs.count) songs"
    return [page.album.isSingle ? "Single" : "Album", page.album.year?.nilIfBlank, page.songs.isEmpty ? nil : count, minutes > 0 ? "\(minutes) min" : nil]
        .compactMap { $0 }.joined(separator: " · ")
}

/// What an artist or an album is about: a few lines on a card, all of it on a tap.
struct AboutCard: View {
    let text: String
    var lines = 5
    @State private var open = false

    var body: some View {
        Text(text).font(Theme.body).foregroundStyle(Theme.fg1).lineLimit(open ? nil : lines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } }
            .padding(.horizontal, Theme.gutter)
    }
}

/// An artist: their picture tall across the top with the name over its foot like a poster, a round
/// play button for their radio between Shuffle and Follow, then their top songs, their shelves
/// (albums, singles, videos, fans also like) and what they're about.
private struct ArtistContent: View {
    let page: ArtistPage
    @Environment(Router.self) private var router
    @State private var starting = false

    var body: some View {
        let library = Library.shared
        let topSongs = page.shelves.first { shelf in shelf.items.allSatisfy { $0.song != nil } }?.items.compactMap(\.song) ?? []
        let following = library.isSaved(page.artist.id)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottom) {
                    Artwork(url: page.artist.thumbnail, cornerRadius: 0, placeholder: "person.fill")
                        .frame(maxWidth: .infinity).frame(height: heroHeight(0.9)).clipped()
                    LinearGradient(stops: [.init(color: .black.opacity(0.3), location: 0), .init(color: .clear, location: 0.22),
                                           .init(color: .clear, location: 0.5), .init(color: Theme.bg0, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                    Text(page.artist.title.uppercased())
                        .font(Theme.font(40, .heavy)).kerning(-1).lineSpacing(-4)
                        .foregroundStyle(Theme.fg0).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.55)
                        .frame(maxWidth: .infinity).padding(.horizontal, Theme.gutter)
                }
                HStack(spacing: 20) {
                    if !topSongs.isEmpty {
                        RoundAction(systemName: "shuffle", label: "Shuffle") { Player.shared.play(topSongs.shuffled(), radio: false) }
                    }
                    if page.radioId != nil || !topSongs.isEmpty {
                        Button { play(topSongs) } label: {
                            Image(systemName: "play.fill").font(.system(size: 27, weight: .bold)).foregroundStyle(Theme.bg0)
                                .padding(.leading, 3)
                                .frame(width: 68, height: 68).background(Theme.fg0, in: Circle())
                                .opacity(starting ? 0.6 : 1)
                        }
                        .buttonStyle(PressDip(scale: 0.92))
                        .accessibilityLabel(page.radioId != nil ? "Radio" : "Play")
                    }
                    RoundAction(systemName: following ? "checkmark" : "plus", label: following ? "Following" : "Follow",
                                tint: following ? Theme.accent : Theme.fg0) { library.toggleSaved(artist: page.artist) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
                if let count = page.subscribers?.nilIfBlank {
                    // YouTube sends just "14.1M"; say what it counts
                    let words = count.contains { $0.isLetter && !"KMB".contains($0.uppercased()) }
                    Text(words ? count : count + " subscribers")
                        .font(Theme.font(13, .medium)).foregroundStyle(Theme.fg1)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Theme.fg0.opacity(0.08), in: Capsule())
                        .overlay(Capsule().stroke(Theme.fg0.opacity(0.14), lineWidth: 0.5))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                }
                Color.clear.frame(height: 22)
                ForEach(Array(page.shelves.enumerated()), id: \.offset) { index, shelf in
                    if index == 0 && shelf.items.allSatisfy({ $0.song != nil }) {
                        VStack(alignment: .leading, spacing: 4) {
                            SectionHeader(title: shelf.title.isEmpty ? "Songs" : shelf.title)
                            ForEach(shelf.items.prefix(5)) { item in
                                if let song = item.song { SongRow(song: song) { openItem(item, in: shelf.items, router: router) } }
                            }
                        }
                    } else {
                        ShelfRow(shelf: shelf).padding(.top, 28)
                    }
                }
                if let about = page.description?.nilIfBlank {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "About")
                        AboutCard(text: about)
                    }
                    .padding(.top, 30)
                }
            }
            .padding(.bottom, 24)
        }
        .underTheBar()
        .background(Theme.bg0)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if page.radioId != nil { Button { play(topSongs) } label: { Label("Radio", systemImage: "dot.radiowaves.left.and.right") } }
                    if !topSongs.isEmpty {
                        Button { Player.shared.play(topSongs.shuffled(), radio: false) } label: { Label("Shuffle", systemImage: "shuffle") }
                    }
                    Button { library.toggleSaved(artist: page.artist) } label: {
                        Label(following ? "Following" : "Follow", systemImage: following ? "checkmark.circle.fill" : "plus.circle")
                    }
                    ShareLink(item: URL(string: "https://music.youtube.com/channel/\(page.artist.id)")!) { Label("Share", systemImage: "square.and.arrow.up") }
                } label: { Image(systemName: "ellipsis") }
            }
        }
    }

    /// Their radio when YouTube has one, else their top songs.
    private func play(_ top: [Song]) {
        guard let radio = page.radioId else {
            if !top.isEmpty { Player.shared.play(top, radio: false) }
            return
        }
        guard !starting else { return }
        starting = true
        Task {
            if let songs = try? await YouTubeMusic.shared.next(videoId: nil, playlistId: radio).songs, !songs.isEmpty {
                Player.shared.play(songs, radio: true)
            } else if !top.isEmpty {
                Player.shared.play(top, radio: false)
            }
            starting = false
        }
    }
}

struct PlaylistView: View {
    let id: String

    var body: some View {
        Loader(load: { try await YouTubeMusic.shared.playlist(id) }) { page in
            SongListPage(title: page.playlist.title,
                         subtitle: [page.author, page.count].compactMap { $0?.nilIfBlank }.joined(separator: " · ").nilIfBlank,
                         songs: page.songs, cover: page.playlist.thumbnail)
        }
    }
}

/// The page for a route.
struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .album(let id): AlbumView(id: id)
        case .artist(let id): ArtistView(id: id)
        case .playlist(let id): PlaylistView(id: id)
        case .userPlaylist(let uid): UserPlaylistView(uid: uid)
        case .liked: LikedView()
        case .history: HistoryView()
        case .settings: SettingsView()
        case .downloads: DownloadsView()
        case .wrapped: WrappedView()
        case .mix(let id): MixView(id: id)
        case .category(let id, let params, let title): CategoryView(browseId: id, params: params, title: title)
        case .moods: MoodsView()
        case .localMusic: LocalMusicView()
        case .person(let id): PersonView(id: id)
        case .community: CommunityView()
        case .members: MembersView()
        case .chat(let conv, let title): ChatView(conv: conv, title: title)
        case .findPeople: FindPeopleView()
        case .socialSettings: SocialSettingsView()
        case .jam: JamView()
        case .jams: JamView(listOnly: true)
        }
    }
}
