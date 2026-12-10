import Foundation

/// The player follows the Jam. While this phone is in one, the player's queue is the room's
/// and a few times a second the song here is held to the room's clock: a jump when it has
/// drifted further than can't be heard. The room's host steers; here that means the buttons
/// (in hidara, on the lock screen, on a headset) go to the room instead of the player.
///
/// Anyone can stop the sound on their own phone: a pause here, a call coming in. The room
/// plays on, and pressing play joins back in where it is by then.
///
/// The room keeps its own time, and so does this phone: a little before a song ends the next one
/// crosses over into it, by the same sum the server does, in the background and with no word from
/// anyone. The sound never stops between songs, so iOS keeps hidara running for the room. On the
/// host's phone, songs related to what people picked are suggested for the room, so it never runs dry.
@MainActor
final class JamDriver {
    static let shared = JamDriver()

    /// This phone is in a Jam: the player belongs to the room.
    private(set) var active = false

    /// The room's queue as the player holds it, by each song's id in the queue.
    private var mirrored: [String] = []
    /// The sound is stopped on this phone alone; the room plays on.
    private var held = false
    private var lastSeek: Int64 = 0
    private var lead = JamDriver.startLead
    /// The last jump hasn't been judged yet.
    private var judging = false
    /// The song whose end this phone (as host) already told the room about.
    private var reportedEnd: String?
    private var clockStamp = ""
    private var ticking: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var lastNote: Int64 = 0
    private var before: Player.Before?
    private var watching = false
    /// The pick the room's suggestions follow, and the last song they were topped up from.
    private var seededFrom: String?
    private var toppedFrom: String?
    private var suggesting: Task<Void, Never>?

    private static let tickMs = 250
    /// A song loads for about this long, so it's asked for that much further on.
    private static let loadAhead: Int64 = 700
    private static let startLead: Int64 = 150
    /// Past a song's length by this much, the room is told it's over whatever this phone is doing.
    private static let endSlack: Int64 = 2_000
    private static let noteEvery: Int64 = 4_000
    /// Less of the old song left than this, the next one simply starts.
    private static let crossMin: Int64 = 800
    /// The next song began this long ago or more (the phone was asleep or the song stalled): no crossover, just be there.
    private static let crossLate: Int64 = 2_000
    /// Fewer songs than this to come, and the host's phone suggests more.
    private static let lowWater = 3
    private static let suggestCount = 10
    private static let suggestSettle = 3_000

    private var jams: JamClient { Social.shared.jams }
    private var player: Player { Player.shared }

    /// Starts following the Jam client: called once, when the app opens.
    func watch() {
        guard !watching else { return }
        watching = true
        jams.onChange = { [weak self] jam in self?.apply(jam) }
        apply(jams.state)
    }

    private func apply(_ jam: JamState?) {
        guard let jam else {
            if active { leave() }
            return
        }
        if !active { enter() }
        let stamp = "\(jam.id)|\(jam.index)|\(jam.at)|\(jam.pos)|\(jam.playing)"
        if stamp != clockStamp {
            clockStamp = stamp
            reportedEnd = nil
        }
        if jam.queue.map(\.qid) != mirrored { mirror(jam) }
        tick()
        suggest(jam)
    }

    private func enter() {
        // Effects, speed and crossfade rest, so everyone hears the song the same way
        AppSettings.shared.resting = true
        before = player.enterJam()
        active = true
        held = false
        mirrored = []
        judging = false
        lead = Self.startLead
        reportedEnd = nil
        clockStamp = ""
        seededFrom = nil
        toppedFrom = nil
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Self.tickMs))
                if Task.isCancelled { return }
                self?.tick()
            }
        }
    }

    private func leave() {
        active = false
        ticking?.cancel()
        ticking = nil
        startTask?.cancel()
        startTask = nil
        suggesting?.cancel()
        suggesting = nil
        mirrored = []
        held = false
        AppSettings.shared.resting = false
        player.leaveJam(before)
        before = nil
        player.saveQueue()
    }

    /// Makes the player's queue the room's. The song that's playing, when it's the room's too, plays on untouched.
    private func mirror(_ jam: JamState) {
        let songs = jam.queue.map(\.song)
        let at = player.index
        var same = false
        if let current = jam.current, player.hasItem, player.current?.id == current.song.id {
            same = mirrored.isEmpty || (mirrored.indices.contains(at) && mirrored[at] == current.qid)
        }
        player.follow(songs, index: jam.index)
        if !same, !songs.isEmpty {
            cue(jam, at: min(max(jam.index, 0), songs.count - 1))
        }
        mirrored = jam.queue.map(\.qid)
    }

    /// Loads the room's song where the room is in it by now.
    private func cue(_ jam: JamState, at: Int) {
        let now = nowMs()
        let room = JamClock.roomPosition(jam, now)
        let going = jam.playing && !jam.done
        let from = max(room + (going && room >= 0 ? Self.loadAhead : 0), 0)
        player.cue(at, from: Double(from) / 1000, autoplay: going && !held && room >= 0)
        lastSeek = now
        judging = false
    }

    private func tick() {
        guard active else { return }
        // The room keeps its own time: a song that's due begins here too, whether or not the hub has said so
        jams.rollNow()
        guard let jam = jams.state else { return }
        guard let item = jam.current else {
            if player.isPlaying { player.pauseHere() }
            return
        }
        let now = nowMs()
        let room = JamClock.roomPosition(jam, now)
        guard let at = mirrored.firstIndex(of: item.qid), at < player.queue.count else { return }
        // The room moved to another song
        if player.index != at {
            let going = jam.playing && !jam.done
            let from = player.index
            let left = player.duration > 0 ? Int64((player.duration - player.positionNow) * 1000) : 0
            let ending = jam.queue.indices.contains(jam.index - 1) ? jam.queue[jam.index - 1].song.durationMs ?? 0 : 0
            // The song ending here crosses over into the next one, as it does everywhere in the room
            let follows = going && !held && at == from + 1 && room >= 0 && room < Self.crossLate && player.isPlaying
                && left > Self.crossMin && JamClock.fadeOf(ending) > 0
            lastSeek = now
            judging = false
            if follows, player.crossInto(at, from: Double(room + Self.loadAhead) / 1000, over: Double(min(JamClock.fadeMs, left)) / 1000) {
                return
            }
            cue(jam, at: at)
        }
        let known = Int64(player.duration * 1000)
        let duration = known > 0 ? known : item.song.durationMs ?? 0
        // A song whose length the room doesn't know: the host's phone says when it's over, even if it stalled here
        if jam.mine, jam.playing, !jam.done, !selfTimed(jam), duration > 0, room > duration + Self.endSlack { reportEnd(jam) }
        if held { return }
        if !player.hasItem, !player.isLoading, player.error == nil {
            cue(jam, at: at)
            return
        }
        let here = Int64(player.positionNow * 1000)
        let sinceSeek = now - lastSeek
        // What the last jump left: how far behind the room, once it has landed
        if judging, sinceSeek > JamClock.seekRestMs, jam.playing, player.sounding {
            judging = false
            lead = JamClock.nextLead(lead, behind: room - here)
        }
        let move = JamClock.syncMove(room: room, roomPlaying: jam.playing, done: jam.done, here: here, herePaused: !player.isPlaying,
                                     ready: player.ready, durationMs: duration, sinceSeek: sinceSeek, lead: lead)
        switch move {
        case .pause:
            player.pauseHere()
        case .play:
            player.playHere()
        case .seek(let to):
            lastSeek = now
            judging = jam.playing
            player.seekHere(to: Double(to) / 1000)
            if jam.playing, !player.isPlaying { player.playHere() }
        case .none:
            break
        }
        // The song begins in a moment: be there on the beat, not on the next tick
        if jam.playing, room < 0, room > -5_000, startTask == nil {
            startTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(-room)))
                guard let self, !Task.isCancelled else { return }
                self.startTask = nil
                self.tick()
            }
        }
    }

    /// The room knows this song's length, so it moves on by its own clock; nobody needs to say it ended.
    private func selfTimed(_ jam: JamState) -> Bool { (jam.current?.song.durationMs ?? 0) > 0 }

    private func reportEnd(_ jam: JamState) {
        guard !selfTimed(jam), let qid = jam.current?.qid, reportedEnd != qid else { return }
        reportedEnd = qid
        jams.control("next", qid: qid, ended: true)
    }

    // MARK: What the player says

    /// The host's phone keeps the room in songs: when someone picks a song, the suggestions waiting behind the
    /// picks make way for ones that follow it; when the queue runs low, more come. Only the host's phone does
    /// this, and a moment after the last change, so picks made together are followed once.
    private func suggest(_ jam: JamState) {
        guard jam.mine, suggesting == nil else { return }
        let pick = newestPick(jam)
        let fresh = pick != nil && pick?.qid != seededFrom
        let low = jam.queue.count - jam.index - 1 < Self.lowWater && jam.queue.last.map { $0.qid != toppedFrom } == true
        guard fresh || low else { return }
        let id = jam.id
        suggesting = Task { [weak self] in
            defer { self?.suggesting = nil }
            try? await Task.sleep(for: .milliseconds(Self.suggestSettle))
            guard let self, !Task.isCancelled, let now = self.jams.state, now.mine, now.id == id else { return }
            let follow = self.newestPick(now).flatMap { $0.qid != self.seededFrom ? $0 : nil }
            guard let seed = follow ?? now.queue.last else { return }
            guard let songs = try? await YouTubeMusic.shared.next(videoId: seed.song.id).songs, !songs.isEmpty, !Task.isCancelled else { return }
            let have = Set((self.jams.state?.queue ?? now.queue).map(\.song.id))
            var seen = Set<String>()
            let picks = Array(songs.filter { !have.contains($0.id) && JamClock.streamable($0) && seen.insert($0.id).inserted }.prefix(Self.suggestCount))
            if let follow { self.seededFrom = follow.qid } else { self.toppedFrom = seed.qid }
            if !picks.isEmpty || follow != nil { self.jams.fill(picks, fresh: follow != nil) }
        }
    }

    /// The song someone picked most recently that's still to come or playing.
    private func newestPick(_ jam: JamState) -> JamItem? {
        jam.queue.indices.last { !jam.queue[$0].auto && $0 >= jam.index }.map { jam.queue[$0] }
    }

    /// The song ran out on this phone before the room moved on; the room says when the next begins.
    func songEnded() {
        guard active, let jam = jams.state else { return }
        if jam.mine { reportEnd(jam) }
        tick()
    }

    /// The song can't play on this phone. The host's phone moves the room on.
    func songFailed() {
        guard active, let jam = jams.state, jam.mine, let item = jam.current else { return }
        jams.control("next", qid: item.qid)
    }

    /// The sound stopped here and nobody in hidara asked: a call, the sleep timer.
    func stoppedHere() {
        if active { held = true }
    }

    // MARK: What the person presses

    /// The system stopped the sound here: the lock screen, a headset or a car. That's about this phone, not
    /// the room, so it quiets this phone alone, the host's too; the room plays on by its clock.
    func stop() {
        guard jams.state != nil else { return }
        hold()
    }

    private func hold() {
        guard player.isPlaying else { return }
        held = true
        player.pauseHere()
        jams.notice("Paused on this phone. The Jam plays on; press play to join back in.")
    }

    private func notHost(_ jam: JamState) {
        let now = nowMs()
        guard now - lastNote >= Self.noteEvery else { return }
        lastNote = now
        jams.notice("\(jam.host?.name ?? "The host") steers this Jam. You can add songs to it.")
    }

    func play() {
        guard let jam = jams.state else { return }
        held = false
        if jam.playing, !jam.done {
            // Back in with the room, where it is by now
            tick()
        } else if jam.steers {
            jams.control("play")
        } else {
            notHost(jam)
        }
    }

    func pause() {
        guard let jam = jams.state else { return }
        if jam.steers {
            if jam.playing { jams.control("pause") }
            return
        }
        hold()
    }

    func seek(to seconds: Double) {
        guard let jam = jams.state else { return }
        if jam.steers { jams.control("seek", positionMs: Int64(seconds * 1000)) } else { notHost(jam) }
    }

    /// A song in the queue was picked.
    func jump(to index: Int) {
        guard let jam = jams.state else { return }
        guard jam.steers else { return notHost(jam) }
        guard mirrored.indices.contains(index) else { return }
        let qid = mirrored[index]
        if qid == jam.current?.qid { jams.control("seek", positionMs: 0) } else { jams.control("jump", qid: qid) }
    }

    func next() {
        guard let jam = jams.state else { return }
        if jam.steers { jams.control("next", qid: jam.current?.qid) } else { notHost(jam) }
    }

    func previous() {
        guard let jam = jams.state else { return }
        if jam.steers { jams.control("prev") } else { notHost(jam) }
    }

    func add(_ songs: [Song], next: Bool = false) {
        jams.add(songs, next: next)
    }

    func remove(at index: Int) {
        if mirrored.indices.contains(index) { jams.remove(mirrored[index]) }
    }
}
