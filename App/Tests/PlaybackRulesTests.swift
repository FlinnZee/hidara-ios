import XCTest
@testable import hidara

/// JioSaavn plays a song only when its answer is that song, and a song's length is YouTube's own
/// when the file's container says otherwise.
final class PlaybackRulesTests: XCTestCase {
    func testTheSameSongMatches() {
        XCTAssertTrue(SaavnMatch.matches(wantTitle: "Blinding Lights", wantArtists: "The Weeknd", wantMs: 200_000,
                                         title: "Blinding Lights", artists: ["The Weeknd"], seconds: 201))
        XCTAssertTrue(SaavnMatch.matches(wantTitle: "Lift Me Up (From Black Panther: Wakanda Forever)", wantArtists: "Rihanna", wantMs: 196_000,
                                         title: "Lift Me Up (From &quot;Black Panther: Wakanda Forever&quot;)", artists: ["Rihanna"], seconds: 196))
    }

    func testAnotherVersionOrSongDoesNot() {
        XCTAssertFalse(SaavnMatch.matches(wantTitle: "circus (slowed)", wantArtists: "Altare.alt", wantMs: 220_000,
                                          title: "Circus", artists: ["Britney Spears"], seconds: 192))
        XCTAssertFalse(SaavnMatch.matches(wantTitle: "Blinding Lights", wantArtists: "The Weeknd", wantMs: 200_000,
                                          title: "Blinding Lights (Remix)", artists: ["The Weeknd"], seconds: 201))
        XCTAssertFalse(SaavnMatch.matches(wantTitle: "Love Story", wantArtists: "Taylor Swift", wantMs: 235_000,
                                          title: "Love Story", artists: ["Taylor Swift"], seconds: 320))
    }

    func testTheLengthYouTubeGivesWins() {
        // The file says twice the length (YouTube's audio files sometimes do): the song's own length stays
        XCTAssertEqual(Player.trustedLength(known: 219.5, container: 439.0), 219.5)
        // Close enough: the file's exact length is taken
        XCTAssertEqual(Player.trustedLength(known: 219.5, container: 219.8), 219.8)
        // Nothing known: the file's
        XCTAssertEqual(Player.trustedLength(known: 0, container: 180), 180)
    }
}
