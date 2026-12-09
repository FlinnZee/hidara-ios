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
                    PageHeader(title: page.album.title,
                               subtitle: [page.album.artistLine, page.album.year].compactMap { $0?.nilIfBlank }.joined(separator: " · "),
                               cover: page.album.thumbnail, songs: page.songs)
                    ForEach(Array(page.songs.enumerated()), id: \.offset) { i, song in
                        SongRow(song: song, number: i + 1) { Player.shared.play(page.songs, from: i, radio: false) }
                    }
                    if let d = page.description?.nilIfBlank {
                        Text(d).font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(6).padding(Theme.gutter)
                    }
                    if !page.otherVersions.isEmpty {
                        ShelfRow(shelf: Shelf(title: "More", items: page.otherVersions.map(MusicItem.album))).padding(.top, 20)
                    }
                }
                .padding(.bottom, 24)
            }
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

private struct ArtistContent: View {
    let page: ArtistPage
    @Environment(Router.self) private var router

    var body: some View {
        let library = Library.shared
        let topSongs = page.shelves.first { shelf in shelf.items.allSatisfy { $0.song != nil } }?.items.compactMap(\.song) ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                ZStack(alignment: .bottomLeading) {
                    Artwork(url: page.artist.thumbnail, cornerRadius: 0, placeholder: "person.fill")
                        .frame(height: 360).frame(maxWidth: .infinity).clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(page.artist.title).font(Theme.font(38, .heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6)
                        if let subs = page.subscribers { Text(subs + " subscribers").font(Theme.caption).foregroundStyle(Theme.fg1) }
                        GlassGroup(spacing: 10) {
                            HStack(spacing: 10) {
                                Button {
                                    if !topSongs.isEmpty { Player.shared.play(topSongs, radio: false) }
                                } label: { Label("Play", systemImage: "play.fill").font(Theme.font(15, .semibold)).padding(.horizontal, 6) }
                                .glassButton(prominent: true).tint(Theme.accent)
                                if let first = topSongs.first {
                                    Button { Player.shared.play([first], radio: true) } label: {
                                        Label("Radio", systemImage: "dot.radiowaves.left.and.right").font(Theme.font(15, .semibold))
                                    }
                                    .glassButton()
                                }
                                Button { library.toggleSaved(artist: page.artist) } label: {
                                    Image(systemName: library.isSaved(page.artist.id) ? "checkmark" : "plus").font(.system(size: 15, weight: .semibold))
                                }
                                .glassButton()
                            }
                        }
                    }
                    .padding(Theme.gutter)
                }
                ForEach(Array(page.shelves.enumerated()), id: \.offset) { _, shelf in
                    if shelf.items.allSatisfy({ $0.song != nil }) {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(title: shelf.title.isEmpty ? "Songs" : shelf.title)
                            ForEach(shelf.items.prefix(5)) { item in
                                if let song = item.song { SongRow(song: song) { openItem(item, in: shelf.items, router: router) } }
                            }
                        }
                    } else {
                        ShelfRow(shelf: shelf)
                    }
                }
                if let about = page.description?.nilIfBlank {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: "About")
                        Text(about).font(Theme.body).foregroundStyle(Theme.fg1).lineLimit(8).padding(.horizontal, Theme.gutter)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top)
        .background(Theme.bg0)
        .navigationBarTitleDisplayMode(.inline)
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
