import SwiftUI

/// Opens a screen from a launch argument, so CI can take a screenshot of it:
/// `xcrun simctl launch booted com.nimaa.hidara -screen nowplaying`.
@MainActor
enum DemoRoute {
    static let query = "Blinding Lights The Weeknd"

    static func demoSong() async -> Song? {
        guard let page = try? await YouTubeMusic.shared.search(query, filter: .songs) else { return nil }
        return page.shelves.flatMap(\.items).compactMap(\.song).first ?? page.top?.song
    }

    static func run(_ router: Router) {
        guard let screen = UserDefaults.standard.string(forKey: "screen") else { return }
        trace("demo route \(screen)")
        Task {
            switch screen {
            case "search":
                router.tab = .search
                try? await Task.sleep(for: .milliseconds(600))
                router.pendingSearch = "Daft Punk"
            case "library":
                router.tab = .library
            case "explore":
                router.tab = .explore
            case "teaser":
                router.tab = .friends
            case "ranks":
                Samples.start()
                router.tab = .ranks
            case "friends", "chat", "channel", "announce", "community", "person", "jam", "jamhost", "jams", "milestone":
                Samples.start(celebrate: screen == "milestone")
                router.tab = .friends
                try? await Task.sleep(for: .seconds(2))
                switch screen {
                case "chat": router.friends = [.chat("dm:u-maya:u-me", "Maya")]
                case "channel": router.friends = [.chat("ch:general", "#general")]
                case "announce": router.friends = [.chat("ch:announcements", "#announcements")]
                case "community": router.friends = [.community]
                case "person": router.friends = [.person("u-maya")]
                case "jams": router.friends = [.jams]
                case "jam", "jamhost":
                    Samples.startJam(host: screen == "jamhost")
                    router.friends = [.jam]
                default: break
                }
            case "spotify":
                router.tab = .library
            case "settings":
                router.tab = .library
                router.library = [.settings]
            case "liked":
                router.tab = .library
                router.library = [.liked]
            case "album":
                guard let page = try? await YouTubeMusic.shared.search("Random Access Memories", filter: .albums) else { return }
                let items = (page.top.map { [$0] } ?? []) + page.shelves.flatMap(\.items)
                for item in items {
                    if case .album(let a) = item { router.home = [.album(a.id)]; break }
                }
            case "artist":
                guard let page = try? await YouTubeMusic.shared.search("The Weeknd", filter: .artists) else { return }
                let items = (page.top.map { [$0] } ?? []) + page.shelves.flatMap(\.items)
                for item in items {
                    if case .artist(let a) = item { router.home = [.artist(a.id)]; break }
                }
            case "nowplaying", "lyrics", "queue":
                guard let page = try? await YouTubeMusic.shared.search(query, filter: .songs),
                      let song = (page.shelves.flatMap(\.items).compactMap(\.song).first ?? page.top?.song) else { return }
                Player.shared.play([song])
                Library.shared.toggleLike(song)
                router.mode = screen == "lyrics" ? .lyrics : screen == "queue" ? .queue : .cover
                router.nowPlaying = true
                if screen == "lyrics" {
                    // Into the song, so a sung line is lit
                    try? await Task.sleep(for: .seconds(9))
                    Player.shared.seek(to: 82)
                }
            case "sound", "eightd", "soundoff":
                guard let song = await demoSong() else { return }
                if screen == "eightd" { AppSettings.shared.fx = FxPreset.eightD.settings }
                // Effects switched off: the switch must still be there to turn them back on
                if screen == "soundoff" { AppSettings.shared.fxOn = false }
                Player.shared.play([song])
                router.nowPlaying = true
                if screen == "sound" || screen == "soundoff" {
                    try? await Task.sleep(for: .seconds(2))
                    router.soundOpen = true
                }
            case "downloads":
                guard let song = await demoSong() else { return }
                Downloads.shared.download(song)
                router.tab = .library
                router.library = [.downloads]
            case "wrapped":
                router.tab = .library
                router.library = [.wrapped]
            case "mixes":
                await Mixes.shared.rebuild()
                if let mix = Mixes.shared.mixes.first { router.home = [.mix(mix.id)] }
            case "mini":
                guard let page = try? await YouTubeMusic.shared.search("Get Lucky Daft Punk", filter: .songs),
                      let song = page.shelves.flatMap(\.items).compactMap(\.song).first else { return }
                Player.shared.play([song])
            default:
                break
            }
        }
    }
}
