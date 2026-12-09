import AVFoundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Music files the person brings in from the Files app (iOS keeps other apps' files apart, so they're
/// copied into hidara). They play like any song, stay on this phone, and never go to the account.
@MainActor
@Observable
final class LocalMusic {
    static let shared = LocalMusic()
    static let prefix = "local:"

    struct Item: Codable, Hashable { var song: Song; var file: String }
    private(set) var items: [Item] = []

    private static var folder: URL {
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    private static var index: URL { folder.appendingPathComponent("index.json") }

    init() {
        if let data = try? Data(contentsOf: Self.index), let stored = try? JSONDecoder().decode([Item].self, from: data) { items = stored }
    }

    var songs: [Song] { items.map(\.song) }

    func url(_ id: String) -> URL? {
        guard id.hasPrefix(Self.prefix), let item = items.first(where: { $0.song.id == id }) else { return nil }
        return Self.folder.appendingPathComponent(item.file)
    }

    func add(_ urls: [URL]) async {
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let id = UUID().uuidString.lowercased()
            let name = id + "." + (url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased())
            let target = Self.folder.appendingPathComponent(name)
            guard (try? FileManager.default.copyItem(at: url, to: target)) != nil else { continue }
            let asset = AVURLAsset(url: target)
            let meta = (try? await asset.load(.commonMetadata)) ?? []
            func text(_ key: AVMetadataKey) async -> String? {
                guard let item = AVMetadataItem.metadataItems(from: meta, withKey: key, keySpace: .common).first else { return nil }
                return try? await item.load(.stringValue)
            }
            let title = await text(.commonKeyTitle) ?? url.deletingPathExtension().lastPathComponent
            let artist = await text(.commonKeyArtist)
            let album = await text(.commonKeyAlbumName)
            let seconds = (try? await asset.load(.duration))?.seconds ?? 0
            var thumb: String?
            if let artItem = AVMetadataItem.metadataItems(from: meta, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first,
               let data = try? await artItem.load(.dataValue) {
                let art = Self.folder.appendingPathComponent(id + ".jpg")
                try? data.write(to: art)
                thumb = art.absoluteString
            }
            let song = Song(id: Self.prefix + id, title: title, artists: artist.map { [ArtistRef(name: $0)] } ?? [],
                            album: album.map { AlbumRef(title: $0, id: "") },
                            durationMs: seconds.isFinite && seconds > 0 ? Int64(seconds * 1000) : nil, thumbnail: thumb)
            items.append(Item(song: song, file: name))
            Library.shared.remember(song)
        }
        save()
    }

    func remove(_ id: String) {
        guard let i = items.firstIndex(where: { $0.song.id == id }) else { return }
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(items[i].file))
        items.remove(at: i)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: Self.index, options: .atomic) }
    }
}

struct LocalMusicView: View {
    @State private var picking = false

    var body: some View {
        let local = LocalMusic.shared
        SongListPage(title: "On this iPhone", subtitle: local.items.isEmpty ? nil : "\(local.items.count) songs", songs: local.songs,
                     emptyText: "Bring in music files from the Files app: MP3, M4A, AAC, WAV, FLAC or ALAC.") { local.remove($0.id) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { picking = true } label: { Image(systemName: "plus") }.tint(Theme.accent)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { Task { await local.add(urls) } }
            }
    }
}
