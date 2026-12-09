import SwiftUI
import UIKit

/// How tall the picture across the top of a page is: as tall as the screen is wide (over `ratio`),
/// and never most of a short or turned window.
@MainActor
func heroHeight(_ ratio: CGFloat = 1) -> CGFloat {
    let size = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.size }.first
        ?? CGSize(width: 393, height: 852)
    return min(size.width / ratio, size.height * 0.56)
}

/// A cover's deep tone: its colour, darkened until white words read on it. It washes down behind
/// the top of an album or playlist.
@MainActor
enum CoverTone {
    private static var known: [String: Color] = [:]

    static func of(_ url: String?) async -> Color? {
        guard let url, let address = URL(string: url) else { return nil }
        if let hit = known[url] { return hit }
        guard let cg = await ImageCache.shared.image(for: address)?.cgImage else { return nil }
        let tone = await Task.detached(priority: .userInitiated) { deep(cg) }.value
        if let tone { known[url] = tone }
        return tone
    }

    /// The average of the cover shrunk to a few pixels, in its own hue, with its lightness held low.
    private nonisolated static func deep(_ cg: CGImage) -> Color? {
        let side = 8
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let made = px.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard made else { return nil }
        // The darker half of the pixels: a cover's muted shadows give a truer deep tone than its highlights
        var cells: [(r: Double, g: Double, b: Double, l: Double)] = []
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            cells.append((r, g, b, 0.2126 * r + 0.7152 * g + 0.0722 * b))
        }
        let dark = cells.sorted { $0.l < $1.l }.prefix(max(cells.count / 2, 1))
        let n = Double(dark.count)
        let r = dark.map(\.r).reduce(0, +) / n, g = dark.map(\.g).reduce(0, +) / n, b = dark.map(\.b).reduce(0, +) / n
        var (h, s, l) = hsl(r, g, b)
        s = min(max(s, 0.15), 0.55)
        l = min(max(l, 0.1), 0.2)
        let (rr, gg, bb) = rgb(h, s, l)
        return Color(red: rr, green: gg, blue: bb)
    }

    private nonisolated static func hsl(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let hi = max(r, g, b), lo = min(r, g, b)
        let l = (hi + lo) / 2
        guard hi > lo else { return (0, 0, l) }
        let d = hi - lo
        let s = l > 0.5 ? d / (2 - hi - lo) : d / (hi + lo)
        var h: Double
        if hi == r { h = (g - b) / d + (g < b ? 6 : 0) } else if hi == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h /= 6
        return (h, s, l)
    }

    private nonisolated static func rgb(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func part(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (part(h + 1.0 / 3), part(h), part(h - 1.0 / 3))
    }
}

/// Shuffle and Download beside Play: a round, quiet button.
struct RoundAction: View {
    let systemName: String
    let label: String
    var tint: Color = Theme.fg0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: 19, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 50, height: 50)
                .background(Theme.fg0.opacity(0.1), in: Circle())
                .overlay(Circle().stroke(Theme.fg0.opacity(0.16), lineWidth: 0.5))
        }
        .buttonStyle(PressDip(scale: 0.92))
        .accessibilityLabel(label)
    }
}

/// The top of an album, playlist, mix or Liked songs. The cover runs edge to edge and melts into
/// its own colour, which washes down behind the name, who made it (in the accent; tap for the
/// artist) and a quiet line of details. Under them Play, on a bright pill, between Shuffle and
/// Download. A page without a cover of its own keeps a card in the middle.
struct PageHeader: View {
    let title: String
    let subtitle: String?
    let cover: String?
    let songs: [Song]
    var round = false
    var extra: AnyView? = nil
    var details: String? = nil
    var onSubtitle: (() -> Void)? = nil
    var onDownload: (() -> Void)? = nil
    var description: String? = nil

    @State private var tone: Color?
    @State private var open = false

    var body: some View {
        let bleed = cover != nil && !round
        VStack(spacing: 0) {
            if bleed {
                ZStack(alignment: .bottom) {
                    Artwork(url: cover, cornerRadius: 0)
                        .frame(maxWidth: .infinity).frame(height: heroHeight())
                        .clipped()
                        // Shade for the buttons over its top, then the melt into the colour below
                        .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.38), location: 0), .init(color: .clear, location: 0.22)],
                                                startPoint: .top, endPoint: .bottom))
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.4), .init(color: .clear, location: 0.8)],
                                             startPoint: .top, endPoint: .bottom))
                    names.padding(.horizontal, Theme.gutter)
                }
            } else {
                Artwork(url: cover, cornerRadius: round ? 125 : 18, placeholder: round ? "person.fill" : "music.note.list")
                    .frame(width: 250, height: 250)
                    .shadow(color: .black.opacity(0.5), radius: 22, y: 12)
                    .padding(.top, 12)
                names.padding(.horizontal, Theme.gutter).padding(.top, 18)
            }
            HStack(spacing: 16) {
                if !songs.isEmpty { RoundAction(systemName: "shuffle", label: "Shuffle") { Player.shared.play(songs.shuffled(), radio: false) } }
                Button { Player.shared.play(songs, radio: false) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill").font(.system(size: 17, weight: .bold))
                        Text("Play").font(Theme.font(17, .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(Theme.bg0)
                    .padding(.horizontal, 26)
                    .frame(minWidth: 136, minHeight: 52)
                    .background(Theme.fg0, in: Capsule())
                }
                .buttonStyle(PressDip(scale: 0.95))
                .disabled(songs.isEmpty)
                .opacity(songs.isEmpty ? 0.5 : 1)
                if let onDownload { RoundAction(systemName: "arrow.down", label: "Download", action: onDownload) }
            }
            .padding(.top, 20)
            if let text = description?.nilIfBlank {
                Text(text).font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(open ? nil : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.gutter).padding(.top, 18)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } }
            }
            if let extra { extra.padding(.horizontal, Theme.gutter).padding(.top, 14) }
        }
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            // The cover's colour, strongest under the picture and gone by the first song
            LinearGradient(stops: [.init(color: tone ?? .clear, location: 0), .init(color: tone ?? .clear, location: 0.45), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .animation(.easeInOut(duration: 0.5), value: tone)
        }
        .task(id: cover) { tone = await CoverTone.of(cover) }
    }

    /// The name, who made it, and the details line, centred.
    private var names: some View {
        VStack(spacing: 0) {
            Text(title).font(Theme.font(25, .heavy)).foregroundStyle(Theme.fg0).multilineTextAlignment(.center).lineLimit(3)
            if let subtitle = subtitle?.nilIfBlank {
                Text(subtitle).font(Theme.font(16, .medium)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).lineLimit(2)
                    .padding(.top, 2)
                    .onTapGesture { onSubtitle?() }
            }
            if let details = details?.nilIfBlank {
                Text(details.uppercased()).font(Theme.font(11, .medium)).kerning(0.4).foregroundStyle(Theme.fg2)
                    .multilineTextAlignment(.center).lineLimit(2).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

extension View {
    /// A page whose top is a picture: it runs under the status bar and the navigation bar.
    func underTheBar(_ on: Bool = true) -> some View {
        ignoresSafeArea(on ? .all : [], edges: .top)
            .toolbarBackground(on ? .hidden : .automatic, for: .navigationBar)
    }
}
