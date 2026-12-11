import SwiftUI

/// Now Playing. The cover runs edge to edge across the top and melts into its own colours,
/// which carry on down the screen behind the song's name, a line of the lyrics, the seek bar,
/// the transport and the toggles. Lyrics and Up next open in place: the cover flies into the
/// corner of a header and the cover's blur takes the background.
struct NowPlayingView: View {
    @Environment(Router.self) private var router
    @Namespace private var space
    @State private var look: ArtworkLook?
    @State private var bestPart: Double?
    @State private var motion: URL?
    @State private var lyrics: Lyrics?
    @State private var extras: [String?] = []
    @State private var offsetMs = 0
    @State private var follower = LyricFollower()
    @State private var touched = 0
    @State private var controlsShown = true
    @State private var sheet: PlayerSheet?
    @State private var skip: CGFloat = 0
    @State private var hint = 0

    private enum PlayerSheet: Identifiable {
        case sources, options, share(Int)

        var id: String {
            switch self {
            case .sources: return "sources"
            case .options: return "options"
            case .share(let from): return "share\(from)"
            }
        }
    }

    /// Seek bar, transport and toggles, for the panels to leave room for.
    private static let deckHeight: CGFloat = 232

    private var isSynced: Bool {
        if case .synced? = lyrics { return true }
        return false
    }

    var body: some View {
        let player = Player.shared
        let mode = router.mode
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let width = geo.size.width
            let height = geo.size.height + insets.top + insets.bottom
            let deckAlpha: Double = mode != .lyrics || controlsShown ? 1 : 0
            ZStack(alignment: .top) {
                PlayerBackdrop(look: look, seam: mode == .cover ? width * 0.6 : 0, blurred: mode != .cover)
                if let song = player.current {
                    if mode == .cover {
                        hero(song, width: width, shade: insets.top + 120)
                    } else {
                        panel(song, mode: mode, top: insets.top + 94, bottom: insets.bottom, height: height, deckAlpha: deckAlpha)
                        header(song, mode: mode).padding(.top, insets.top + 22)
                    }
                    if mode == .cover {
                        VStack(spacing: 10) {
                            Capsule().fill(.white.opacity(0.45)).frame(width: 38, height: 5)
                                .onTapGesture { router.nowPlaying = false }
                            // In a Jam, the way back to its room
                            if let jam = Social.shared.jams.state {
                                Button { router.open(.jam) } label: {
                                    Label("Playing from \(jam.title)", systemImage: "headphones")
                                        .font(Theme.font(13, .semibold)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(.black.opacity(0.28), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 60)
                            }
                        }
                        .padding(.top, insets.top + 8)
                    }
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if mode == .cover { songPane(song).transition(.opacity.combined(with: .move(edge: .bottom))) }
                        deck(song)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, max(insets.bottom, 12))
                    .opacity(deckAlpha)
                    .offset(y: (1 - deckAlpha) * 40)
                    .animation(.easeInOut(duration: controlsShown ? 0.26 : 0.7), value: deckAlpha)
                    // Stood down in the lyrics: a tap brings the controls back rather than pressing one
                    .overlay(alignment: .bottom) {
                        if deckAlpha < 0.5 {
                            Color.clear.frame(height: Self.deckHeight).contentShape(Rectangle()).onTapGesture { touched += 1 }
                        }
                    }
                } else {
                    MessageView(title: "Nothing playing", message: "Pick a song to start.").padding(.top, insets.top + 80)
                }
            }
            .frame(width: width, height: height)
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: Bindable(router).soundOpen) { SoundView().presentationDetents([.medium, .large]) }
        .sheet(item: $sheet) { which in
            if let song = player.current {
                switch which {
                case .sources:
                    LyricsSourceSheet(song: song, current: lyrics?.source, offsetMs: offsetMs,
                                      onLyrics: { lyrics = $0 },
                                      onOffset: { value in
                                          offsetMs = value
                                          Task { await LyricsService.shared.setOffset(song.id, value) }
                                      })
                case .options:
                    LyricsOptionsSheet(onShare: { sheet = .share(-1) })
                case .share(let from):
                    LyricShareSheet(song: song, lyrics: lyrics, extras: extras, start: from)
                }
            }
        }
        .task(id: player.current?.thumbnail) { look = await ArtworkLook.of(player.current?.thumbnail) ?? look }
        .task(id: player.current?.id) {
            bestPart = nil
            motion = nil
            lyrics = nil
            extras = []
            offsetMs = 0
            guard let song = player.current else { return }
            async let best = BestPart.find(song.id, durationMs: song.durationMs)
            async let clip = MotionCovers.shared.clip(for: song)
            let preference = LyricsSource(rawValue: AppSettings.shared.lyricsSource) ?? .auto
            let found = await LyricsService.shared.get(song, preference: preference)
            guard !Task.isCancelled else { return }
            lyrics = found.lyrics
            offsetMs = found.offsetMs
            bestPart = await best
            motion = await clip
        }
        .task(id: extrasKey) {
            guard let song = player.current else { return }
            extras = await lyricExtras(song, lyrics)
        }
        // In the lyrics the controls stand down after a few seconds; a touch brings them back
        .task(id: "\(mode)|\(touched)|\(isSynced)") {
            controlsShown = true
            guard mode == .lyrics, isSynced else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { controlsShown = false }
        }
        .onChange(of: lyrics) { _, now in follower.set(now) }
        .onChange(of: offsetMs) { _, now in follower.offsetMs = now }
        .onAppear { follower.start(); follower.pace(playing: player.isPlaying, lyrics: mode == .lyrics) }
        .onDisappear { follower.stop() }
        // The lyrics clock runs fast only while it shows something moving
        .onChange(of: player.isPlaying) { _, on in follower.pace(playing: on, lyrics: router.mode == .lyrics) }
        .onChange(of: router.mode) { _, now in follower.pace(playing: player.isPlaying, lyrics: now == .lyrics) }
    }

    private var extrasKey: String {
        let settings = AppSettings.shared
        return "\(Player.shared.current?.id ?? "")|\(lyrics?.source ?? "")|\(settings.lyricsTranslate)|\(settings.lyricsRomanise)|\(settings.lyricsLanguage)"
    }

    // MARK: Cover

    /// The cover across the top. A sideways drag skips, a double tap on either half goes back or
    /// ahead ten seconds, a pull down closes the player and a pull up opens Up next.
    private func hero(_ song: Song, width: CGFloat, shade: CGFloat) -> some View {
        let player = Player.shared
        return Artwork(url: song.thumbnail.map { Parse.upscale($0, size: 1200) }, cornerRadius: 0)
            .overlay {
                if player.showingVideo {
                    VideoLayerView(player: player.videoPlayer)
                } else if let motion {
                    LoopingVideo(url: motion, playing: player.isPlaying)
                }
            }
            .overlay(alignment: .top) {
                // Shade over its top for the status bar and the grabber to read on
                LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .black.opacity(0.2), location: 0.55),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: shade)
            }
            .overlay(alignment: hint < 0 ? .leading : .trailing) {
                if hint != 0 {
                    Text(hint < 0 ? "−10 s" : "+10 s").font(Theme.font(16, .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.5), in: Capsule())
                        .padding(24)
                        .transition(.opacity)
                }
            }
            // The bottom of the cover melts into the colours under it
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.6),
                                         .init(color: .black.opacity(0.3), location: 0.82), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .matchedGeometryEffect(id: "cover", in: space)
            .frame(width: width, height: width)
            .offset(x: skip * 0.85)
            .rotationEffect(.degrees(Double(skip) / 90))
            .scaleEffect(1 - min(abs(skip) / 4000, 0.06))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { at in
                let ahead = at.x > width / 2
                player.seek(to: max(player.positionNow + (ahead ? 10 : -10), 0))
                withAnimation(.easeOut(duration: 0.15)) { hint = ahead ? 1 : -1 }
                Task {
                    try? await Task.sleep(for: .milliseconds(650))
                    withAnimation(.easeOut(duration: 0.2)) { hint = 0 }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { v in
                        if abs(v.translation.width) > abs(v.translation.height) { skip = v.translation.width }
                    }
                    .onEnded { v in
                        let sideways = abs(v.translation.width) > abs(v.translation.height)
                        if sideways {
                            if v.translation.width < -96 { player.next() } else if v.translation.width > 96 { player.previous() }
                        } else if v.translation.height < -80 {
                            withAnimation(.smooth(duration: 0.44)) { router.mode = .queue }
                        } else if v.translation.height > 110 {
                            router.nowPlaying = false
                        }
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { skip = 0 }
                    }
            )
    }

    /// The song on its own pane of glass, with what can be done to it, and the line being sung.
    private func songPane(_ song: Song) -> some View {
        let player = Player.shared
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(song.title).font(Theme.font(19, .bold)).foregroundStyle(.white).lineLimit(1)
                        if song.explicit {
                            Text("E").font(Theme.font(10, .heavy)).foregroundStyle(.black.opacity(0.8))
                                .frame(width: 15, height: 15).background(.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                        }
                    }
                    Button {
                        if let id = song.artists.first(where: { $0.id?.hasPrefix("UC") == true })?.id { router.open(.artist(id)) }
                    } label: {
                        Text(song.artistLine).font(Theme.font(15, .medium)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 2)
                songButtons(song)
            }
            .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 10)
            .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
            if isSynced {
                LyricStrip(follower: follower) { withAnimation(.smooth(duration: 0.44)) { router.mode = .lyrics } }
                    .padding(.horizontal, 10)
            }
            if let problem = player.error {
                Text(problem).font(Theme.caption).foregroundStyle(Color(hex: 0xFF8A80)).lineLimit(3)
                    .padding(.top, 8).padding(.horizontal, 10)
            }
            Color.clear.frame(height: 12)
        }
    }

    private func songButtons(_ song: Song) -> some View {
        let library = Library.shared
        let liked = library.isLiked(song.id)
        return GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                GlassIcon(systemName: liked ? "heart.fill" : "heart", size: 40, active: liked) {
                    library.toggleLike(song)
                    Player.shared.updateNowPlaying()
                }
                Menu {
                    SongMenuItems(song: song)
                    Divider()
                    Menu {
                        ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                            Button("\(m) minutes") {
                                Player.shared.sleepAfterSong = false
                                Player.shared.sleepAt = Date().addingTimeInterval(Double(m) * 60)
                            }
                        }
                        Button("End of song") { Player.shared.sleepAt = nil; Player.shared.sleepAfterSong = true }
                        if Player.shared.sleepAt != nil || Player.shared.sleepAfterSong {
                            Button("Turn off timer", role: .destructive) { Player.shared.sleepAt = nil; Player.shared.sleepAfterSong = false }
                        }
                    } label: { Label("Stop playing in", systemImage: "moon") }
                    Button { router.soundOpen = true } label: { Label("Equalizer", systemImage: "slider.vertical.3") }
                    Button { sheet = .sources } label: { Label("Lyrics source", systemImage: "quote.opening") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40).glass(Circle(), interactive: true)
                }
            }
        }
    }

    // MARK: Lyrics and Up next

    /// The header beside the small cover.
    private func header(_ song: Song, mode: NowPlayingMode) -> some View {
        HStack(spacing: 14) {
            Artwork(url: song.thumbnail, cornerRadius: 7)
                .matchedGeometryEffect(id: "cover", in: space)
                .frame(width: 56, height: 56)
                .onTapGesture { withAnimation(.smooth(duration: 0.44)) { router.mode = .cover } }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(Theme.font(16, .bold)).foregroundStyle(.white).lineLimit(1)
                Text(song.artistLine).font(Theme.font(13)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
            }
            Spacer(minLength: 2)
            if mode == .lyrics, lyrics != nil, lyrics != Lyrics.none {
                let on = AppSettings.shared.lyricsTranslate || AppSettings.shared.lyricsRomanise
                GlassIcon(systemName: "translate", size: 40, tint: on ? Theme.accent.opacity(0.6) : nil) { sheet = .options }
            }
            songButtons(song)
        }
        .padding(.leading, 20).padding(.trailing, 16)
    }

    private func panel(_ song: Song, mode: NowPlayingMode, top: CGFloat, bottom: CGFloat, height: CGFloat, deckAlpha: Double) -> some View {
        let deck = Self.deckHeight + bottom
        return Group {
            if mode == .lyrics {
                LyricsPanel(lyrics: lyrics, follower: follower, extras: extras, topInset: top, bottomInset: deck + 20,
                            onSeek: { ms in
                                Player.shared.seek(to: Double(max(ms - offsetMs, 0)) / 1000)
                                if !Player.shared.isPlaying { Player.shared.resume() }
                                touched += 1
                            },
                            onShare: { sheet = .share($0) },
                            onSource: { sheet = .sources },
                            onTouch: { touched += 1 })
                    // Lines fade in under the header and out above the controls
                    .mask {
                        let shown = deck * deckAlpha
                        VStack(spacing: 0) {
                            Color.clear.frame(height: max(top - 4, 0))
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 34)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: height * 0.1)
                            Color.clear.frame(height: shown)
                        }
                        .animation(.easeInOut(duration: 0.5), value: deckAlpha)
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { touched += 1 })
            } else {
                QueueView()
                    .padding(.top, top).padding(.bottom, deck).padding(.horizontal, 20)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.86),
                                                 .init(color: .clear, location: 0.93)], startPoint: .top, endPoint: .bottom))
            }
        }
        .transition(.opacity.combined(with: .offset(y: 60)))
    }

    // MARK: The deck

    /// Seek bar, transport and the row of toggles.
    private func deck(_ song: Song) -> some View {
        let player = Player.shared
        let settings = AppSettings.shared
        return VStack(spacing: 0) {
            ThinSlider(bestPart: bestPart) {
                if let label = sleepLabel {
                    Text(label).font(Theme.font(12, .medium)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        QualityBadge()
                        if let bestPart, player.duration > 0, bestPart < player.duration - 5 {
                            Button { player.seek(to: bestPart); touched += 1 } label: {
                                Label("Best part", systemImage: "flame.fill").font(Theme.font(11, .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Theme.accent.opacity(0.55), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } onSeek: { touched += 1 }
            .padding(.horizontal, 10)
            // Shuffle and repeat at the ends, the three that matter on glass in the middle
            GlassGroup(spacing: 20) {
                HStack {
                    PlayerToggle(icon: "shuffle", on: player.shuffled) { player.toggleShuffle(); touched += 1 }
                    Spacer()
                    PlateButton(icon: "backward.fill", size: 30) { player.previous(); touched += 1 }
                    Spacer()
                    PlateButton(icon: player.isPlaying ? "pause.fill" : "play.fill", size: 38, busy: player.isLoading && player.isPlaying) {
                        player.toggle()
                        touched += 1
                    }
                    Spacer()
                    PlateButton(icon: "forward.fill", size: 30) { player.next(); touched += 1 }
                    Spacer()
                    PlayerToggle(icon: player.repeatMode == .one ? "repeat.1" : "repeat", on: player.repeatMode != .off) {
                        player.cycleRepeat()
                        touched += 1
                    }
                }
            }
            .padding(.top, 8).padding(.horizontal, 4)
            // What the player shows, on one pill: lyrics, sound, where it plays, what's next
            HStack(spacing: 16) {
                PlayerToggle(icon: "quote.bubble.fill", on: router.mode == .lyrics) { show(.lyrics) }
                PlayerToggle(icon: "slider.horizontal.3", on: settings.fxOn && !settings.fx.isDefault, glow: Theme.accent) {
                    router.soundOpen = true
                    touched += 1
                }
                RoutePicker().frame(width: 40, height: 40)
                if player.showingVideo || !MusicVideos.shared.on {
                    PlayerToggle(icon: "film", on: player.showingVideo) {
                        MusicVideos.shared.on.toggle()
                        player.videoModeChanged()
                        touched += 1
                    }
                }
                PlayerToggle(icon: "list.bullet", on: router.mode == .queue) { show(.queue) }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glass(Capsule())
            .padding(.top, 18).padding(.bottom, 12)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { touched += 1 })
    }

    private func show(_ mode: NowPlayingMode) {
        withAnimation(.smooth(duration: 0.44)) { router.mode = router.mode == mode ? .cover : mode }
        touched += 1
    }

    private var sleepLabel: String? {
        let player = Player.shared
        if let at = player.sleepAt { return "Sleep in \(formatTime(max(at.timeIntervalSinceNow, 0)))" }
        return player.sleepAfterSong ? "End of song" : nil
    }
}

/// A toggle on the player: a white disc when on, a soft glyph when off.
struct PlayerToggle: View {
    let icon: String
    let on: Bool
    var size: CGFloat = 40
    var glow: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white.opacity(0.62))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(on ? 0.92 : 0)))
                .shadow(color: (glow ?? .clear).opacity(on ? 0.8 : 0), radius: on ? 10 : 0)
                .contentShape(Circle())
        }
        .buttonStyle(PressDip(scale: 0.88))
        .animation(.easeInOut(duration: 0.2), value: on)
    }
}

/// A transport button on a round pane of glass, which gives a little under the finger.
struct PlateButton: View {
    let icon: String
    let size: CGFloat
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size * 0.8, weight: .regular))
                .foregroundStyle(.white.opacity(busy ? 0.5 : 1))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size * 1.9, height: size * 1.9)
                .glass(Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressDip(scale: 0.9))
        .sensoryFeedback(.impact(weight: .light), trigger: icon)
    }
}

/// The press answer shared by the player's buttons: the button dips and springs back.
struct PressDip: ButtonStyle {
    var scale: CGFloat = 0.84

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

/// The real format playing: where it comes from and its bitrate.
private struct QualityBadge: View {
    var body: some View {
        let player = Player.shared
        if let via = player.via {
            let name = via == "jiosaavn" ? "JioSaavn" : via == "download" ? "Downloaded" : via == "local" ? "On this iPhone" : "YouTube"
            let label = player.kbps > 0 ? "\(name) · \(player.kbps) kbps" : name
            Text(label).font(Theme.font(10.5, .semibold)).tracking(0.6)
                .foregroundStyle(.white.opacity(player.kbps >= 256 ? 1 : 0.62))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(player.kbps >= 256 ? 0.62 : 0.25), lineWidth: 0.5))
                .lineLimit(1)
        }
    }
}

/// The thin seek bar: a hairline that thickens under the finger, the elapsed time under its
/// start and the time left under its end. `middle` sits between the two.
struct ThinSlider<Middle: View>: View {
    var bestPart: Double?
    @ViewBuilder var middle: Middle
    var onSeek: () -> Void = {}
    @State private var dragging: Double?

    var body: some View {
        let player = Player.shared
        let duration = max(player.duration, 1)
        let time = dragging ?? player.clock.time
        VStack(spacing: 2) {
            GeometryReader { geo in
                let fraction = min(max(time / duration, 0), 1)
                let waiting = player.isLoading && player.isPlaying
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white.opacity(dragging == nil ? 0.85 : 1)).frame(width: geo.size.width * (waiting ? 0 : fraction))
                    if waiting { BufferingSheen() }
                    if let bestPart, player.duration > 1, bestPart < player.duration {
                        Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(x: geo.size.width * bestPart / duration - 3.5)
                    }
                }
                .frame(height: dragging == nil ? 5 : 10)
                .clipShape(Capsule())
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in dragging = min(max(v.location.x / geo.size.width, 0), 1) * duration }
                        .onEnded { v in
                            player.seek(to: min(max(v.location.x / geo.size.width, 0), 1) * duration)
                            dragging = nil
                            onSeek()
                        }
                )
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: dragging == nil)
                .sensoryFeedback(.selection, trigger: dragging == nil)
            }
            .frame(height: 28)
            HStack(spacing: 8) {
                Text(formatTime(time))
                Spacer(minLength: 0)
                middle
                Spacer(minLength: 0)
                Text("-" + formatTime(max(duration - time, 0)))
            }
            .font(Theme.font(12, .medium)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.62))
            .frame(height: 22)
        }
    }
}

/// A band of light sweeping the bar while the song loads.
private struct BufferingSheen: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            GeometryReader { geo in
                let p = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                let band = geo.size.width * 0.34
                LinearGradient(colors: [.clear, .white.opacity(0.8), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: -band + (geo.size.width + band) * p)
            }
        }
    }
}
