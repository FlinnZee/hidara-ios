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
    /// Playing the song's music video (picture and sound together) right now
    var showingVideo: Bool { via == "video" }
    /// For the picture's layer
    var videoPlayer: AVPlayer { player }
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
    /// How long the crossfade under way lasts, when a Jam set it rather than the setting.
    @ObservationIgnored private var fadeSeconds: Double?
    @ObservationIgnored private var lastHandoff = Date.distantPast
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var radioSeed: String?
    @ObservationIgnored private var original: [Song] = []
    @ObservationIgnored private var retried = Set<String>()
    /// The length the source gave (YouTube's own, not the file's), and whether the clock ended the song
    @ObservationIgnored private var knownLength: Double = 0
    @ObservationIgnored private var endedByClock = false
    /// A music video that keeps stopping to load gives way to the song's own sound
    @ObservationIgnored private var stallObserver: NSObjectProtocol?
    @ObservationIgnored private var videoStalls = 0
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
                    JamDriver.shared.stoppedHere()
                } else if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                    self.resume()
                }
                self.updateNowPlaying()
            }
        }
        // Headphones or a car let go: the sound stops here. In a Jam that's this phone alone, not the room
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let raw, AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable, self.isPlaying else { return }
                JamDriver.shared.stoppedHere()
                self.pauseHere()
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

    /// Plain playback again, after a voice message borrowed the session for the microphone.
    func restoreSession() { configureSession() }

    // MARK: Queue

    /// Plays `songs` from `start`. A single song is followed by its radio.
    /// Plays `songs` from `start`. `start` left out: the whole list from its top, as a Play or Shuffle button
    /// plays it, not one song tapped in it.
    func play(_ songs: [Song], from start: Int? = nil, radio: Bool? = nil) {
        let whole = start == nil
        let start = start ?? 0
        guard songs.indices.contains(start) else { return }
        // In a Jam a song picked here joins the room's queue; a whole playlist played or shuffled is the host's
        // to bring in (anyone else adds its first song)
        if JamDriver.shared.active {
            JamDriver.shared.add(whole && songs.count > 1 ? songs : [songs[start]])
            return
        }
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
        if JamDriver.shared.active { JamDriver.shared.add([song], next: true); return }
        library.remember(song)
        if queue.isEmpty { play([song]); return }
        queue.insert(song, at: index + 1)
    }

    func addToQueue(_ song: Song) {
        if JamDriver.shared.active { JamDriver.shared.add([song]); return }
        library.remember(song)
        if queue.isEmpty { play([song], radio: false); return }
        queue.append(song)
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        if JamDriver.shared.active { JamDriver.shared.jump(to: i); return }
        finishListen()
        index = i
        load(autoplay: true)
    }

    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        if JamDriver.shared.active { JamDriver.shared.remove(at: i); return }
        queue.remove(at: i)
        if i < index { index -= 1 }
    }

    func moveInQueue(from: IndexSet, to: Int) {
        // A Jam's queue is in the room's order
        guard !JamDriver.shared.active else { return }
        let currentId = current?.id
        var upcoming = upNext
        upcoming.move(fromOffsets: from, toOffset: to)
        queue = Array(queue[...index]) + upcoming
        if let currentId, let i = queue.firstIndex(where: { $0.id == currentId }) { index = i }
    }

    /// Why shuffle and repeat don't answer in a Jam.
    static let jamOrder = "A Jam plays its queue in order for everyone. Shuffle and repeat come back when you leave."

    func toggleShuffle() {
        if JamDriver.shared.active { Social.shared.say(Self.jamOrder); return }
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
        if JamDriver.shared.active { Social.shared.say(Self.jamOrder); return }
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: Transport

    func toggle() { isPlaying ? pause() : resume() }

    func resume() {
        if JamDriver.shared.active { JamDriver.shared.play() } else { playHere() }
    }

    func pause() {
        if JamDriver.shared.active { JamDriver.shared.pause() } else { pauseHere() }
    }

    /// A pause from outside hidara (the lock screen, a headset, a car). In a Jam it quiets this phone
    /// alone, the host's too; the room plays on by its clock.
    func systemPause() {
        if JamDriver.shared.active { JamDriver.shared.stop() } else { pauseHere() }
    }

    func seek(to seconds: Double) {
        if JamDriver.shared.active { JamDriver.shared.seek(to: seconds) } else { seekHere(to: seconds) }
    }

    /// Plays on this phone, whatever a Jam's room is doing.
    func playHere() {
        guard current != nil else { return }
        if player.currentItem == nil {
            let at = restoredPosition
            restoredPosition = nil
            load(autoplay: true)
            if let at, let id = current?.id {
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    if current?.id == id { seekHere(to: at) }
                }
            }
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        updateNowPlaying()
        if let song = current { Social.shared.nowPlaying(song, playing: true) }
    }

    @ObservationIgnored private var resting: Task<Void, Never>?

    /// In the background with nothing playing: the audio is let go a few seconds on, so iOS can put
    /// the app to sleep. Holding it kept the phone awake (and warm) with no music on.
    func restSoon() {
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, !Task.isCancelled, !self.isPlaying, !JamDriver.shared.active,
                  UIApplication.shared.applicationState == .background else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            Social.shared.sleep()
            trace("asleep: nothing playing in the background")
        }
    }

    func pauseHere() {
        player.pause()
        outgoing?.pause()
        isPlaying = false
        updateNowPlaying()
        // Paused from the lock screen: the app sleeps once the moment has passed
        if UIApplication.shared.applicationState == .background { restSoon() }
        if let song = current {
            Handoff.shared.push(song, positionMs: Int64(clock.time * 1000), playing: false)
            Social.shared.nowPlaying(song, playing: false)
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        if JamDriver.shared.active { JamDriver.shared.next(); return }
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
        if JamDriver.shared.active { JamDriver.shared.previous(); return }
        if clock.time > 4 || index == 0 { seek(to: 0); return }
        finishListen()
        index -= 1
        load(autoplay: true)
    }

    func seekHere(to seconds: Double) {
        let t = max(0, seconds)
        endedByClock = false
        clock.time = t
        lastTick = t
        jumps += 1
        player.seek(to: CMTime(seconds: t, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
    }

    // MARK: Loading

    private func load(autoplay: Bool, from startAt: Double = 0) {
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
        clock.time = startAt
        lastTick = startAt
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
                                 durationMs: song.durationMs ?? 0, headers: [:], via: "download"), song: song, autoplay: autoplay, from: startAt)
            return
        }
        loadTask = Task { [weak self] in
            do {
                let stream = try await StreamResolver.shared.resolve(song)
                guard let self, !Task.isCancelled, self.current?.id == song.id else { return }
                self.start(stream, song: song, autoplay: autoplay, from: startAt)
            } catch {
                guard let self, !Task.isCancelled, self.current?.id == song.id else { return }
                self.failed(song, message: error.localizedDescription)
            }
        }
    }

    /// The music video for the song just started, when video mode is on and allows it: played in the
    /// song's place, from the same moment. Never in a Jam, during a crossfade, or for files and downloads.
    private func considerVideo(_ song: Song) {
        let videos = MusicVideos.shared
        guard videos.allowed, !JamDriver.shared.active, outgoing == nil, !song.id.hasPrefix(LocalMusic.prefix),
              Downloads.shared.localURL(song.id) == nil else { return }
        Task { [weak self] in
            guard let videoId = await videos.videoId(for: song.id) else { trace("no music video for \(song.id)"); return }
            let stream: ResolvedStream
            do { stream = try await StreamResolver.shared.video(videoId) } catch {
                trace("music video \(videoId) for \(song.id): \(error.localizedDescription)")
                return
            }
            guard let self, self.current?.id == song.id, !self.showingVideo, MusicVideos.shared.allowed, self.outgoing == nil else { return }
            // Loaded while the song plays on, so the switch doesn't stop to wait for the video
            guard let warm = await Player.warmUp(stream, from: self.positionNow + 0.5) else {
                trace("music video \(videoId) for \(song.id) didn't load in time")
                videos.giveUp(on: song.id)
                return
            }
            guard self.current?.id == song.id, !self.showingVideo, MusicVideos.shared.allowed, self.outgoing == nil else { return }
            self.start(stream, song: song, autoplay: self.isPlaying, from: self.positionNow, swap: true, prepared: warm)
        }
    }

    /// A video's item, loaded on a silent player of its own from `from`; nil when it fails or takes
    /// over 12 s to be ready to play smoothly.
    private static func warmUp(_ stream: ResolvedStream, from: Double) async -> AVPlayerItem? {
        let asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        let warm = AVPlayer()
        warm.isMuted = true
        warm.replaceCurrentItem(with: item)
        defer { warm.replaceCurrentItem(with: nil) }
        let deadline = Date().addingTimeInterval(12)
        var sought = false
        while Date() < deadline {
            if item.status == .failed { return nil }
            if item.status == .readyToPlay {
                if !sought {
                    sought = true
                    _ = await item.seek(to: CMTime(seconds: from, preferredTimescale: 1000))
                } else if item.isPlaybackLikelyToKeepUp {
                    return item
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// Back to the song's own sound from the video, at the same moment.
    private func backToSong(_ song: Song, why: String) {
        trace("music video for \(song.id) gave way: \(why)")
        MusicVideos.shared.giveUp(on: song.id)
        let at = positionNow
        Task { [weak self] in
            guard let stream = try? await StreamResolver.shared.resolve(song) else { return }
            guard let self, self.current?.id == song.id, self.showingVideo else { return }
            self.start(stream, song: song, autoplay: self.isPlaying, from: at, swap: true)
        }
    }

    /// Video mode switched: the video in, or the song's own sound back, from the same moment.
    func videoModeChanged() {
        guard let song = current else { return }
        if MusicVideos.shared.allowed {
            if !showingVideo { considerVideo(song) }
            return
        }
        guard showingVideo else { return }
        let at = positionNow
        Task { [weak self] in
            guard let stream = try? await StreamResolver.shared.resolve(song) else { return }
            guard let self, self.current?.id == song.id else { return }
            self.start(stream, song: song, autoplay: self.isPlaying, from: at, swap: true)
        }
    }

    /// `swap`: the same song from another source (its video, or back): nothing is announced again.
    private func start(_ stream: ResolvedStream, song: Song, autoplay: Bool, from startAt: Double = 0, swap: Bool = false,
                       prepared: AVPlayerItem? = nil) {
        let asset = (prepared?.asset as? AVURLAsset) ?? (stream.url.isFileURL ? AVURLAsset(url: stream.url)
            : AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]))
        let item = prepared ?? AVPlayerItem(asset: asset)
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
        knownLength = stream.durationMs > 0 ? Double(stream.durationMs) / 1000 : 0
        endedByClock = false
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
                    if seconds.isFinite, seconds > 0 {
                        let length = Player.trustedLength(known: self.knownLength, container: seconds)
                        if length != seconds { trace("file says \(Int(seconds)) s, the song is \(Int(length)) s") }
                        self.duration = length
                    }
                    self.updateNowPlaying()
                case .failed:
                    trace("item failed \(song.id): \(message ?? "")")
                    self.itemFailed(song, message: message ?? "Playback failed")
                default: break
                }
            }
        }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        stallObserver = nil
        videoStalls = 0
        if stream.via == "video" {
            stallObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item, self.showingVideo else { return }
                    self.videoStalls += 1
                    trace("music video stalled (\(self.videoStalls))")
                    if self.videoStalls >= 3 { self.backToSong(song, why: "kept stopping to load") }
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
        if startAt > 0 {
            item.seek(to: CMTime(seconds: startAt, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        }
        player.replaceCurrentItem(with: item)
        player.defaultRate = AppSettings.shared.playbackRate
        if autoplay {
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        }
        isPlaying = autoplay
        updateNowPlaying()
        if swap {
            jumps += 1
            return
        }
        preloadNext()
        if fadeInNext { fadeInNext = false; runCrossfade(over: fadeSeconds ?? AppSettings.shared.crossfade); fadeSeconds = nil }
        considerVideo(song)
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
        // A video that fails isn't the song failing: its own sound goes on
        if showingVideo {
            backToSong(song, why: message)
            return
        }
        let at = clock.time
        Task {
            await StreamResolver.shared.forget(song.id)
            guard current?.id == song.id else { return }
            if retried.insert(song.id).inserted {
                load(autoplay: true)
                if at > 1 {
                    try? await Task.sleep(for: .seconds(1.5))
                    if current?.id == song.id { seekHere(to: at) }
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
        // In a Jam the host's phone moves the room on; anyone else sees why and can try again
        if JamDriver.shared.active {
            JamDriver.shared.songFailed()
            return
        }
        // Carry on with the rest of the queue rather than stopping the music
        if index + 1 < queue.count {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                if self.current?.id == song.id { self.next() }
            }
        }
    }

    /// The song's length: the file's own, unless the source's length is known and the file disagrees
    /// by more than a few seconds (then the source is right).
    nonisolated static func trustedLength(known: Double, container: Double) -> Double {
        guard known > 0 else { return container }
        return abs(container - known) > max(3, known * 0.03) ? known : container
    }

    private func ended() {
        finishListen(completed: true)
        if JamDriver.shared.active {
            // The song ran out here; the room says when the next begins
            isPlaying = false
            updateNowPlaying()
            JamDriver.shared.songEnded()
            return
        }
        if sleepAfterSong {
            sleepAfterSong = false
            pauseHere()
            return
        }
        if repeatMode == .one {
            seekHere(to: 0)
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
        // Some of YouTube's audio files say they're longer than the song (often twice): the player
        // would go on in silence to that length, so the song ends when its real length is reached
        if knownLength > 0, !endedByClock, isPlaying, !isLoading, outgoing == nil, seconds >= knownLength + 1 {
            endedByClock = true
            trace("song ran out at \(Int(seconds)) s")
            ended()
            return
        }
        if let at = sleepAt, Date() >= at {
            sleepAt = nil
            pauseHere()
            JamDriver.shared.stoppedHere()
        }
        if isPlaying, let song = current, Date().timeIntervalSince(lastHandoff) > 30 {
            lastHandoff = Date()
            Handoff.shared.push(song, positionMs: Int64(seconds * 1000), playing: true)
        }
        let fade = JamDriver.shared.active ? 0 : AppSettings.shared.crossfade
        if fade > 0, isPlaying, !isLoading, outgoing == nil, duration > fade * 2, duration - seconds <= fade, repeatMode != .one,
           index + 1 < queue.count {
            beginCrossfade()
        }
    }

    /// The app is going to the background: keep what was heard so far, in case it's closed there.
    /// The same listen is updated (not counted again) if it goes on afterwards.
    func saveListen() {
        guard let song = current, listenedMs > 5000 else { return }
        listenId = library.upsertPlay(listenId, song: song, ms: listenedMs, skipped: false, jam: JamDriver.shared.active)
    }

    /// Writes the listen that just finished to history (anything over 5 seconds).
    private func finishListen(completed: Bool = false) {
        defer { listenedMs = 0; listenId = nil }
        guard let song = current, listenedMs > 5000 else { return }
        let skipped = !completed && listenedMs < 30_000
        library.upsertPlay(listenId, song: song, ms: listenedMs, skipped: skipped, jam: JamDriver.shared.active)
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
        // A Jam's queue is the room's; what was on before it is what comes back
        guard !JamDriver.shared.active else { return }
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

    // MARK: In a Jam

    /// What was on before a Jam, to go back to afterwards.
    struct Before {
        var queue: [Song]
        var original: [Song]
        var index: Int
        var position: Double
        var radio: String?
        var shuffled: Bool
        var repeatMode: RepeatMode
    }

    /// The song is loaded and can be steered.
    var ready: Bool { player.currentItem?.status == .readyToPlay }
    /// Sound is coming out right now.
    var sounding: Bool { player.timeControlStatus == .playing }
    var hasItem: Bool { player.currentItem != nil }

    /// The rest of what's queued here, in the order it would play: what a new Jam carries along. Songs the
    /// radio added on its own stay behind.
    var upcomingPicks: [Song] {
        let picked = Set(original.map(\.id))
        let rest = shuffled ? queue.enumerated().filter { $0.offset != index }.map(\.element) : upNext
        return radioSeed == nil ? rest : rest.filter { picked.contains($0.id) }
    }

    /// The room takes the player: what was on is put aside, and the radio, shuffle and repeat rest.
    func enterJam() -> Before? {
        finishListen()
        let before = queue.isEmpty ? nil : Before(queue: queue, original: original, index: index, position: clock.time, radio: radioSeed,
                                                  shuffled: shuffled, repeatMode: repeatMode)
        radioSeed = nil
        shuffled = false
        repeatMode = .off
        sleepAfterSong = false
        applyRate()
        return before
    }

    /// Back to what was on before the Jam, paused where it was. With nothing before, the song that was playing stays, paused.
    func leaveJam(_ before: Before?) {
        finishListen()
        loadTask?.cancel()
        player.pause()
        if let before {
            player.replaceCurrentItem(with: nil)
            queue = before.queue
            original = before.original
            index = before.index
            radioSeed = before.radio
            shuffled = before.shuffled
            repeatMode = before.repeatMode
            clock.time = before.position
            lastTick = before.position
            restoredPosition = before.position > 3 ? before.position : nil
            duration = Double(current?.durationMs ?? 0) / 1000
            isLoading = false
            error = nil
        } else if let song = current {
            queue = [song]
            original = [song]
            index = 0
        }
        isPlaying = false
        jumps += 1
        applyRate()
        updateNowPlaying()
    }

    /// The room's queue takes the place of this one. The song that's on plays on untouched.
    func follow(_ songs: [Song], index at: Int) {
        songs.forEach(library.remember)
        queue = songs
        original = songs
        index = min(max(at, 0), max(songs.count - 1, 0))
        guard songs.isEmpty else { return }
        finishListen()
        loadTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        clock.time = 0
        lastTick = 0
        duration = 0
        isPlaying = false
        isLoading = false
        updateNowPlaying()
    }

    /// Loads the room's song at `i`, that far into it.
    func cue(_ i: Int, from seconds: Double, autoplay: Bool) {
        guard queue.indices.contains(i) else { return }
        finishListen()
        index = i
        retried.removeAll()
        load(autoplay: autoplay, from: max(seconds, 0))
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

    /// A Jam moved on by its clock: the song here crosses into the room's song at `i`, starting `seconds` in,
    /// the old one fading out over `fade` seconds. The sound never stops, so the phone stays with the room.
    /// False when it can't now (something already fading, or nothing playing).
    func crossInto(_ i: Int, from seconds: Double, over fade: Double) -> Bool {
        guard queue.indices.contains(i), outgoing == nil, isPlaying, fade > 0.2 else { return false }
        finishListen(completed: true)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        statusObservation = nil
        outgoing = player
        let next = AVPlayer()
        next.volume = 0
        configure(next)
        player = next
        index = i
        retried.removeAll()
        fadeInNext = true
        fadeSeconds = fade
        load(autoplay: true, from: max(seconds, 0))
        return true
    }

    private func runCrossfade(over length: Double) {
        let seconds = max(length, 0.3)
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
        center.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.systemPause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying { self.systemPause() } else { self.resume() }
            }
            return .success
        }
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
