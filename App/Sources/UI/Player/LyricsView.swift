import SwiftUI

/// Apple-style synced lyrics, with one rule: lines never move or animate on their own. The only
/// thing that changes with the music is which line is lit. When the sung line leaves the screen,
/// the page turns (in one step, no scrolling animation) so it sits near the top again.
struct LyricsView: View {
    let song: Song
    @State private var lyrics: Lyrics?
    @State private var visible: Set<Int> = []
    @State private var readingUntil = Date.distantPast
    @State private var activeIndex = -1
    @State private var topLine: Int?
    @State private var extras: LyricsTranslator.Extras?
    private let tick = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            switch lyrics {
            case nil:
                VStack { ProgressView().tint(.white); Text("Finding lyrics").font(Theme.caption).foregroundStyle(.white.opacity(0.6)) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .some(.none):
                Text("No lyrics found for this song.").font(Theme.font(20, .bold)).foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            case .some(.plain(let text, let source)):
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(text).font(Theme.font(24, .bold)).foregroundStyle(.white.opacity(0.92)).lineSpacing(6)
                        Text("Lyrics from \(source)").font(Theme.caption).foregroundStyle(.white.opacity(0.4))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
            case .some(.synced(let lines, let source)):
                synced(lines, source: source)
            }
        }
        .task(id: song.id) {
            lyrics = nil
            activeIndex = -1
            topLine = nil
            extras = nil
            lyrics = await LyricsService.shared.lyrics(for: song)
        }
    }

    /// Turns the page when the sung line isn't comfortably on screen (not while the person reads).
    private func turnPage(to now: Int) {
        guard now >= 0, Date() > readingUntil else { return }
        let lowest = visible.max() ?? -1
        if visible.isEmpty || !visible.contains(now) || now >= lowest - 1 {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { topLine = max(now - 1, 0) }
        }
    }

    private func synced(_ lines: [LyricLine], source: String) -> some View {
        ScrollView {
            // A plain stack: songs have a few dozen lines, and every row must redraw when the sung line changes
            VStack(alignment: .leading, spacing: 22) {
                ForEach(lines) { line in
                    LyricRow(line: line, active: line.id == activeIndex,
                             translated: AppSettings.shared.lyricsTranslate ? (extras?.translated[safe: line.id] ?? nil) : nil,
                             romanised: AppSettings.shared.lyricsRomanise ? (extras?.romanised[safe: line.id] ?? nil) : nil)
                }
                Text("Lyrics from \(source)").font(Theme.caption).foregroundStyle(.white.opacity(0.4)).padding(.top, 12)
            }
            .scrollTargetLayout()
            .padding(.vertical, 24)
        }
        .scrollIndicators(.hidden)
        .scrollPosition(id: $topLine, anchor: .top)
        .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.6) { ids in visible = Set(ids) }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting || phase == .decelerating { readingUntil = Date().addingTimeInterval(5) }
        }
        .task(id: "\(song.id)|\(AppSettings.shared.lyricsTranslate)|\(AppSettings.shared.lyricsRomanise)|\(AppSettings.shared.lyricsLanguage)") {
            let settings = AppSettings.shared
            guard settings.lyricsTranslate || settings.lyricsRomanise else { return }
            extras = await LyricsTranslator.shared.extras(key: song.id, lines: lines.map(\.text), to: settings.lyricsLanguage)
        }
        .overlay(alignment: .topTrailing) { LyricsOptions() }
        .onReceive(tick) { _ in
            let now = Lrc.active(lines, at: Player.shared.clock.time + 0.15)
            guard now != activeIndex else { return }
            activeIndex = now
            turnPage(to: now)
        }
    }
}

/// One lyric line. Lit when sung, dim otherwise; tap to play from it. No motion of any kind.
private struct LyricRow: View {
    let line: LyricLine
    let active: Bool
    var translated: String? = nil
    var romanised: String? = nil

    var body: some View {
        let player = Player.shared
        VStack(alignment: .leading, spacing: 4) {
            Text(line.text.isEmpty ? "\u{2022}\u{2022}\u{2022}" : line.text)
                .font(Theme.font(30, .bold))
                .foregroundStyle(.white.opacity(active ? 1 : 0.32))
            if let romanised { Text(romanised).font(Theme.font(17, .semibold)).foregroundStyle(.white.opacity(active ? 0.75 : 0.25)) }
            if let translated { Text(translated).font(Theme.font(17, .medium)).foregroundStyle(.white.opacity(active ? 0.65 : 0.22)) }
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .onTapGesture { player.seek(to: line.start); if !player.isPlaying { player.resume() } }
            .contextMenu {
                Button {
                    guard let song = player.current else { return }
                    Task { @MainActor in
                        var cover: UIImage?
                        if let u = song.thumbURL { cover = await ImageCache.shared.image(for: u) }
                        if let image = LyricCard(song: song, lines: [line.text], cover: cover).render() { presentShare([image]) }
                    }
                } label: { Label("Share this line", systemImage: "square.and.arrow.up") }
            }
            .transaction { $0.animation = nil }
    }
}

struct QueueView: View {
    var body: some View {
        let player = Player.shared
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Up next").font(Theme.font(20, .bold)).foregroundStyle(.white)
                Spacer()
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        GlassIcon(systemName: "shuffle", size: 36, tint: player.shuffled ? Theme.accent.opacity(0.6) : nil) { player.toggleShuffle() }
                        GlassIcon(systemName: player.repeatMode == .one ? "repeat.1" : "repeat", size: 36,
                                  tint: player.repeatMode != .off ? Theme.accent.opacity(0.6) : nil) { player.cycleRepeat() }
                    }
                }
            }
            List {
                ForEach(Array(player.upNext.enumerated()), id: \.offset) { offset, song in
                    HStack(spacing: 12) {
                        Artwork(url: song.thumbnail, cornerRadius: 5).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).font(Theme.font(15, .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text(song.artistLine).font(Theme.font(13)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { player.jump(to: player.index + 1 + offset) }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowSeparator(.hidden)
                }
                .onMove { from, to in player.moveInQueue(from: from, to: to) }
                .onDelete { set in set.sorted(by: >).forEach { player.removeFromQueue(at: player.index + 1 + $0) } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.inactive))
        }
    }
}

/// Translate and romanise switches, and the language to translate into.
private struct LyricsOptions: View {
    static let languages: [(String, String)] = [
        ("en", "English"), ("si", "Sinhala"), ("ta", "Tamil"), ("hi", "Hindi"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
        ("ja", "Japanese"), ("ko", "Korean"), ("zh-CN", "Chinese"), ("pt", "Portuguese"), ("ar", "Arabic"), ("ru", "Russian"),
    ]

    var body: some View {
        @Bindable var settings = AppSettings.shared
        Menu {
            Toggle("Translate", isOn: $settings.lyricsTranslate)
            Toggle("Romanise", isOn: $settings.lyricsRomanise)
            Picker("Translate into", selection: $settings.lyricsLanguage) {
                ForEach(Self.languages, id: \.0) { Text($0.1).tag($0.0) }
            }
        } label: {
            Image(systemName: "character.bubble").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36).glass(Circle(), interactive: true)
        }
        .padding(.top, 4)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// A lyric share card: the cover's colours, the lines, and the song.
struct LyricCard: View {
    let song: Song
    let lines: [String]
    var cover: UIImage? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 14) {
                if let cover { Image(uiImage: cover).resizable().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 10)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(Theme.font(26, .bold)).lineLimit(1)
                    Text(song.artistLine).font(Theme.font(20)).opacity(0.7).lineLimit(1)
                }
            }
            ForEach(lines, id: \.self) { Text($0).font(Theme.font(44, .heavy)).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                HidaraMark(color: .white).frame(width: 22, height: 22)
                Text("hidara").font(.custom("Unbounded", size: 20).weight(.semibold))
            }
            .opacity(0.8)
        }
        .foregroundStyle(.white)
        .padding(64)
        .frame(width: 1080, height: 1350, alignment: .topLeading)
        .background(LinearGradient(colors: [Theme.accent, Color(hex: 0x1A0A05)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    @MainActor
    func render() -> UIImage? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 1
        return renderer.uiImage
    }
}

/// The system share sheet, from wherever the person is.
@MainActor
func presentShare(_ items: [Any]) {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
          var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
    while let presented = top.presentedViewController { top = presented }
    top.present(UIActivityViewController(activityItems: items, applicationActivities: nil), animated: true)
}
