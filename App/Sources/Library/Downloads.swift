import Foundation
import Network
import Observation

/// Songs kept on the phone for offline play. Files live in Application Support/music, inside the
/// app's own sandbox and left out of backups; uninstalling hidara removes them.
@MainActor
@Observable
final class Downloads {
    static let shared = Downloads()

    struct Item: Codable, Hashable {
        var song: Song
        var file: String
        var bytes: Int64
        var at: Int64
        /// Downloaded because it was liked (removed again on unlike), not picked by hand.
        var auto: Bool
    }

    enum State: Equatable { case queued, running(Double), failed(String) }

    private(set) var items: [String: Item] = [:]
    private(set) var active: [String: State] = [:]
    @ObservationIgnored private var queue: [(Song, Bool)] = []
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var observations: [String: NSKeyValueObservation] = [:]
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var onWifi = true

    static var folder: URL {
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("music")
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
        if let data = try? Data(contentsOf: Self.index), let stored = try? JSONDecoder().decode([String: Item].self, from: data) {
            items = stored.filter { FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent($0.value.file).path) }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = !path.isExpensive
            Task { @MainActor in self?.onWifi = wifi; self?.pump() }
        }
        monitor.start(queue: DispatchQueue(label: "hidara.downloads.net"))
    }

    var songs: [Song] { items.values.sorted { $0.at > $1.at }.map(\.song) }
    var totalBytes: Int64 { items.values.reduce(0) { $0 + $1.bytes } }

    func isDownloaded(_ id: String) -> Bool { items[id] != nil }

    func localURL(_ id: String) -> URL? {
        guard let item = items[id] else { return nil }
        let url = Self.folder.appendingPathComponent(item.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func download(_ song: Song, auto: Bool = false) {
        guard items[song.id] == nil, active[song.id] == nil || active[song.id] == .failed("") || isFailed(song.id) else { return }
        Library.shared.remember(song)
        active[song.id] = .queued
        queue.append((song, auto))
        pump()
    }

    private func isFailed(_ id: String) -> Bool { if case .failed = active[id] { return true } else { return false } }

    func remove(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        queue.removeAll { $0.0.id == id }
        active[id] = nil
        if let item = items.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(item.file))
        }
        persist()
    }

    func removeAll() {
        for id in Array(items.keys) + Array(active.keys) { remove(id) }
    }

    /// Liked songs follow the "Download liked songs" switch; unliking removes what was downloaded for it.
    func likeChanged(_ song: Song, liked: Bool) {
        guard AppSettings.shared.downloadLiked else { return }
        if liked { download(song, auto: true) } else if items[song.id]?.auto == true { remove(song.id) }
    }

    func downloadAllLiked() {
        for song in Library.shared.likedSongs where items[song.id] == nil { download(song, auto: true) }
    }

    private func pump() {
        let cellularOK = AppSettings.shared.downloadOnCellular
        while running < 3, !queue.isEmpty {
            let (song, auto) = queue[0]
            if auto && !onWifi && !cellularOK { return }
            queue.removeFirst()
            running += 1
            Task { await self.fetch(song, auto: auto) }
        }
    }

    private func fetch(_ song: Song, auto: Bool) async {
        defer { running -= 1; pump() }
        do {
            let stream = try await StreamResolver.shared.resolve(song)
            var request = URLRequest(url: stream.url)
            stream.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            active[song.id] = .running(0)
            let temp: URL = try await withCheckedThrowingContinuation { continuation in
                let task = URLSession.shared.downloadTask(with: request) { url, response, error in
                    if let error { continuation.resume(throwing: error); return }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard let url, (200..<300).contains(status) else {
                        continuation.resume(throwing: HTTPError(status: status, message: "The download answered \(status)."))
                        return
                    }
                    // Move out of the temporary location before this callback returns
                    let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    do { try FileManager.default.moveItem(at: url, to: kept); continuation.resume(returning: kept) }
                    catch { continuation.resume(throwing: error) }
                }
                let observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                    let value = progress.fractionCompleted
                    Task { @MainActor in if case .running = self.active[song.id] { self.active[song.id] = .running(value) } }
                }
                observations[song.id] = observation
                tasks[song.id] = task
                task.resume()
            }
            tasks[song.id] = nil
            observations[song.id] = nil
            let name = song.id + (stream.mimeType.contains("mp4") || stream.via == "jiosaavn" ? ".m4a" : ".mp4")
            let target = Self.folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temp, to: target)
            let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? 0
            items[song.id] = Item(song: song, file: name, bytes: size, at: nowMs(), auto: auto)
            active[song.id] = nil
            persist()
            trace("downloaded \(song.id) \(size) bytes via \(stream.via)")
        } catch {
            tasks[song.id] = nil
            observations[song.id] = nil
            if (error as? URLError)?.code == .cancelled { active[song.id] = nil; return }
            active[song.id] = .failed(error.localizedDescription)
            trace("download failed \(song.id): \(error.localizedDescription)")
        }
    }

    private func persist() {
        let snapshot = items
        let url = Self.index
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
