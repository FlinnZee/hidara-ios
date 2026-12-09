import SwiftUI
import UIKit

/// What the player stands on, made once per cover from a small copy of it.
///
/// `mesh` is the cover's own colours carried on below it: the cover is averaged into an 8 × 8
/// grid, its bottom row kept as the first row (so the colour under the cover is the colour it
/// ended on, with no seam), and the rest flipped and shuffled sideways so nothing recognisable
/// lines up with the picture above. Blurred small and drawn stretched.
///
/// `blurred` is the whole cover blurred, for under the lyrics and the queue.
struct ArtworkLook: Equatable {
    let id: String
    let mesh: CGImage
    /// The mesh's first row, held above the seam.
    let edge: CGImage
    let blurred: CGImage

    static func == (a: ArtworkLook, b: ArtworkLook) -> Bool { a.id == b.id }

    private final class Kept {
        let look: ArtworkLook
        init(_ look: ArtworkLook) { self.look = look }
    }

    private static let cache: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 24
        return cache
    }()

    static func of(_ url: String?) async -> ArtworkLook? {
        guard let url, let address = URL(string: url) else { return nil }
        if let hit = cache.object(forKey: url as NSString) { return hit.look }
        guard let cover = await ImageCache.shared.image(for: address)?.cgImage else { return nil }
        let look = await Task.detached(priority: .userInitiated) { make(cover, id: url) }.value
        if let look { cache.setObject(Kept(look), forKey: url as NSString) }
        return look
    }

    private static func make(_ cover: CGImage, id: String) -> ArtworkLook? {
        guard let cells = pixels(cover, 8, 8) else { return nil }
        // Ten rows: the cover's bottom row twice (so it survives the blur as the top edge), then the rest shuffled
        let rows = 10
        var grid = [UInt8](repeating: 255, count: rows * 8 * 4)
        for r in 0..<rows {
            for c in 0..<8 {
                let from = r < 2 ? 7 * 8 + c : (9 - r) * 8 + (c + r * 3) % 8
                for k in 0..<3 { grid[(r * 8 + c) * 4 + k] = UInt8(Double(cells[from * 4 + k]) * 0.8) }
            }
        }
        guard let small = image(grid, 8, rows), var soft = pixels(small, 32, 40) else { return nil }
        blur(&soft, 32, 40, radius: 3, passes: 3)
        guard let mesh = image(soft, 32, 40), let edge = mesh.cropping(to: CGRect(x: 0, y: 0, width: 32, height: 1)) else { return nil }

        guard var dim = pixels(cover, 36, 36) else { return nil }
        for i in stride(from: 0, to: dim.count, by: 4) {
            for k in 0..<3 { dim[i + k] = UInt8(Double(dim[i + k]) * 0.62) }
        }
        blur(&dim, 36, 36, radius: 4, passes: 3)
        guard let blurred = image(dim, 36, 36) else { return nil }
        return ArtworkLook(id: id, mesh: mesh, edge: edge, blurred: blurred)
    }

    /// The picture at a size, as RGBA bytes from its top row down.
    private static func pixels(_ source: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? data : nil
    }

    private static func image(_ data: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        var copy = data
        return copy.withUnsafeMutableBytes { raw -> CGImage? in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }

    /// A box blur, `passes` times over, on a small picture.
    private static func blur(_ px: inout [UInt8], _ w: Int, _ h: Int, radius: Int, passes: Int) {
        var tmp = px
        func pass(_ src: [UInt8], _ dst: inout [UInt8], horizontal: Bool) {
            let outer = horizontal ? h : w, inner = horizontal ? w : h
            for o in 0..<outer {
                for i in 0..<inner {
                    var r = 0, g = 0, b = 0
                    for k in -radius...radius {
                        let j = min(max(i + k, 0), inner - 1)
                        let at = (horizontal ? o * w + j : j * w + o) * 4
                        r += Int(src[at]); g += Int(src[at + 1]); b += Int(src[at + 2])
                    }
                    let n = radius * 2 + 1
                    let to = (horizontal ? o * w + i : i * w + o) * 4
                    dst[to] = UInt8(r / n); dst[to + 1] = UInt8(g / n); dst[to + 2] = UInt8(b / n); dst[to + 3] = 255
                }
            }
        }
        for _ in 0..<passes {
            pass(px, &tmp, horizontal: true)
            pass(tmp, &px, horizontal: false)
        }
    }
}

/// The cover's colours below `seam` (points from the top), its first row held above it, so the
/// colour runs on from where the cover stops; and the blurred cover over that for lyrics and
/// the queue. Both crossfade when the song changes.
struct PlayerBackdrop: View {
    let look: ArtworkLook?
    var seam: CGFloat
    var blurred: Bool

    var body: some View {
        ZStack {
            Color(hex: 0x111113)
            if let look {
                ZStack {
                    VStack(spacing: 0) {
                        Image(decorative: look.edge, scale: 1).resizable().interpolation(.low).frame(height: max(seam, 0))
                        Image(decorative: look.mesh, scale: 1).resizable().interpolation(.high)
                    }
                    Color.clear
                        .overlay { Image(decorative: look.blurred, scale: 1).resizable().interpolation(.high).scaledToFill() }
                        .overlay(Color.black.opacity(0.18))
                        .clipped()
                        .opacity(blurred ? 1 : 0)
                }
                .id(look.id)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.6), value: look?.id)
        .animation(.easeInOut(duration: 0.44), value: blurred)
    }
}
