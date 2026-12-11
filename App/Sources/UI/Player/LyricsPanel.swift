import CoreText
import SwiftUI

/// The lyric lines' type: big, heavy, a little tight.
struct LyricType: Equatable {
    let font: UIFont
    let lineHeight: CGFloat
    let kern: CGFloat

    static func figtree(_ size: CGFloat, _ weight: CGFloat) -> UIFont {
        let variation = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        return UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: "Figtree", variation: [0x7767_6874: weight]]), size: size)
    }

    static let line = LyricType(font: figtree(31, 800), lineHeight: 37, kern: -0.016 * 31)
    static let strip = LyricType(font: figtree(17, 700), lineHeight: 22, kern: -0.016 * 17)
}

/// Something in the lyrics list: a sung line, or a break between lines.
enum LyricItem: Identifiable {
    case line(LyricLine)
    case pause(start: Int, end: Int)

    var id: String {
        switch self {
        case .line(let line): return "l\(line.id)"
        case .pause(let start, _): return "p\(start)"
        }
    }

    private static let breakMin = 4500
    /// A line takes over a little before it starts, so the eye is there when the voice is.
    private static let lead = 350

    /// Lines, with a break wherever the singing stops for a while (and before a long intro).
    static func items(_ lines: [LyricLine]) -> [LyricItem] {
        let sung = lines.filter { !$0.text.trimmed.isEmpty && !$0.words.isEmpty }
        var out: [LyricItem] = []
        if let first = sung.first, first.start > breakMin { out.append(.pause(start: 0, end: first.start)) }
        for (i, line) in sung.enumerated() {
            out.append(.line(line))
            guard i + 1 < sung.count, let stops = line.words.last?.end else { continue }
            if sung[i + 1].start - stops >= breakMin { out.append(.pause(start: stops, end: sung[i + 1].start)) }
        }
        return out
    }

    /// The item playing at `t`: a line from just before it starts, a break once the singing has stopped.
    static func focus(_ items: [LyricItem], at t: Int) -> Int {
        var found = -1
        for (i, item) in items.enumerated() {
            let from: Int
            switch item {
            case .line(let line): from = line.start - lead
            case .pause(let start, _): from = start + 250
            }
            if from <= t { found = i } else { break }
        }
        return found
    }
}

/// The playhead the lyrics are drawn against: a clock of its own that runs every frame and is
/// steered toward the player's position rather than set to it. The shown time always moves
/// forward at the playback rate, a little faster when it has fallen behind and a little slower
/// when it has run ahead. Only a real jump (a seek, a skip) moves it at once.
struct LyricClock {
    private var shown = 0.0
    private var last: CFTimeInterval = 0
    private var started = false
    private var lastJump = Int.min

    mutating func frame(now: CFTimeInterval, reading: Double, playing: Bool, speed: Double, jump: Int) -> Int {
        let dt = started ? min(max((now - last) * 1000, 0), 100) : 0
        started = true
        last = now
        let error = reading - shown
        if jump != lastJump || abs(error) > 1200 {
            shown = reading
            lastJump = jump
        } else if !playing {
            shown += error * min(dt / 120, 1)
        } else {
            // Closes the gap with a time constant of 220 ms, never slower than half speed
            let rate = min(max(1 + error / 220, 0.5), 1.6)
            shown += dt * rate * speed
        }
        return Int(shown)
    }
}

/// Follows the song for the lyrics: the time to draw against, every frame, and which item is sung.
@MainActor
@Observable
final class LyricFollower {
    /// Milliseconds into the song, read while drawing.
    @ObservationIgnored private(set) var ms = 0
    /// The item being sung in the full list, and the line for the strip under the song's name.
    private(set) var focus = -1
    private(set) var stripLine: LyricLine?
    private(set) var items: [LyricItem] = []
    @ObservationIgnored var offsetMs = 0
    @ObservationIgnored private var sung: [LyricLine] = []
    @ObservationIgnored private var clock = LyricClock()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var proxy: Proxy?

    private final class Proxy: NSObject {
        weak var owner: LyricFollower?
        @objc func step(_ link: CADisplayLink) {
            MainActor.assumeIsolated { owner?.step(link.timestamp) }
        }
    }

    func set(_ lyrics: Lyrics?) {
        if case .synced(let lines, _, _, _)? = lyrics {
            items = LyricItem.items(lines)
            sung = lines.filter { !$0.text.trimmed.isEmpty }
        } else {
            items = []
            sung = []
        }
        focus = -1
        stripLine = nil
    }

    func start() {
        guard link == nil else { return }
        let proxy = Proxy()
        proxy.owner = self
        let link = CADisplayLink(target: proxy, selector: #selector(Proxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        self.proxy = proxy
    }

    /// How often to draw: smooth for the lyrics while the song plays, less for the line under the
    /// song's name, and barely at all while it's paused (the screen still follows a seek).
    func pace(playing: Bool, lyrics: Bool) {
        guard let link else { return }
        let range = !playing ? CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
            : lyrics ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.preferredFrameRateRange = range
    }

    func stop() {
        link?.invalidate()
        link = nil
        proxy = nil
    }

    private func step(_ now: CFTimeInterval) {
        let player = Player.shared
        let reading = player.positionNow * 1000 + Double(offsetMs)
        ms = clock.frame(now: now, reading: reading, playing: player.isPlaying, speed: Double(AppSettings.shared.playbackRate), jump: player.jumps)
        guard !items.isEmpty else { return }
        let at = LyricItem.focus(items, at: ms)
        if at != focus { focus = at }
        let index = max(Lrc.active(sung, at: ms + 200), 0)
        let line = sung.indices.contains(index) ? sung[index] : nil
        if line?.id != stripLine?.id { stripLine = line }
    }
}

/// A line measured once for its width: the rows of text, and each word's box on them.
final class LineLayout {
    struct Word {
        let start: Int
        let end: Int
        let row: Int
        let left: CGFloat
        let right: CGFloat
        /// Held long enough to glow and swell as it's sung.
        var held: Bool { end - start >= 950 }
    }

    let rows: [CTLine]
    let baselines: [CGFloat]
    let rowHeight: CGFloat
    let size: CGSize
    let words: [Word]
    let fontSize: CGFloat

    init(_ line: LyricLine, width: CGFloat, type: LyricType) {
        let attributed = NSAttributedString(string: line.text, attributes: [
            .font: type.font,
            .kern: type.kern,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let length = attributed.length
        var made: [CTLine] = []
        var ranges: [NSRange] = []
        var at = 0
        while at < length {
            let count = max(CTTypesetterSuggestLineBreak(typesetter, at, Double(max(width, 40))), 1)
            made.append(CTTypesetterCreateLine(typesetter, CFRange(location: at, length: count)))
            ranges.append(NSRange(location: at, length: count))
            at += count
        }
        rows = made
        rowHeight = type.lineHeight
        fontSize = type.font.pointSize
        let ascent = type.font.ascender, descent = -type.font.descender
        baselines = made.indices.map { CGFloat($0) * type.lineHeight + (type.lineHeight - (ascent + descent)) / 2 + ascent }
        size = CGSize(width: width, height: CGFloat(max(made.count, 1)) * type.lineHeight)

        var boxes: [Word] = []
        var cursor = 0
        for word in line.words {
            let count = (word.text as NSString).length
            if length > 0 {
                let from = min(max(cursor, 0), length - 1)
                let to = min(max(cursor + count - 1, from), length - 1)
                let row = ranges.firstIndex { NSLocationInRange(from, $0) } ?? 0
                let left = CTLineGetOffsetForStringIndex(made[row], from, nil)
                // A word broken across rows is treated as sitting on its first one
                let right = NSLocationInRange(to, ranges[row])
                    ? CTLineGetOffsetForStringIndex(made[row], to + 1, nil)
                    : CGFloat(CTLineGetTypographicBounds(made[row], nil, nil, nil))
                boxes.append(Word(start: word.start, end: word.end, row: row, left: left, right: max(right, left)))
            }
            cursor += count + 1
        }
        words = boxes
    }

    func top(_ row: Int) -> CGFloat { CGFloat(row) * rowHeight }
    func bottom(_ row: Int) -> CGFloat { CGFloat(row + 1) * rowHeight }

    func draw(_ context: GraphicsContext, alpha: CGFloat) {
        context.withCGContext { cg in
            cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            cg.setFillColor(UIColor(white: 1, alpha: alpha).cgColor)
            for (r, row) in rows.enumerated() {
                cg.textPosition = CGPoint(x: 0, y: baselines[r])
                CTLineDraw(row, cg)
            }
        }
    }
}

/// One line of lyrics. Not playing, it's plain white text (the list sets how bright). Playing,
/// it's two copies: a dim one, and a bright one revealed in time with the singing. Within each
/// word the edge moves at a steady rate across the word's width, feathered over a character or
/// so, so it reads as the words lighting up rather than a bar sliding along. The word being
/// sung lifts a couple of points off the line and settles back after; a held note swells a
/// touch and gives off a soft glow.
struct SweptLine: View {
    let layout: LineLayout
    let playing: Bool
    let follower: LyricFollower
    var unsung: CGFloat = 0.36

    /// Room above and below the text for a lifted word, a swelled letter and the glow.
    static let room: CGFloat = 10
    private static let rise: CGFloat = 2
    private static let swell: CGFloat = 0.04
    private static let spaceShare: CGFloat = 0.14

    var body: some View {
        Group {
            if playing {
                // The time is read on each tick and handed to the canvas: a canvas that doesn't use what the
                // timeline gives it is drawn once and kept, and the line never lit up past its first frame
                TimelineView(.animation) { timeline in
                    let t = follower.ms
                    Canvas { context, size in
                        _ = timeline.date
                        draw(context, size, at: t)
                    }
                }
            } else {
                Canvas { context, _ in
                    var c = context
                    c.translateBy(x: 0, y: Self.room)
                    layout.draw(c, alpha: 1)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height + Self.room * 2)
    }

    private static func smooth(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// How far a word is lifted off the line: up while it's sung, settling after.
    private static func lift(_ word: LineLayout.Word, _ t: Int) -> CGFloat {
        if t < word.start - 60 { return 0 }
        if t < word.end { return smooth(CGFloat(t - word.start + 60) / 180) }
        return 1 - smooth(CGFloat(t - word.end) / 420)
    }

    /// How bright a held note glows: building through the note, fading after it.
    private static func glow(_ word: LineLayout.Word, _ t: Int) -> CGFloat {
        if !word.held || t < word.start { return 0 }
        let build = smooth(CGFloat(t - word.start) / min(700, CGFloat(word.end - word.start) * 0.8))
        let fade = t > word.end ? 1 - smooth(CGFloat(t - word.end) / 500) : 1
        return build * fade
    }

    private func draw(_ base: GraphicsContext, _ size: CGSize, at t: Int) {
        var context = base
        context.translateBy(x: 0, y: Self.room)
        let words = layout.words
        let feather = layout.fontSize * 0.9
        let room = Self.room

        // The edge: on which row, and how far across it
        var row = 0
        var edge = -feather
        var everything = false
        if let last = words.last, t >= last.end {
            everything = true
        } else {
            for w in words {
                if t < w.start { break }
                row = w.row
                edge = t >= w.end ? w.right : w.left + (w.right - w.left) * CGFloat(t - w.start) / CGFloat(max(w.end - w.start, 1))
            }
        }

        // Glow first, under the letters
        let glowing = words.filter { Self.glow($0, t) > 0.01 }
        if let strongest = glowing.map({ Self.glow($0, t) }).max() {
            var soft = context
            soft.opacity = 0.62 * strongest
            soft.addFilter(.blur(radius: 6))
            soft.drawLayer { layer in
                for w in glowing {
                    let right = w.row < row || everything ? w.right : min(w.right, edge)
                    if right <= w.left { continue }
                    var c = layer
                    c.clip(to: Path(CGRect(x: w.left, y: layout.top(w.row), width: right - w.left, height: layout.rowHeight)))
                    c.translateBy(x: 0, y: -Self.rise * Self.lift(w, t))
                    layout.draw(c, alpha: 1)
                }
            }
        }

        // The line in pieces: whole rows, with lifted words cut out and drawn on their own
        let count = layout.rows.count
        for r in 0..<count {
            // Each row owns its band and no more
            let top = r == 0 ? -room : layout.top(r)
            let bottom = r == count - 1 ? layout.size.height + room : layout.bottom(r)
            var x: CGFloat = 0
            for w in words where w.row == r {
                let lift = Self.lift(w, t), glow = Self.glow(w, t)
                if lift < 0.02 && glow < 0.02 { continue }
                let pad = Self.spaceShare * layout.fontSize
                let left = max(x, w.left - pad)
                if left > x {
                    piece(context, CGRect(x: x, y: top, width: left - x, height: bottom - top), dy: 0, scale: 1, pivot: .zero,
                          edgeRow: row, edge: edge, everything: everything, feather: feather)
                }
                let pivot = CGPoint(x: (w.left + w.right) / 2, y: (layout.top(r) + layout.bottom(r)) / 2)
                piece(context, CGRect(x: left, y: top, width: w.right + pad - left, height: bottom - top), dy: -Self.rise * lift,
                      scale: 1 + Self.swell * glow, pivot: pivot, edgeRow: row, edge: edge, everything: everything, feather: feather)
                x = w.right + pad
            }
            piece(context, CGRect(x: x, y: top, width: size.width - x, height: bottom - top), dy: 0, scale: 1, pivot: .zero,
                  edgeRow: row, edge: edge, everything: everything, feather: feather)
        }
    }

    /// Part of the line: the dim copy, then the bright copy with whatever isn't sung yet erased.
    private func piece(_ base: GraphicsContext, _ clip: CGRect, dy: CGFloat, scale: CGFloat, pivot: CGPoint,
                       edgeRow: Int, edge: CGFloat, everything: Bool, feather: CGFloat) {
        if clip.width <= 0 { return }
        var context = base
        context.clip(to: Path(clip))
        context.translateBy(x: 0, y: dy)
        if scale != 1 {
            context.translateBy(x: pivot.x, y: pivot.y)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -pivot.x, y: -pivot.y)
        }
        layout.draw(context, alpha: unsung)
        let width = layout.size.width
        let count = layout.rows.count
        context.drawLayer { layer in
            layout.draw(layer, alpha: 1)
            if everything { return }
            var eraser = layer
            eraser.blendMode = .destinationOut
            for r in edgeRow..<count {
                let top = r == 0 ? -clip.height : layout.top(r)
                let bottom = r == count - 1 ? layout.size.height + clip.height : layout.bottom(r)
                if r > edgeRow {
                    eraser.fill(Path(CGRect(x: 0, y: top, width: width, height: bottom - top)), with: .color(.black))
                } else {
                    // Feathered: clear ahead of the edge, fading in behind it
                    let from = edge - feather / 2
                    eraser.fill(Path(CGRect(x: from, y: top, width: feather, height: bottom - top)),
                                with: .linearGradient(Gradient(colors: [.clear, .black]), startPoint: CGPoint(x: from, y: 0),
                                                      endPoint: CGPoint(x: from + feather, y: 0)))
                    let clear = from + feather
                    if clear < width { eraser.fill(Path(CGRect(x: clear, y: top, width: width - clear, height: bottom - top)), with: .color(.black)) }
                }
            }
        }
    }
}

/// Synced lyrics, the way a music app should show them. The line being sung sits a little below
/// the top and lights up as it's sung; the lines around it stay readable and the rest fall back
/// and blur with distance. When the singing moves on, each row sets off a moment after the one
/// above it, so the spacing opens as it leaves and closes as it lands. Breaks in the singing
/// open as three dots that fill as the break passes.
///
/// Drag to read ahead or back; a few seconds after letting go it returns to the singing. Tap a
/// line to play from it, hold one to share it.
struct LyricsPanel: View {
    let lyrics: Lyrics?
    let follower: LyricFollower
    var extras: [String?] = []
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var onSeek: (Int) -> Void = { _ in }
    var onShare: (Int) -> Void = { _ in }
    var onSource: () -> Void = {}
    var onTouch: () -> Void = {}

    static let gutter: CGFloat = 26

    var body: some View {
        switch lyrics {
        case nil:
            placeholder("Finding lyrics")
        case .some(.none):
            placeholder("No lyrics found for this song.")
        case .some(.plain(let text, let source)):
            plain(text, source: source)
        case .some(.synced(_, _, let source, _)):
            SyncedLyrics(follower: follower, extras: extras, topInset: topInset, bottomInset: bottomInset, source: source,
                         onSeek: onSeek, onShare: onShare, onSource: onSource, onTouch: onTouch)
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(Theme.font(24, .heavy)).foregroundStyle(.white.opacity(0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Self.gutter).padding(.top, topInset + 24)
    }

    private func plain(_ text: String, source: String) -> some View {
        let rows = text.components(separatedBy: .newlines)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    Text(row.isEmpty ? " " : row).font(Theme.font(26, .heavy)).foregroundStyle(.white.opacity(0.92)).lineSpacing(4)
                    if let extra = extras[safe: i] ?? nil {
                        Text(extra).font(Theme.font(18, .semibold)).foregroundStyle(.white.opacity(0.7)).padding(.top, 2).padding(.bottom, 10)
                    }
                }
                SourceLine(source: source, action: onSource).padding(.top, 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.gutter)
            .padding(.top, topInset + 12)
            .padding(.bottom, bottomInset + 48)
        }
        .scrollIndicators(.hidden)
        .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in onTouch() })
    }
}

private struct SourceLine: View {
    let source: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Lyrics from \(LyricsSource.name(source))").font(Theme.caption).foregroundStyle(.white.opacity(0.62))
        }
        .buttonStyle(.plain)
    }
}

/// The handover curve: a short gather, then away and settled well before the next line.
private let handover = Animation.timingCurve(0.41, 0, 0.12, 0.99, duration: 0.4)

private struct SyncedLyrics: View {
    let follower: LyricFollower
    let extras: [String?]
    let topInset: CGFloat
    let bottomInset: CGFloat
    let source: String
    let onSeek: (Int) -> Void
    let onShare: (Int) -> Void
    let onSource: () -> Void
    let onTouch: () -> Void

    @State private var position = ScrollPosition(idType: String.self)
    @State private var reading = false
    @State private var touch = 0
    @State private var placed = false
    @State private var layouts = LayoutStore()

    /// Measured lines, kept while the width stays the same.
    private final class LayoutStore {
        private var width: CGFloat = 0
        private var made: [Int: LineLayout] = [:]

        func layout(_ line: LyricLine, width: CGFloat) -> LineLayout {
            if width != self.width {
                self.width = width
                made = [:]
            }
            if let hit = made[line.id] { return hit }
            let fresh = LineLayout(line, width: width, type: .line)
            made[line.id] = fresh
            return fresh
        }
    }

    var body: some View {
        let items = follower.items
        let focus = follower.focus
        GeometryReader { geo in
            let width = max(geo.size.width - LyricsPanel.gutter * 2, 80)
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        let distance = focus < 0 ? i + 1 : i - focus
                        switch item {
                        case .line(let line):
                            LineRow(layout: layouts.layout(line, width: width), extra: extras[safe: line.id] ?? nil, distance: distance,
                                    reading: reading, follower: follower, trigger: focus)
                                .onTapGesture { onSeek(line.start) }
                                .onLongPressGesture(minimumDuration: 0.4) { onShare(line.id) }
                                .id(item.id)
                        case .pause(let start, let end):
                            BreakDots(start: start, end: end, focused: i == focus, follower: follower).id(item.id)
                        }
                    }
                    SourceLine(source: source, action: onSource).padding(.vertical, 20)
                    Color.clear.frame(height: max(geo.size.height - topInset - 160, 80))
                }
                .scrollTargetLayout()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LyricsPanel.gutter)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($position, anchor: .top)
            .safeAreaPadding(.top, topInset + 18)
            .safeAreaPadding(.bottom, bottomInset)
            .onScrollPhaseChange { _, phase in
                guard phase == .interacting || phase == .decelerating else { return }
                reading = true
                touch += 1
                onTouch()
            }
        }
        .onChange(of: focus) { _, now in follow(now, animated: placed) }
        .onAppear {
            follow(focus, animated: false)
            DispatchQueue.main.async { placed = true }
        }
        // A while after the last touch, back to the singing
        .task(id: touch) {
            guard reading else { return }
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            reading = false
            follow(follower.focus, animated: true)
        }
    }

    private func follow(_ index: Int, animated: Bool) {
        guard !reading, let first = follower.items.first else { return }
        let id = follower.items.indices.contains(index) ? follower.items[index].id : first.id
        if animated {
            withAnimation(handover) { position.scrollTo(id: id, anchor: .top) }
        } else {
            position.scrollTo(id: id, anchor: .top)
        }
    }
}

/// How bright a line stands by its distance from the one being sung. The next few stay easy to
/// read ahead; only the far ones fall back.
private let falloffAhead: [Double] = [1, 0.74, 0.6, 0.48, 0.4, 0.34]
private let falloffBehind = 0.4
/// How soft a line goes with distance, in points of blur: a hint of depth, never a smear.
private let falloffBlur: [CGFloat] = [0, 1, 1, 1.7, 2.4]

/// One sung line in the list, falling off with its distance from the one being sung.
private struct LineRow: View {
    let layout: LineLayout
    let extra: String?
    let distance: Int
    let reading: Bool
    let follower: LyricFollower
    let trigger: Int

    private var brightness: Double {
        if reading { return distance == 0 ? 1 : 0.62 }
        if distance < 0 { return falloffBehind }
        return falloffAhead[min(distance, falloffAhead.count - 1)]
    }

    var body: some View {
        let alpha = brightness
        let blur: CGFloat = reading ? 0 : falloffBlur[min(abs(distance), falloffBlur.count - 1)]
        // Rows below the sung line set off a beat after the one above
        let step = CGFloat(min(max(distance + 1, 0), 3))
        VStack(alignment: .leading, spacing: 4) {
            SweptLine(layout: layout, playing: distance == 0 && !reading, follower: follower)
            if let extra {
                Text(extra).font(Theme.font(18, .semibold)).foregroundStyle(.white.opacity(0.7)).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .scaleEffect(distance == 0 ? 1 : 0.98, anchor: .leading)
        .blur(radius: blur)
        .opacity(alpha)
        .animation(handover, value: distance)
        .animation(handover, value: reading)
        // Only the rows near the sung line set off; far ones (off screen) stay still, so a line change
        // doesn't start an animation on every line of the song
        .keyframeAnimator(initialValue: CGFloat(0), trigger: abs(distance) <= 6 ? trigger : -1) { view, lag in
            view.offset(y: lag)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(reading ? 0 : step * 7, duration: 0.14)
                CubicKeyframe(0, duration: 0.3 + step * 0.024)
            }
        }
    }
}

/// A break in the singing: three dots that open, fill as it passes, breathe, and fold away.
private struct BreakDots: View {
    let start: Int
    let end: Int
    let focused: Bool
    let follower: LyricFollower

    var body: some View {
        TimelineView(.animation(paused: !focused)) { timeline in
            let now = follower.ms
            Canvas { context, size in
                _ = timeline.date
                let t = now
                let span = max(end - start, 1)
                let p = min(max(CGFloat(t - start) / CGFloat(span), 0), 1)
                // Breathing while it waits, folding away in the last moments
                let closing = min(max(CGFloat(end - t) / 450, 0), 1)
                let breathe = 1 + 0.08 * sin(CGFloat(t % 2000) / 2000 * 2 * .pi)
                let r = 7 * breathe * closing * (size.height / 58)
                for k in 0..<3 {
                    let lit = min(max(p * 3 - CGFloat(k), 0), 1)
                    let center = CGPoint(x: 8 + CGFloat(k) * 26, y: size.height / 2)
                    context.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                                 with: .color(.white.opacity(0.3 + 0.7 * lit)))
                }
            }
        }
        .frame(height: focused ? 58 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        // Folded away it takes no room at all, not even the gap between rows
        .padding(.bottom, focused ? 0 : -15)
        .animation(.timingCurve(0.41, 0, 0.12, 0.99, duration: 0.52), value: focused)
    }
}

/// The line being sung, swept, under the song's name; tap for the full lyrics.
struct LyricStrip: View {
    let follower: LyricFollower
    let action: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let line = follower.stripLine {
                    SweptLine(layout: LineLayout(line, width: geo.size.width, type: .strip), playing: true, follower: follower)
                        .id(line.id)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.32), value: follower.stripLine?.id)
        }
        // Room for two rows whether the line needs one or two, so the title above doesn't bob with every line
        .frame(height: 44 + SweptLine.room * 2)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }
}
