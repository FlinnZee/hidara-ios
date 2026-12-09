import SwiftUI

/// Where a tap on an item leads.
enum Route: Hashable {
    case album(String)
    case artist(String)
    case playlist(String)
    case userPlaylist(String)
    case liked
    case history
    case downloads
    case wrapped
    case mix(String)
    case category(String, String?, String)
    case moods
    case localMusic
    case person(String)
    case community
    case members
    case chat(String, String)
    case findPeople
    case socialSettings
    case jam
    case jams
    case settings
}

extension MusicItem {
    var route: Route? {
        switch self {
        case .song: return nil
        case .album(let a): return .album(a.id)
        case .artist(let a): return .artist(a.id)
        case .playlist(let p): return .playlist(p.id)
        }
    }
}

struct SectionHeader: View {
    let title: String
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Theme.headline).foregroundStyle(Theme.fg0)
            if let action {
                Button(action: action) {
                    Image(systemName: "chevron.right").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.fg2)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, Theme.gutter)
    }
}

/// A song in a list: cover, title, artists, and a menu.
struct SongRow: View {
    let song: Song
    var number: Int? = nil
    var showCover = true
    let onTap: () -> Void

    var body: some View {
        let player = Player.shared
        let playing = player.current?.id == song.id
        Button(action: onTap) {
            HStack(spacing: 12) {
                if let number {
                    Text("\(number)").font(Theme.font(15, .medium)).foregroundStyle(playing ? Theme.accent : Theme.fg2)
                        .monospacedDigit().frame(width: 24)
                } else if showCover {
                    Artwork(url: song.thumbnail, cornerRadius: 6).frame(width: 48, height: 48)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(song.title).font(Theme.rowTitle).foregroundStyle(playing ? Theme.accent : Theme.fg0).lineLimit(1)
                        if song.explicit {
                            Image(systemName: "e.square.fill").font(.system(size: 11)).foregroundStyle(Theme.fg2)
                        }
                    }
                    Text(song.artistLine).font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1)
                }
                Spacer(minLength: 8)
                SongMenu(song: song) {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg2)
                        .frame(width: 32, height: 40).contentShape(Rectangle())
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { SongMenuItems(song: song) }
    }
}

/// The actions for a song, as a menu around any label.
struct SongMenu<Label: View>: View {
    let song: Song
    @ViewBuilder var label: Label
    var body: some View {
        Menu { SongMenuItems(song: song) } label: { label }
    }
}

struct SongMenuItems: View {
    let song: Song
    @Environment(Router.self) private var router

    var body: some View {
        let library = Library.shared
        Button { Player.shared.playNext(song) } label: { Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { Player.shared.addToQueue(song) } label: { Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
        Button { Player.shared.play([song], radio: true) } label: { Label("Start radio", systemImage: "dot.radiowaves.left.and.right") }
        Divider()
        Button { library.toggleLike(song) } label: {
            library.isLiked(song.id) ? Label("Remove from liked", systemImage: "heart.slash") : Label("Like", systemImage: "heart")
        }
        Menu {
            Button { library.createPlaylist(song.title, songs: [song]) } label: { Label("New playlist", systemImage: "plus") }
            ForEach(library.visiblePlaylists) { p in
                Button(p.name) { library.add(song, to: p.uid) }
            }
        } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
        if Downloads.shared.isDownloaded(song.id) {
            Button(role: .destructive) { Downloads.shared.remove(song.id) } label: { Label("Remove download", systemImage: "trash") }
        } else {
            Button { Downloads.shared.download(song) } label: { Label("Download", systemImage: "arrow.down.circle") }
        }
        Divider()
        if let album = song.album {
            Button { router.open(.album(album.id)) } label: { Label("Go to album", systemImage: "square.stack") }
        }
        if let artist = song.artists.first(where: { $0.id?.hasPrefix("UC") == true }), let id = artist.id {
            Button { router.open(.artist(id)) } label: { Label("Go to artist", systemImage: "music.mic") }
        }
        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.id)")!) { Label("Share", systemImage: "square.and.arrow.up") }
    }
}

/// A row for an album, artist or playlist.
struct ItemRow: View {
    let item: MusicItem
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Artwork(url: item.thumbnail, cornerRadius: item.isArtist ? 24 : 6,
                        placeholder: item.isArtist ? "person.fill" : "square.stack")
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(Theme.rowTitle).foregroundStyle(Theme.fg0).lineLimit(1)
                    Text(item.subtitle).font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg3)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A square card in a carousel.
struct ItemCard: View {
    let item: MusicItem
    var width: CGFloat = 150
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(url: item.thumbnail, cornerRadius: item.isArtist ? width / 2 : 10,
                        placeholder: item.isArtist ? "person.fill" : "music.note")
                    .frame(width: width, height: width)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(Theme.font(14, .medium)).foregroundStyle(Theme.fg0).lineLimit(1)
                    Text(item.subtitle).font(Theme.font(12)).foregroundStyle(Theme.fg2).lineLimit(1)
                }
                .frame(width: width, alignment: item.isArtist ? .center : .leading)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { if let song = item.song { SongMenuItems(song: song) } }
    }
}

/// What a tap on any item does: songs play, the rest open their page.
@MainActor
func openItem(_ item: MusicItem, in list: [MusicItem] = [], router: Router) {
    switch item {
    case .song(let song):
        let songs = list.compactMap(\.song)
        if songs.count > 1, let i = songs.firstIndex(of: song) {
            Player.shared.play(songs, from: i)
        } else {
            Player.shared.play([song])
        }
    default:
        if let route = item.route { router.open(route) }
    }
}

/// A horizontal shelf of cards.
struct ShelfRow: View {
    let shelf: Shelf
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: shelf.title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(shelf.items) { item in
                        ItemCard(item: item) { openItem(item, in: shelf.items, router: router) }
                    }
                }
                .padding(.horizontal, Theme.gutter)
            }
        }
    }
}

/// Song-heavy shelves as columns of four rows, paged sideways (YouTube Music's Quick picks).
struct QuickPicks: View {
    let shelf: Shelf
    @Environment(Router.self) private var router

    var body: some View {
        let songs = shelf.items.compactMap(\.song)
        let columns = stride(from: 0, to: songs.count, by: 4).map { Array(songs[$0..<min($0 + 4, songs.count)]) }
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: shelf.title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 0) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 0) {
                            ForEach(column) { song in
                                SongRow(song: song) { Player.shared.play([song]) }
                            }
                        }
                        .containerRelativeFrame(.horizontal) { w, _ in w * 0.9 }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

struct LoadingRows: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.bg1).frame(width: 160, height: 22).padding(.horizontal, Theme.gutter)
                    HStack(spacing: 14) {
                        ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 10).fill(Theme.bg1).frame(width: 150, height: 150) }
                    }
                    .padding(.horizontal, Theme.gutter)
                }
            }
        }
    }
}

struct MessageView: View {
    let title: String
    let message: String
    var action: (String, () -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.title).foregroundStyle(Theme.fg0)
            Text(message).font(Theme.body).foregroundStyle(Theme.fg1)
            if let action {
                Button(action.0, action: action.1).font(Theme.font(15, .semibold)).glassButton(prominent: true).tint(Theme.accent).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.gutter)
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
