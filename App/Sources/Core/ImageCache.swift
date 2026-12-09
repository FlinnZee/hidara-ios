import SwiftUI
import UIKit

private let coverMemory: NSCache<NSURL, UIImage> = {
    let c = NSCache<NSURL, UIImage>()
    c.countLimit = 300
    return c
}()

/// Covers in memory and on disk, so lists scroll without reloading them.
actor ImageCache {
    static let shared = ImageCache()

    private var running: [URL: Task<UIImage?, Never>] = [:]
    private let folder: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("covers")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// NSCache is thread safe, so a hit can be read without waiting on the actor.
    nonisolated func memoryHit(_ url: URL) -> UIImage? { coverMemory.object(forKey: url as NSURL) }

    func image(for url: URL) async -> UIImage? {
        if let hit = coverMemory.object(forKey: url as NSURL) { return hit }
        if let task = running[url] { return await task.value }
        let file = folder.appendingPathComponent(stableKey(url.absoluteString) + ".img")
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            if url.isFileURL { return (try? Data(contentsOf: url)).flatMap(UIImage.init(data:)) }
            if let data = try? Data(contentsOf: file), let image = UIImage(data: data) { return image.preparingForDisplay() ?? image }
            guard case let (data, status)? = try? await HTTP.get(url), (200..<300).contains(status), let image = UIImage(data: data) else { return nil }
            try? data.write(to: file, options: .atomic)
            return image.preparingForDisplay() ?? image
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image { coverMemory.setObject(image, forKey: url as NSURL) }
        return image
    }
}

/// A remote cover with a quiet placeholder.
struct Artwork: View {
    let url: String?
    var cornerRadius: CGFloat = 8
    var placeholder: String = "music.note"

    @State private var image: UIImage?

    var body: some View {
        // The image fills whatever frame it's given; it never decides the size itself
        Rectangle().fill(Theme.bg2)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: placeholder).font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.fg3)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) {
            guard let url, let u = URL(string: url) else { image = nil; return }
            if let hit = ImageCache.shared.memoryHit(u) { image = hit; return }
            image = nil
            image = await ImageCache.shared.image(for: u)
        }
    }
}

/// FNV-1a: a file name that stays the same between launches (hashValue doesn't).
func stableKey(_ text: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(hash, radix: 36)
}
