import XCTest
@testable import hidara

/// The sums every phone in a Jam does the same way as the server, so the room is heard together.
@MainActor
final class JamClockTests: XCTestCase {
    private func room(_ playing: Bool, _ pos: Int64, at: Int64, skew: Int64 = 0) -> JamState {
        JamState(id: "7K2Q9F", title: "Jam", access: "friends", hostId: "h", mine: false, members: [], queue: [], index: 0,
                 playing: playing, pos: pos, at: at, done: false, skew: skew, lines: [], startedAt: 0, connected: true)
    }

    private func move(room: Int64, here: Int64, roomPlaying: Bool = true, done: Bool = false, herePaused: Bool = false,
                      ready: Bool = true, duration: Int64 = 200_000, sinceSeek: Int64 = 10_000, lead: Int64 = 0) -> JamClock.Move {
        JamClock.syncMove(room: room, roomPlaying: roomPlaying, done: done, here: here, herePaused: herePaused, ready: ready,
                          durationMs: duration, sinceSeek: sinceSeek, lead: lead)
    }

    private func song(_ n: Int, _ ms: Int64?) -> JamItem {
        JamItem(qid: "q\(n)", song: Song(id: "s\(n)", title: "Song \(n)", durationMs: ms), byId: "h", byName: "Hana")
    }

    /// A room playing song 1 from its start at server time `at`, with these songs queued.
    private func queued(_ lengths: Int64?..., at: Int64 = 10_000, playing: Bool = true) -> JamState {
        var r = room(playing, 0, at: at)
        r.queue = lengths.enumerated().map { song($0.offset + 1, $0.element) }
        return r
    }

    func testTheServersClockIsUsedNotThisPhones() {
        // This phone's clock is 2 s behind the server's
        XCTAssertEqual(JamClock.roomPosition(room(true, 10_000, at: 1_000, skew: 2_000), 4_000), 15_000)
    }

    func testASongAboutToStartIsBelowZero() {
        XCTAssertEqual(JamClock.roomPosition(room(true, 0, at: 8_000), 6_000), -2_000)
    }

    func testInStepNothingHappens() {
        XCTAssertEqual(move(room: 30_000, here: 30_200), .none)
    }

    func testOutOfStepJumpsToTheRoomPlusTheLead() {
        XCTAssertEqual(move(room: 30_000, here: 24_000, lead: 300), .seek(30_300))
    }

    func testAJumpIsGivenTimeToLandBeforeAnother() {
        XCTAssertEqual(move(room: 30_000, here: 24_000, sinceSeek: 1_000), .none)
    }

    func testAPausedRoomPausesThePlayerAndLinesItUp() {
        XCTAssertEqual(move(room: 30_000, here: 30_000, roomPlaying: false), .pause)
        XCTAssertEqual(move(room: 30_000, here: 12_000, roomPlaying: false, herePaused: true), .seek(30_000))
        XCTAssertEqual(move(room: 30_000, here: 30_100, roomPlaying: false, herePaused: true), .none)
    }

    func testAPausedPlayerStartsWhenTheRoomPlays() {
        XCTAssertEqual(move(room: 30_000, here: 30_100, herePaused: true), .play)
        XCTAssertEqual(move(room: 42_000, here: 30_000, herePaused: true), .seek(42_000))
    }

    func testEveryoneWaitsAtTheStartOfASongThatBeginsInAMoment() {
        XCTAssertEqual(move(room: -1_500, here: 0), .pause)
        XCTAssertEqual(move(room: -1_500, here: 9_000, herePaused: true), .seek(0))
        XCTAssertEqual(move(room: -1_500, here: 0, herePaused: true), .none)
    }

    func testASongStillLoadingIsLeftAlone() {
        XCTAssertEqual(move(room: 30_000, here: 0, ready: false), .none)
    }

    func testARoomThatsDoneStopsThePlayer() {
        XCTAssertEqual(move(room: 200_000, here: 199_000, done: true), .pause)
        XCTAssertEqual(move(room: 200_000, here: 199_000, done: true, herePaused: true), .none)
    }

    func testASongThatEndedHereIsntStartedAgainForTheRoomsLastMoment() {
        XCTAssertEqual(move(room: 199_200, here: 200_000, herePaused: true), .none)
    }

    func testTheLeadIsLearnedFromHowFarBehindAJumpLanded() {
        XCTAssertEqual(JamClock.nextLead(0, behind: 500), 400)
        XCTAssertEqual(JamClock.nextLead(1_400, behind: 900), 1_500)
        XCTAssertEqual(JamClock.nextLead(100, behind: -600), 0)
        // A stall says nothing about how long a jump takes
        XCTAssertEqual(JamClock.nextLead(300, behind: 6_000), 300)
    }

    func testACodeIsReadHoweverItsTyped() {
        XCTAssertEqual(JamClock.code("7K2Q9F"), "JAM-7K2Q9F")
        XCTAssertEqual(JamClock.idOf("JAM-7K2Q9F"), "7K2Q9F")
        XCTAssertEqual(JamClock.idOf(" jam 7k2 q9f "), "7K2Q9F")
        XCTAssertEqual(JamClock.idOf("7k2q9f"), "7K2Q9F")
        XCTAssertNil(JamClock.idOf("JAM-7K2Q9"))
        // No 0, O, 1 or I in a code: they read alike
        XCTAssertNil(JamClock.idOf("JAM-0K2Q9F"))
        XCTAssertNil(JamClock.idOf("https://example.com/x"))
    }

    func testOnlySongsEveryoneCanStreamGoInAJam() {
        XCTAssertTrue(JamClock.streamable(Song(id: "dQw4w9WgXcQ", title: "A")))
        XCTAssertFalse(JamClock.streamable(Song(id: LocalMusic.prefix + "12", title: "A")))
        XCTAssertFalse(JamClock.streamable(Song(id: "short", title: "A")))
    }

    // The room keeps its own time

    func testTheNextSongBeginsThreeSecondsBeforeThisOneEndsWithNobodySayingSo() {
        let jam = queued(180_000, 200_000)
        let due: Int64 = 10_000 + 180_000 - JamClock.fadeMs
        XCTAssertEqual(JamClock.nextMoveAt(jam), due)
        XCTAssertEqual(JamClock.rolled(jam, due - 1).index, 0)
        let moved = JamClock.rolled(jam, due)
        XCTAssertEqual(moved.index, 1)
        XCTAssertTrue(moved.playing)
        XCTAssertEqual(JamClock.roomPosition(moved, due + 4_000), 4_000)
    }

    func testAPhoneThatSleptCatchesUpThroughEverySongThatWasDue() {
        let jam = queued(180_000, 180_000, 180_000)
        let slot: Int64 = 180_000 - JamClock.fadeMs
        let moved = JamClock.rolled(jam, 10_000 + 2 * slot + 10_000)
        XCTAssertEqual(moved.index, 2)
        XCTAssertEqual(JamClock.roomPosition(moved, 10_000 + 2 * slot + 10_000), 10_000)
    }

    func testTheLastSongPlaysToItsEndAndThenTheRoomFallsQuiet() {
        let jam = queued(180_000)
        XCTAssertEqual(JamClock.nextMoveAt(jam), 10_000 + 180_000)
        XCTAssertFalse(JamClock.rolled(jam, 10_000 + 179_999).done)
        let over = JamClock.rolled(jam, 10_000 + 180_000)
        XCTAssertTrue(over.done)
        XCTAssertFalse(over.playing)
    }

    func testAPausedRoomOrASongOfUnknownLengthWaits() {
        XCTAssertEqual(JamClock.nextMoveAt(queued(180_000, 180_000, playing: false)), 0)
        XCTAssertEqual(JamClock.nextMoveAt(queued(nil, 180_000)), 0)
        XCTAssertEqual(JamClock.rolled(queued(nil, 180_000), 9_999_999).index, 0)
    }

    func testAShortSongIsntCrossedOver() {
        XCTAssertEqual(JamClock.fadeOf(20_000), 0)
        XCTAssertEqual(JamClock.nextMoveAt(queued(20_000, 180_000)), 10_000 + 20_000)
    }

    func testThePhoneStaysWithAPlayingRoomEvenBetweenSongs() {
        let jam = queued(180_000, 180_000)
        // Right on the boundary, when the player itself rests for a moment
        let between = JamClock.rolled(jam, 10_000 + 180_000 - JamClock.fadeMs)
        XCTAssertTrue(JamClock.keepAwake(between, held: false))
        // A song that starts in a moment
        var soon = between
        soon.at = 999_999_999
        XCTAssertTrue(JamClock.keepAwake(soon, held: false))
        XCTAssertFalse(JamClock.keepAwake(between, held: true))
        var paused = between
        paused.playing = false
        XCTAssertFalse(JamClock.keepAwake(paused, held: false))
        XCTAssertFalse(JamClock.keepAwake(JamClock.rolled(jam, 999_999_999), held: false))
        XCTAssertFalse(JamClock.keepAwake(nil, held: false))
    }
}
