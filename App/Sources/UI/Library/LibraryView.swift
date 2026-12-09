import SwiftUI

struct LibraryView: View {
    @Environment(Router.self) private var router
    @State private var naming = false
    @State private var newName = ""
    @State private var importing = false

    var body: some View {
        let library = Library.shared
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    LibraryLink(icon: "heart.fill", tint: Theme.accent, title: "Liked songs", detail: "\(library.likedSongs.count)") { router.open(.liked) }
                    LibraryLink(icon: "arrow.down.circle.fill", tint: Color(hex: 0x2FD4C4), title: "Downloads",
                                detail: Downloads.shared.items.isEmpty ? nil : "\(Downloads.shared.items.count)") { router.open(.downloads) }
                    LibraryLink(icon: "iphone", tint: Color(hex: 0x8FD94F), title: "On this iPhone",
                                detail: LocalMusic.shared.items.isEmpty ? nil : "\(LocalMusic.shared.items.count)") { router.open(.localMusic) }
                    LibraryLink(icon: "clock.fill", tint: Color(hex: 0x4DA3FF), title: "History", detail: nil) { router.open(.history) }
                    LibraryLink(icon: "sparkles", tint: Color(hex: 0xB18CFF), title: "Wrapped", detail: nil) { router.open(.wrapped) }
                }
                .padding(.bottom, 24)

                HStack {
                    Text("Your playlists").font(Theme.headline)
                    Spacer()
                    Menu {
                        Button { newName = ""; naming = true } label: { Label("New playlist", systemImage: "plus") }
                        Button { importing = true } label: { Label("Import from Spotify", systemImage: "square.and.arrow.down") }
                    } label: { Image(systemName: "plus").font(.system(size: 17, weight: .semibold)) }
                        .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, Theme.gutter).padding(.bottom, 8)
                if library.visiblePlaylists.isEmpty {
                    Text("Make a playlist with + or from any song's menu.").font(Theme.body).foregroundStyle(Theme.fg2)
                        .padding(.horizontal, Theme.gutter).padding(.bottom, 12)
                }
                ForEach(library.visiblePlaylists) { p in
                    let cover = p.thumbnail ?? p.songIds.first.flatMap { library.song($0)?.thumbnail }
                    ItemRow(item: .playlist(PlaylistItem(id: p.uid, title: p.name, subtitle: "\(p.songIds.count) songs", thumbnail: cover))) {
                        router.open(.userPlaylist(p.uid))
                    }
                }

                if YouTubeAccount.shared.signedIn && !YouTubeAccount.shared.playlists.isEmpty {
                    Text("From YouTube Music").font(Theme.headline).padding(.horizontal, Theme.gutter).padding(.top, 24).padding(.bottom, 8)
                    ForEach(YouTubeAccount.shared.playlists) { p in
                        ItemRow(item: .playlist(p)) { router.open(.playlist(p.id)) }
                    }
                }
                if !library.savedAlbums.isEmpty {
                    Text("Albums").font(Theme.headline).padding(.horizontal, Theme.gutter).padding(.top, 24).padding(.bottom, 8)
                    ForEach(library.savedAlbums, id: \.id) { a in
                        ItemRow(item: .album(AlbumItem(id: a.id, title: a.title, artists: [ArtistRef(name: a.subtitle)], year: a.year, thumbnail: a.thumbnail))) {
                            router.open(.album(a.id))
                        }
                    }
                }
                if !library.savedArtists.isEmpty {
                    Text("Artists").font(Theme.headline).padding(.horizontal, Theme.gutter).padding(.top, 24).padding(.bottom, 8)
                    ForEach(library.savedArtists, id: \.id) { a in
                        ItemRow(item: .artist(ArtistItem(id: a.id, title: a.title, subtitle: "Artist", thumbnail: a.thumbnail))) {
                            router.open(.artist(a.id))
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Theme.bg0)
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { router.open(.settings) } label: {
                    if let url = Cloud.shared.profile?.avatarURL {
                        Artwork(url: url, cornerRadius: 15, placeholder: "person.fill").frame(width: 30, height: 30)
                    } else {
                        Image(systemName: "person.crop.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $importing) { SpotifyImportSheet() }
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let p = Library.shared.createPlaylist(newName)
                router.open(.userPlaylist(p.uid))
            }
        }
    }
}

private struct LibraryLink: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 48, height: 48).background(tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(title).font(Theme.font(17, .medium)).foregroundStyle(Theme.fg0)
                Spacer()
                if let detail { Text(detail).font(Theme.body).foregroundStyle(Theme.fg2) }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg3)
            }
            .padding(.horizontal, Theme.gutter).padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Songs in a list with a header: liked songs, history, a playlist of your own.
struct SongListPage: View {
    let title: String
    let subtitle: String?
    let songs: [Song]
    var cover: String? = nil
    var emptyText = "Nothing here yet."
    var onDelete: ((Song) -> Void)? = nil

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PageHeader(title: title, subtitle: subtitle, cover: cover ?? songs.first?.thumbnail, songs: songs)
                if songs.isEmpty {
                    Text(emptyText).font(Theme.body).foregroundStyle(Theme.fg2).padding(Theme.gutter)
                }
                ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                    SongRow(song: song) { Player.shared.play(songs, from: i) }
                        .contextMenu {
                            SongMenuItems(song: song)
                            if let onDelete { Button(role: .destructive) { onDelete(song) } label: { Label("Remove", systemImage: "trash") } }
                        }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Theme.bg0)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A page's head: cover, title, and the Play and Shuffle buttons.
struct PageHeader: View {
    let title: String
    let subtitle: String?
    let cover: String?
    let songs: [Song]
    var round = false
    var extra: AnyView? = nil

    var body: some View {
        VStack(spacing: 14) {
            Artwork(url: cover, cornerRadius: round ? 110 : 14, placeholder: round ? "person.fill" : "music.note.list")
                .frame(width: 220, height: 220)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
            VStack(spacing: 4) {
                Text(title).font(Theme.font(24, .heavy)).multilineTextAlignment(.center).foregroundStyle(Theme.fg0)
                if let subtitle { Text(subtitle).font(Theme.font(15, .medium)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).lineLimit(2) }
            }
            GlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    Button { Player.shared.play(songs, radio: false) } label: {
                        Label("Play", systemImage: "play.fill").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .glassButton(prominent: true).tint(Theme.accent)
                    Button {
                        let s = songs.shuffled()
                        Player.shared.play(s, radio: false)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .glassButton().tint(Theme.fg0)
                }
            }
            .disabled(songs.isEmpty)
            if let extra { extra }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }
}

struct LikedView: View {
    var body: some View {
        let songs = Library.shared.likedSongs
        SongListPage(title: "Liked songs", subtitle: "\(songs.count) songs", songs: songs,
                     emptyText: "Songs you like show up here. Tap the heart in Now Playing or in a song's menu.") { Library.shared.toggleLike($0) }
    }
}

struct HistoryView: View {
    var body: some View {
        let songs = Library.shared.recent(limit: 200)
        SongListPage(title: "History", subtitle: nil, songs: songs, emptyText: "What you play shows up here.")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { Button("Clear history", role: .destructive) { Library.shared.clearHistory() } } label: { Image(systemName: "ellipsis") }
                }
            }
    }
}

struct UserPlaylistView: View {
    let uid: String
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var reordering = false
    @State private var name = ""

    var body: some View {
        let library = Library.shared
        if let p = library.playlist(uid), !p.deleted {
            SongListPage(title: p.name, subtitle: "\(p.songIds.count) songs", songs: library.songs(of: p), cover: p.thumbnail,
                         emptyText: "Add songs from any song's menu.") { library.remove($0.id, from: uid) }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Reorder songs") { reordering = true }
                            Button("Rename") { name = p.name; renaming = true }
                            Button("Delete playlist", role: .destructive) { library.deletePlaylist(uid); dismiss() }
                        } label: { Image(systemName: "ellipsis") }
                    }
                }
                .sheet(isPresented: $reordering) {
                    NavigationStack {
                        List {
                            ForEach(library.songs(of: p)) { song in
                                HStack(spacing: 12) {
                                    Artwork(url: song.thumbnail, cornerRadius: 5).frame(width: 40, height: 40)
                                    VStack(alignment: .leading) {
                                        Text(song.title).font(Theme.rowTitle).lineLimit(1)
                                        Text(song.artistLine).font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(1)
                                    }
                                }
                            }
                            .onMove { library.move(in: uid, from: $0, to: $1) }
                            .onDelete { set in set.map { library.songs(of: p)[$0].id }.forEach { library.remove($0, from: uid) } }
                        }
                        .environment(\.editMode, .constant(.active))
                        .navigationTitle(p.name)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { reordering = false } } }
                    }
                    .preferredColorScheme(.dark)
                }
                .alert("Rename playlist", isPresented: $renaming) {
                    TextField("Name", text: $name)
                    Button("Cancel", role: .cancel) {}
                    Button("Save") { library.rename(uid, to: name) }
                }
        } else {
            MessageView(title: "Playlist removed", message: "This playlist isn't in your library any more.")
        }
    }
}
