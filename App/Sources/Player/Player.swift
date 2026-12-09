import AVFoundation
import MediaPlayer
import Observation
import UIKit

enum RepeatMode: String, Codable { case off, all, one }

/// The one player: a queue, AVPlayer, the lock screen and Control Center, and play history.
@MainActor
@Observable
final class Player {
    static let shared = Player()

    private(set) var queue: [Song] = []
    private(set) var index: Int = 0
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var duration: Double = 0
    private(set) var via: String?
    private(set) var kbps = 0
    /// Sleep timer: pause at this time, or when the current song ends.
    var sleepAt: Date?
    var sleepAfterSong = false
    var error: String?
    var repeatMode: RepeatMode = .off
    private(set) var shuffled = false
    /// The clock the lyrics and the seek bar read. Updated 4 times a second while playing.
    let clock = PlayerClock()
    /// Counts seeks and song changes, so the lyrics can tell a jump from drift.
    @ObservationIgnored private(set) var jumps = 0
    /// The position this instant, straight from the player; the clock only moves four times a second.
    var positionNow: Double {
        let t = player.currentTime().seconds
        return t.isFinite && player.currentItem != nil ? max(t, 0) : clock.time
    }

    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Song] { queue.indices.contains(index + 1) ? Array(queue[(index + 1)...]) : [] }

    private var player = AVPlayer()
    /// The song fading out while the next fades in (crossfade).
    @ObservationIgnored private var outgoing: AVPlayer?
    @ObservationIgnored private var fadeInNext = false
    @ObservationIgnored private var lastHandoff = Date.distantPast
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var radioSeed: String?
    @ObservationIgnored private var original: [Song] = []
    @ObservationIgnored private var retried = Set<String>()
    @ObservationIgnored private var listenedMs: Int64 = 0
    @ObservationIgnored private var listenId: String?
    @ObservationIgnored private var lastTick: Double = 0
    @ObservationIgnored private var artwork: (String, MPMediaItemArtwork)?
    private let library = Library.shared

    init() {
        configure(player)
        configureSession()
        configureRemote()
        restoreQueue()
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self, let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    self.isPlaying = false
                } else if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                    self.resume()
                }
                self.updateNowPlaying()
            }
        }
    }

    private func configure(_ p: AVPlayer) {
        p.automaticallyWaitsToMinimizeStalling = true
        p.allowsExternalPlayback = true
        p.defaultRate = AppSettings.shared.playbackRate
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    /// Speed and pitch from the sound settings: a record's rate change (pitch follows) or tempo (pitch kept).
    func applyRate() {
        let settings = AppSettings.shared
        player.defaultRate = settings.playbackRate
        player.currentItem?.audioTimePitchAlgorithm = settings.pitchFollows ? .varispeed : .spectral
        if isPlaying, player.rate > 0 { player.rate = settings.playbackRate }
        updateNowPlaying()
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    // MARK: Queue

    /// Plays `songs` from `start`. A single song is followed by its radio.
    func play(_ songs: [Song], from start: Int = 0, radio: Bool? = nil) {
        guard songs.indices.contains(start) else { return }
        songs.forEach(library.remember)
        finishListen()
        queue = songs
        original = songs
        index = start
        shuffled = false
        radioSeed = (radio ?? (songs.count == 1)) ? songs[start].id : nil
        retried.removeAll()
        load(autoplay: true)
        if radioSeed != nil { extendRadio() }
    }

    func playNext(_ song: Song) {
        library.remember(song)
        if queue.isEmpty { play([song]); return }
        queue.insert(song, at: index + 1)
    }

    func addToQueue(_ song: Song) {
        library.remember(song)
        if queue.isEmpty { play([song], radio: false); return }
        queue.append(song)
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        finishListen()
        index = i
        load(autoplay: true)
    }

    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
    }

    func moveInQueue(from: IndexSet, to: Int) {
        let currentId = current?.id
        var upcoming = upNext
        upcoming.move(fromOffsets: from, toOffset: to)
        queue = Array(queue[...index]) + upcoming
        if let currentId, let i = queue.firstIndex(where: { $0.id == currentId }) { index = i }
    }

    func toggleShuffle() {
        guard let now = current else { return }
        if shuffled {
            let rest = original.filter { s in s.id != now.id }
            queue = [now] + rest
            index = 0
        } else {
            original = queue
            queue = [now] + upNext.shuffled()
            index = 0
        }
        shuffled.toggle()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: Transport

    func toggle() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        if player.currentItem == nil {
            let at = restoredPosition
            restoredPosition = nil
            load(autoplay: true)
            if let at, let id = current?.id {
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    if current?.id == id { seek(to: at) }
                }
            }
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        outgoing?.pause()
        isPlaying = false
        updateNowPlaying()
        if let song = current {
            Handoff.shared.push(song, positionMs: Int64(clock.time * 1000), playing: false)
            Social.shared.nowPlaying(song, playing: false)
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        finishListen()
        if index + 1 < queue.count {
            index += 1
        } else if repeatMode == .all {
            index = 0
        } else {
            pause()
            seek(to: 0)
            return
        }
        load(autoplay: true)
    }

    func previous() {
        if clock.time > 4 || index == 0 { seek(to: 0); return }
        finishListen()
        index -= 1
        load(autoplay: true)
    }

    func seek(to seconds: Double) {
        let t = max(0, seconds)
        clock.time = t
        lastTick = t
        jumps += 1
        player.seek(to: CMTime(seconds: t, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
    }

    // MARK: Loading

    private func load(autoplay: Bool) {
        guard let song = current else { return }
        loadTask?.cancel()
        // A jump while a crossfade runs ends the fade at once
        if !fadeInNext, let fading = outgoing {
            fading.pause()
            fading.replaceCurrentItem(with: nil)
            outgoing = nil
            player.volume = 1
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        clock.time = 0
        lastTick = 0
        jumps += 1
        listenedMs = 0
        duration = Double(song.durationMs ?? 0) / 1000
        isLoading = true
        isPlaying = autoplay
        error = nil
        via = nil
        updateNowPlaying()
        if let file = LocalMusic.shared.url(song.id) ?? Downloads.shared.localURL(song.id) {
            start(ResolvedStream(videoId: song.id, url: file, mimeType: "audio/mp4", kbps: 0, expiresAt: .distantFuture,
                                 durationMs: song.durationMs ?? 0, headers: [:], via: "download"), song: song, autoplay: autoplay)
            return
        }
        loadTask = Task { [weak self] in
            do {
                let stream = try await StreamResolver.shared.resolve(song)
                guard let self, !Task.isCancelled, self.current?.id == song.id else { return }
                self.start(stream, song: song, autoplay: autoplay)
            } catch {
                guard let self, !Task.isCancelled, self.current?.id == song.id else { return }
                self.failed(song, message: error.localizedDescription)
            }
        }
    }

    private func start(_ stream: ResolvedStream, song: Song, autoplay: Bool) {
        let asset = stream.url.isFileURL ? AVURLAsset(url: stream.url)
            : AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        item.audioTimePitchAlgorithm = AppSettings.shared.pitchFollows ? .varispeed : .spectral
        // The sound effects run in a tap on the audio track
        Task {
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let mix = FxTap.mix(for: track) else { return }
            item.audioMix = mix
        }
        via = stream.via
        kbps = stream.kbps
        trace("start \(song.id) \(song.title) via \(stream.via)")
        if stream.durationMs > 0 { duration = Double(stream.durationMs) / 1000 }
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    trace("ready \(song.id)")
                    self.isLoading = false
                    let seconds = item.asset.duration.seconds
                    if seconds.isFinite, seconds > 0 { self.duration = seconds }
                    self.updateNowPlaying()
                case .failed:
                    trace("item failed \(song.id): \(message ?? "")")
                    self.itemFailed(song, message: message ?? "Playback failed")
                default: break
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
        player.replaceCurrentItem(with: item)
        player.defaultRate = AppSettings.shared.playbackRate
        if autoplay {
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        }
        isPlaying = autoplay
        updateNowPlaying()
        preloadNext()
        if fadeInNext { fadeInNext = false; runCrossfade() }
        saveQueue()
        Scrobbler.shared.nowPlaying(song)
        Social.shared.nowPlaying(song, playing: autoplay)
        Mixes.shared.songStarted()
        if stream.via != "download" && !song.id.hasPrefix(LocalMusic.prefix) { YouTubeAccount.shared.reportPlay(song) }
        Handoff.shared.push(song, positionMs: 0, playing: autoplay)
        lastHandoff = Date()
    }

    /// A stream that stopped working (expired or refused): resolve it again once, from where it was.
    private func itemFailed(_ song: Song, message: String) {
        let at = clock.time
        Task {
            await StreamResolver.shared.forget(song.id)
            guard current?.id == song.id else { return }
            if retried.insert(song.id).inserted {
                load(autoplay: true)
                if at > 1 {
                    try? await Task.sleep(for: .seconds(1.5))
                    if current?.id == song.id { seek(to: at) }
                }
            } else {
                failed(song, message: message)
            }
        }
    }

    private func failed(_ song: Song, message: String) {
        isLoading = false
        isPlaying = false
        error = message
        trace("can't play \(song.id): \(message)")
        updateNowPlaying()
        // Carry on with the rest of the queue rather than stopping the music
        if index + 1 < queue.count {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                if self.current?.id == song.id { self.next() }
            }
        }
    }

    private func ended() {
        finishListen(completed: true)
        if sleepAfterSong {
            sleepAfterSong = false
            pause()
            return
        }
        if repeatMode == .one {
            seek(to: 0)
            player.play()
            return
        }
        next()
    }

    private func preloadNext() {
        let upcoming = upNext.prefix(2)
        Task.detached(priority: .utility) {
            for song in upcoming { _ = try? await StreamResolver.shared.resolve(song) }
        }
        if radioSeed != nil, queue.count - index < 4 { extendRadio() }
    }

    /// Keeps a radio going: more songs like the one it started from.
    private func extendRadio() {
        guard radioTask == nil, let seed = radioSeed else { return }
        let from = queue.last?.id ?? seed
        radioTask = Task { [weak self] in
            defer { self?.radioTask = nil }
            guard let page = try? await YouTubeMusic.shared.next(videoId: from) else { return }
            guard let self, self.radioSeed == seed else { return }
            let known = Set(self.queue.map(\.id))
            let fresh = page.songs.filter { !known.contains($0.id) }
            fresh.forEach(self.library.remember)
            self.queue += fresh
        }
    }

    // MARK: Clock and history

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        if isPlaying, player.rate > 0 {
            let delta = seconds - lastTick
            if delta > 0, delta < 2 { listenedMs += Int64(delta * 1000) }
            if isLoading { isLoading = false }
        }
        if Int(seconds) / 10 != Int(lastTick) / 10, isPlaying { trace("playing \(current?.id ?? "") at \(Int(seconds)) s, rate \(player.rate)") }
        lastTick = seconds
        clock.time = seconds
        if let at = sleepAt, Date() >= at {
            sleepAt = nil
            pause()
        }
        if isPlaying, let song = current, Date().timeIntervalSince(lastHandoff) > 30 {
            lastHandoff = Date()
            Handoff.shared.push(song, positionMs: Int64(seconds * 1000), playing: true)
        }
        let fade = AppSettings.shared.crossfade
        if fade > 0, isPlaying, !isLoading, outgoing == nil, duration > fade * 2, duration - seconds <= fade, repeatMode != .one,
           index + 1 < queue.count {
            beginCrossfade()
        }
    }

    /// The app is going to the background: keep what was heard so far, in case it's closed there.
    /// The same listen is updated (not counted again) if it goes on afterwards.
    func saveListen() {
        guard let song = current, listenedMs > 5000 else { return }
        listenId = library.upsertPlay(listenId, song: song, ms: listenedMs, skipped: false)
    }

    /// Writes the listen that just finished to history (anything over 5 seconds).
    private func finishListen(completed: Bool = false) {
        defer { listenedMs = 0; listenId = nil }
        guard let song = current, listenedMs > 5000 else { return }
        let skipped = !completed && listenedMs < 30_000
        library.upsertPlay(listenId, song: song, ms: listenedMs, skipped: skipped)
        Scrobbler.shared.scrobble(song, heardMs: listenedMs)
    }

    // MARK: The queue across launches

    private struct SavedQueue: Codable {
        var songs: [Song]
        var index: Int
        var position: Double
        var radio: String?
    }

    @ObservationIgnored private var restoredPosition: Double?

    private static var queueFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("queue.json")
    }

    /// Keeps the queue and the place in it, so the next launch carries on (paused) where this one was.
    func saveQueue() {
        let saved = SavedQueue(songs: Array(queue.prefix(500)), index: min(index, max(queue.count - 1, 0)), position: clock.time, radio: radioSeed)
        let url = Self.queueFile
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: url, options: .atomic) }
        }
    }

    private func restoreQueue() {
        guard let data = try? Data(contentsOf: Self.queueFile), let saved = try? JSONDecoder().decode(SavedQueue.self, from: data),
              saved.songs.indices.contains(saved.index) else { return }
        queue = saved.songs
        original = saved.songs
        index = saved.index
        radioSeed = saved.radio
        clock.time = saved.position
        restoredPosition = saved.position > 3 ? saved.position : nil
        duration = Double(saved.songs[saved.index].durationMs ?? 0) / 1000
        isPlaying = false
    }

    // MARK: Crossfade

    /// The next song starts on a second player while this one plays out its last seconds.
    private func beginCrossfade() {
        finishListen(completed: true)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        statusObservation = nil
        outgoing = player
        let next = AVPlayer()
        next.volume = 0
        configure(next)
        player = next
        index += 1
        fadeInNext = true
        load(autoplay: true)
    }

    private func runCrossfade() {
        let seconds = max(AppSettings.shared.crossfade, 1)
        let fading = outgoing
        let incoming = player
        Task {
            let steps = 30
            for step in 1...steps {
                try? await Task.sleep(for: .seconds(seconds / Double(steps)))
                let t = Float(step) / Float(steps)
                incoming.volume = sin(t * .pi / 2)
                fading?.volume = cos(t * .pi / 2)
            }
            fading?.pause()
            fading?.replaceCurrentItem(with: nil)
            if outgoing === fading { outgoing = nil }
            incoming.volume = 1
        }
    }

    // MARK: Lock screen and Control Center

    private func configureRemote() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in self?.seek(to: t) }
            return .success
        }
        center.likeCommand.localizedTitle = "Like"
        center.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, let song = self.current else { return }
                self.library.toggleLike(song)
                self.updateNowPlaying()
            }
            return .success
        }
        center.likeCommand.isEnabled = true
    }

    func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let song = current else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artistLine,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying && !isLoading ? Double(AppSettings.shared.playbackRate) : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = song.album?.title { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork, artwork.0 == song.id { info[MPMediaItemPropertyArtwork] = artwork.1 }
        center.nowPlayingInfo = info
        MPRemoteCommandCenter.shared().likeCommand.isActive = library.isLiked(song.id)
        if artwork?.0 != song.id, let url = song.thumbURL { fetchArtwork(song.id, url) }
    }

    private func fetchArtwork(_ id: String, _ url: URL) {
        Task {
            guard let image = await ImageCache.shared.image(for: url), current?.id == id else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            artwork = (id, art)
            updateNowPlaying()
        }
    }
}

/// The play position, kept apart so only the views that show time redraw with it.
@MainActor
@Observable
final class PlayerClock {
    var time: Double = 0
}
