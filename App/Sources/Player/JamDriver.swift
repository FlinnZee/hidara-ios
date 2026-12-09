import Foundation

/// The player follows the Jam. While this phone is in one, the player's queue is the room's
/// and a few times a second the song here is held to the room's clock: a jump when it has
/// drifted further than can't be heard. The room's host steers; here that means the buttons
/// (in hidara, on the lock screen, on a headset) go to the room instead of the player.
///
/// Anyone can stop the sound on their own phone: a pause here, a call coming in. The room
/// plays on, and pressing play joins back in where it is by then.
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

    private static let tickMs = 250
    /// A song loads for about this long, so it's asked for that much further on.
    private static let loadAhead: Int64 = 700
    private static let startLead: Int64 = 150
    /// Past a song's length by this much, the room is told it's over whatever this phone is doing.
    private static let endSlack: Int64 = 2_000
    private static let noteEvery: Int64 = 4_000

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
        guard active, let jam = jams.state else { return }
        guard let item = jam.current else {
            if player.isPlaying { player.pauseHere() }
            return
        }
        let now = nowMs()
        let room = JamClock.roomPosition(jam, now)
        guard let at = mirrored.firstIndex(of: item.qid), at < player.queue.count else { return }
        // The room moved to another song
        if player.index != at { cue(jam, at: at) }
        let known = Int64(player.duration * 1000)
        let duration = known > 0 ? known : item.song.durationMs ?? 0
        // The host's phone stalled or is paused on its own: by the room's clock the song is over, so the room moves on
        if jam.mine, jam.playing, !jam.done, duration > 0, room > duration + Self.endSlack { reportEnd(jam) }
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

    private func reportEnd(_ jam: JamState) {
        guard let qid = jam.current?.qid, reportedEnd != qid else { return }
        reportedEnd = qid
        jams.control("next", qid: qid, ended: true)
    }

    // MARK: What the player says

    /// The song ran out on this phone.
    func songEnded() {
        if active, let jam = jams.state, jam.mine { reportEnd(jam) }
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
        } else if jam.mine {
            jams.control("play")
        } else {
            notHost(jam)
        }
    }

    func pause() {
        guard let jam = jams.state else { return }
        if jam.mine {
            if jam.playing { jams.control("pause") }
            return
        }
        guard player.isPlaying else { return }
        held = true
        player.pauseHere()
        jams.notice("Paused on this phone. The Jam plays on; press play to join back in.")
    }

    func seek(to seconds: Double) {
        guard let jam = jams.state else { return }
        if jam.mine { jams.control("seek", positionMs: Int64(seconds * 1000)) } else { notHost(jam) }
    }

    /// A song in the queue was picked.
    func jump(to index: Int) {
        guard let jam = jams.state else { return }
        guard jam.mine else { return notHost(jam) }
        guard mirrored.indices.contains(index) else { return }
        let qid = mirrored[index]
        if qid == jam.current?.qid { jams.control("seek", positionMs: 0) } else { jams.control("jump", qid: qid) }
    }

    func next() {
        guard let jam = jams.state else { return }
        if jam.mine { jams.control("next", qid: jam.current?.qid) } else { notHost(jam) }
    }

    func previous() {
        guard let jam = jams.state else { return }
        if jam.mine { jams.control("prev") } else { notHost(jam) }
    }

    func add(_ songs: [Song], next: Bool = false) {
        jams.add(songs, next: next)
    }

    func remove(at index: Int) {
        if mirrored.indices.contains(index) { jams.remove(mirrored[index]) }
    }
}
