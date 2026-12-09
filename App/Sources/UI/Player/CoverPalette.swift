import CoreImage
import SwiftUI
import UIKit

/// Two colours from a cover (its top and bottom halves), darkened so white text reads on them.
enum CoverPalette {
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func colors(for image: UIImage) async -> [Color] {
        await Task.detached(priority: .utility) { () -> [Color] in
            guard let cg = image.cgImage else { return [] }
            let ci = CIImage(cgImage: cg)
            let e = ci.extent
            let halves = [CGRect(x: e.minX, y: e.midY, width: e.width, height: e.height / 2),
                          CGRect(x: e.minX, y: e.minY, width: e.width, height: e.height / 2)]
            return halves.compactMap { rect -> Color? in
                guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: rect)]),
                      let output = filter.outputImage else { return nil }
                var px = [UInt8](repeating: 0, count: 4)
                context.render(output, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                UIColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
                    .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                // Rich but dark: keep the hue, lift weak saturation, cap the brightness
                return Color(hue: h, saturation: min(1, max(s, 0.35) * 1.1), brightness: min(max(b, 0.25), 0.45))
            }
        }.value
    }
}
