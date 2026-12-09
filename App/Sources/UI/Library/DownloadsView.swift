import SwiftUI

struct DownloadsView: View {
    @State private var confirmClear = false

    var body: some View {
        let downloads = Downloads.shared
        let songs = downloads.songs
        let pending = downloads.active.keys.compactMap { Library.shared.song($0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Downloads", subtitle: songs.isEmpty ? nil : "\(songs.count) songs · \(formatBytes(downloads.totalBytes))",
                           cover: songs.first?.thumbnail, songs: songs)
                Text("Downloads stay inside hidara and play with no connection. Deleting the app removes them.")
                    .font(Theme.caption).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter).padding(.bottom, 12)
                ForEach(pending) { song in
                    HStack(spacing: 12) {
                        Artwork(url: song.thumbnail, cornerRadius: 6).frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(song.title).font(Theme.rowTitle).lineLimit(1)
                            switch downloads.active[song.id] {
                            case .running(let p)?: ProgressView(value: p).tint(Theme.accent)
                            case .failed(let why)?: Text(why).font(Theme.caption).foregroundStyle(Theme.danger).lineLimit(1)
                            default: Text("Waiting").font(Theme.caption).foregroundStyle(Theme.fg2)
                            }
                        }
                        Spacer()
                        Button { downloads.remove(song.id) } label: { Image(systemName: "xmark").foregroundStyle(Theme.fg2) }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, Theme.gutter).padding(.vertical, 6)
                }
                if songs.isEmpty && pending.isEmpty {
                    Text("Download a song from its menu, or turn on Download liked songs in Settings.")
                        .font(Theme.body).foregroundStyle(Theme.fg2).padding(Theme.gutter)
                }
                ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                    SongRow(song: song) { Player.shared.play(songs, from: i, radio: false) }
                }
            }
            .padding(.bottom, 24)
        }
        .underTheBar(songs.first?.thumbnail != nil)
        .background(Theme.bg0)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Download all liked songs") { downloads.downloadAllLiked() }
                    Button("Remove all downloads", role: .destructive) { confirmClear = true }
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove \(formatBytes(downloads.totalBytes))", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("The songs stay in your library and play from the internet again.")
        }
    }
}

/// "Continue from <device>": what another device of yours was playing.
struct HandoffCard: View {
    var body: some View {
        if let offer = Handoff.shared.offer {
            HStack(spacing: 12) {
                Artwork(url: offer.song.thumbnail, cornerRadius: 8).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Continue from \(offer.deviceName)").font(Theme.caption).foregroundStyle(Theme.fg2)
                    Text(offer.song.title).font(Theme.font(16, .semibold)).lineLimit(1)
                    Text(offer.song.artistLine).font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1)
                }
                Spacer()
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        GlassIcon(systemName: "play.fill", size: 40, tint: Theme.accent) { Handoff.shared.accept() }
                        GlassIcon(systemName: "xmark", size: 32) { Handoff.shared.dismiss() }
                    }
                }
            }
            .padding(12)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, Theme.gutter)
        }
    }
}
