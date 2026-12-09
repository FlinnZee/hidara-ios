import SwiftUI

/// Now Playing: the one loud screen. A backdrop taken from the cover, the cover itself, and the controls.
/// Lyrics and the queue take the cover's place; the controls stay where they are.
struct NowPlayingView: View {
    @Environment(Router.self) private var router
    @Namespace private var glassSpace
    @State private var colors: [Color] = []
    @State private var coverImage: UIImage?
    @State private var bestPart: Double?
    @State private var motion: URL?

    var body: some View {
        let player = Player.shared
        ZStack {
            backdrop
            if let song = player.current {
                VStack(spacing: 0) {
                    Capsule().fill(.white.opacity(0.35)).frame(width: 38, height: 5).padding(.top, 8).padding(.bottom, 14)
                    switch router.mode {
                    case .cover:
                        Spacer(minLength: 8)
                        cover(song)
                        Spacer(minLength: 16)
                        titleRow(song)
                    case .lyrics:
                        compactHeader(song)
                        LyricsView(song: song).frame(maxHeight: .infinity)
                    case .queue:
                        compactHeader(song)
                        QueueView().frame(maxHeight: .infinity)
                    }
                    SeekBar(bestPart: bestPart).padding(.top, 18)
                    transport.padding(.vertical, 18)
                    bottomRow.padding(.bottom, 8)
                }
                .padding(.horizontal, 24)
            } else {
                MessageView(title: "Nothing playing", message: "Pick a song to start.")
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: Bindable(router).soundOpen) { SoundView().presentationDetents([.medium, .large]) }
        .task(id: player.current?.thumbnail) { await loadColors(player.current?.thumbnail) }
        .task(id: player.current?.id) {
            bestPart = nil
            guard let song = player.current else { return }
            bestPart = await BestPart.find(song.id, durationMs: song.durationMs)
        }
        .task(id: player.current?.id) {
            motion = nil
            guard let song = player.current else { return }
            motion = await MotionCovers.shared.clip(for: song)
        }
    }

    private var backdrop: some View {
        ZStack {
            Color.black
            LinearGradient(colors: colors.isEmpty ? [Theme.bg2, .black] : colors + [.black], startPoint: .top, endPoint: .bottom)
                .opacity(0.95)
            if let coverImage {
                Color.clear
                    .overlay { Image(uiImage: coverImage).resizable().scaledToFill().blur(radius: 80).opacity(0.35) }
                    .clipped()
            }
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private func loadColors(_ thumb: String?) async {
        guard let thumb, let url = URL(string: thumb), let image = await ImageCache.shared.image(for: url) else { return }
        coverImage = image
        colors = await CoverPalette.colors(for: image)
    }

    private func cover(_ song: Song) -> some View {
        let playing = Player.shared.isPlaying
        return Artwork(url: song.thumbnail, cornerRadius: 12)
            .overlay { if let motion { LoopingVideo(url: motion).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)) } }
            .aspectRatio(1, contentMode: .fit)
            .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
            .scaleEffect(playing ? 1 : 0.82)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: playing)
            .frame(maxWidth: .infinity)
    }

    private func titleRow(_ song: Song) -> some View {
        let library = Library.shared
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let bestPart {
                    Button { Player.shared.seek(to: bestPart) } label: {
                        Label("Best part", systemImage: "flame.fill").font(Theme.font(12, .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .glass(Capsule(), tint: Theme.accent.opacity(0.5), interactive: true)
                    .padding(.bottom, 4)
                }
                Text(song.title).font(Theme.font(21, .bold)).foregroundStyle(.white).lineLimit(1)
                Button {
                    if let id = song.artists.first(where: { $0.id?.hasPrefix("UC") == true })?.id { router.open(.artist(id)) }
                } label: {
                    Text(song.artistLine).font(Theme.font(17)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    GlassIcon(systemName: library.isLiked(song.id) ? "heart.fill" : "heart", size: 36, active: library.isLiked(song.id)) {
                        library.toggleLike(song)
                        Player.shared.updateNowPlaying()
                    }
                    SongMenu(song: song) {
                        Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).glass(Circle(), interactive: true)
                    }
                }
            }
        }
    }

    private func compactHeader(_ song: Song) -> some View {
        HStack(spacing: 12) {
            Artwork(url: song.thumbnail, cornerRadius: 6).frame(width: 56, height: 56)
                .onTapGesture { router.mode = .cover }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(Theme.font(17, .bold)).foregroundStyle(.white).lineLimit(1)
                Text(song.artistLine).font(Theme.font(15)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
            }
            Spacer()
            GlassIcon(systemName: Library.shared.isLiked(song.id) ? "heart.fill" : "heart", size: 36, active: Library.shared.isLiked(song.id)) {
                Library.shared.toggleLike(song)
            }
        }
        .padding(.bottom, 8)
    }

    private var transport: some View {
        let player = Player.shared
        return HStack {
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 30)) }
            Spacer()
            Button { player.toggle() } label: {
                ZStack {
                    if player.isLoading && player.isPlaying {
                        ProgressView().controlSize(.large).tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 44))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 72, height: 72)
            }
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 30)) }
            Spacer()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var bottomRow: some View {
        GlassGroup(spacing: 16) {
            HStack {
                modeButton(.lyrics, icon: "quote.bubble")
                Spacer()
                GlassIcon(systemName: "slider.vertical.3", size: 44,
                          tint: AppSettings.shared.fxOn && !AppSettings.shared.fx.isDefault ? Theme.accent.opacity(0.6) : nil) { router.soundOpen = true }
                    .glassID("sound", in: glassSpace)
                Spacer()
                SleepMenu()
                Spacer()
                RoutePicker().frame(width: 44, height: 44).glass(Circle(), interactive: true).glassID("route", in: glassSpace)
                Spacer()
                modeButton(.queue, icon: "list.bullet")
            }
        }
    }

    private func modeButton(_ mode: NowPlayingMode, icon: String) -> some View {
        let on = router.mode == mode
        return GlassIcon(systemName: icon, size: 44, tint: on ? Theme.accent.opacity(0.6) : nil) {
            withAnimation(.snappy) { router.mode = on ? .cover : mode }
        }
        .glassID(mode, in: glassSpace)
    }
}

/// The seek bar: drag anywhere on it; the times sit under it.
struct SeekBar: View {
    var bestPart: Double? = nil
    @State private var dragging: Double?

    var body: some View {
        let player = Player.shared
        let duration = max(player.duration, 1)
        let time = dragging ?? player.clock.time
        VStack(spacing: 6) {
            GeometryReader { geo in
                let fraction = min(max(time / duration, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(dragging == nil ? 0.9 : 1)).frame(width: geo.size.width * fraction)
                    if let bestPart, duration > 1 {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            .offset(x: geo.size.width * min(bestPart / duration, 1) - 3)
                    }
                }
                .frame(height: dragging == nil ? 6 : 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in dragging = min(max(v.location.x / geo.size.width, 0), 1) * duration }
                        .onEnded { v in
                            player.seek(to: min(max(v.location.x / geo.size.width, 0), 1) * duration)
                            dragging = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            HStack {
                Text(formatTime(time))
                Spacer()
                if let via = player.via {
                    Text([via == "jiosaavn" ? "JioSaavn" : via == "download" ? "Downloaded" : "YouTube", player.kbps > 0 ? "\(player.kbps) kbps" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.white.opacity(0.4))
                }
                Spacer()
                Text("-" + formatTime(max(duration - time, 0)))
            }
            .font(Theme.font(12, .medium)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.6))
        }
    }
}

/// Sleep timer: pause after a while, or at the end of this song.
struct SleepMenu: View {
    var body: some View {
        let player = Player.shared
        let on = player.sleepAt != nil || player.sleepAfterSong
        Menu {
            ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                Button("\(m) minutes") { player.sleepAfterSong = false; player.sleepAt = Date().addingTimeInterval(Double(m) * 60) }
            }
            Button("End of this song") { player.sleepAt = nil; player.sleepAfterSong = true }
            if on { Button("Turn off", role: .destructive) { player.sleepAt = nil; player.sleepAfterSong = false } }
        } label: {
            ZStack {
                Image(systemName: on ? "moon.zzz.fill" : "moon.zzz").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(on ? Theme.accent : .white)
            }
            .frame(width: 44, height: 44)
            .glass(Circle(), interactive: true)
        }
        .accessibilityLabel("Sleep timer")
    }
}
