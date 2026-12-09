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
            lyrics = await LyricsService.shared.lyrics(for: song)
        }
    }

    /// Turns the page when the sung line isn't comfortably on screen (not while the person reads).
    private func turnPage(to now: Int, proxy: ScrollViewProxy) {
        trace("lyrics: line \(now), on screen \(visible.min() ?? -1)...\(visible.max() ?? -1), reading \(Date() < readingUntil)")
        guard now >= 0, Date() > readingUntil else { return }
        let lowest = visible.max() ?? -1
        if visible.isEmpty || !visible.contains(now) || now >= lowest - 1 {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo(max(now - 1, 0), anchor: .top) }
        }
    }

    private func synced(_ lines: [LyricLine], source: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(lines) { line in
                        LyricRow(line: line, active: line.id == activeIndex)
                            .id(line.id)
                    }
                    Text("Lyrics from \(source)").font(Theme.caption).foregroundStyle(.white.opacity(0.4)).padding(.top, 12)
                }
                .scrollTargetLayout()
                .padding(.vertical, 24)
            }
            .scrollIndicators(.hidden)
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.6) { ids in visible = Set(ids) }
            .onScrollPhaseChange { _, phase in
                trace("lyrics: scroll phase \(phase)")
                if phase == .interacting || phase == .decelerating { readingUntil = Date().addingTimeInterval(5) }
            }
            .onReceive(tick) { _ in
                let now = Lrc.active(lines, at: Player.shared.clock.time + 0.15)
                guard now != activeIndex else { return }
                activeIndex = now
                turnPage(to: now, proxy: proxy)
            }
        }
    }
}

/// One lyric line. Lit when sung, dim otherwise; tap to play from it. No motion of any kind.
private struct LyricRow: View {
    let line: LyricLine
    let active: Bool

    var body: some View {
        let player = Player.shared
        Text(line.text.isEmpty ? "\u{2022}\u{2022}\u{2022}" : line.text)
            .font(Theme.font(30, .bold))
            .foregroundStyle(.white.opacity(active ? 1 : 0.32))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .onTapGesture { player.seek(to: line.start); if !player.isPlaying { player.resume() } }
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
