import Foundation
import Observation

/// What the person chose in Settings, kept in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()
    @ObservationIgnored private let d = UserDefaults.standard

    var fx: FxSettings {
        didSet {
            save(fx, "fx")
            // Adjusting an effect while they're off means wanting to hear it
            if !fxOn && fx != oldValue && fx != .flat { fxOn = true }
            pushFx()
        }
    }
    /// Sound effects on at all (the chip in Now Playing switches this, the settings stay).
    var fxOn: Bool {
        didSet {
            d.set(fxOn, forKey: "fxOn")
            pushFx()
        }
    }
    /// In a Jam everyone hears the song the same way: effects, speed and crossfade rest until it's left.
    var resting = false {
        didSet { pushFx() }
    }
    /// Download liked songs on their own (Wi-Fi only).
    var downloadLiked: Bool { didSet { d.set(downloadLiked, forKey: "downloadLiked") } }
    /// Allow downloads over mobile data.
    var downloadOnCellular: Bool { didSet { d.set(downloadOnCellular, forKey: "downloadOnCellular") } }
    /// Fade between songs, seconds (0 = off).
    var crossfade: Double { didSet { d.set(crossfade, forKey: "crossfade") } }
    /// Lyrics: show a translation under each line.
    var lyricsTranslate: Bool { didSet { d.set(lyricsTranslate, forKey: "lyricsTranslate") } }
    var lyricsLanguage: String { didSet { d.set(lyricsLanguage, forKey: "lyricsLanguage") } }
    /// Lyrics: show other scripts in Latin letters too.
    var lyricsRomanise: Bool { didSet { d.set(lyricsRomanise, forKey: "lyricsRomanise") } }
    /// Where lyrics come from: "auto" or one source's key.
    var lyricsSource: String { didSet { d.set(lyricsSource, forKey: "lyricsSource") } }
    /// Accent colour index (0 = Ember).
    var accent: Int { didSet { d.set(accent, forKey: "accent") } }
    /// Stream quality: "high" tries JioSaavn's 320 kbps first, "normal" YouTube's AAC, "low" the smallest.
    var quality: String { didSet { d.set(quality, forKey: "quality") } }
    /// The welcome was shown.
    var welcomed: Bool { didSet { d.set(welcomed, forKey: "welcomed") } }
    /// Tell friends what's playing.
    var sharePresence: Bool { didSet { d.set(sharePresence, forKey: "sharePresence") } }

    init() {
        let stored = (d.data(forKey: "fx")).flatMap { try? JSONDecoder().decode(FxSettings.self, from: $0) } ?? .flat
        fx = stored
        fxOn = d.object(forKey: "fxOn") as? Bool ?? true
        downloadLiked = d.bool(forKey: "downloadLiked")
        downloadOnCellular = d.bool(forKey: "downloadOnCellular")
        crossfade = d.double(forKey: "crossfade")
        lyricsTranslate = d.bool(forKey: "lyricsTranslate")
        lyricsLanguage = d.string(forKey: "lyricsLanguage") ?? (Locale.current.language.languageCode?.identifier ?? "en")
        lyricsRomanise = d.bool(forKey: "lyricsRomanise")
        lyricsSource = d.string(forKey: "lyricsSource") ?? "auto"
        accent = d.integer(forKey: "accent")
        sharePresence = d.object(forKey: "sharePresence") as? Bool ?? true
        quality = d.string(forKey: "quality") ?? "normal"
        welcomed = d.bool(forKey: "welcomed")
        let effective = fxOn ? stored : .flat
        FxShared.settings.withLock { $0 = effective }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    /// The effects as they sound right now.
    private func pushFx() {
        let value = fxOn && !resting ? fx : FxSettings.flat
        FxShared.settings.withLock { $0 = value }
    }

    /// The rate AVPlayer should run at, and whether pitch follows it (a record) or stays (tempo).
    var playbackRate: Float { fxOn && !resting ? fx.rate * fx.speed : 1 }
    var pitchFollows: Bool { fxOn && !resting && fx.rate != 1 }
}
