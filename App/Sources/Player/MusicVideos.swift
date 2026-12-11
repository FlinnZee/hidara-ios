import AVFoundation
import Network
import SwiftUI

/// Music videos, as on hidara for PC: a song's official video in Now Playing, in step with it. While
/// one shows, the player plays the video itself (picture and sound together), so they always match
/// (a video often has an intro the song doesn't). The video is the song's counterpart in YouTube
/// Music's queue; a song that is itself a video is its own.
@MainActor
@Observable
final class MusicVideos {
    static let shared = MusicVideos()

    /// The Video button: on unless turned off.
    var on: Bool { didSet { UserDefaults.standard.set(on, forKey: "videos.on") } }
    /// Music videos at all: "off", "wifi" (only on Wi-Fi) or "always".
    var setting: String { didSet { UserDefaults.standard.set(setting, forKey: "videos.setting") } }

    @ObservationIgnored private var ids: [String: String] = [:]
    @ObservationIgnored private var none: Set<String> = []
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var expensive = true

    init() {
        on = UserDefaults.standard.object(forKey: "videos.on") as? Bool ?? true
        setting = UserDefaults.standard.string(forKey: "videos.setting") ?? "wifi"
        monitor.pathUpdateHandler = { [weak self] path in
            let costly = path.isExpensive || path.isConstrained
            Task { @MainActor in self?.expensive = costly }
        }
        monitor.start(queue: DispatchQueue(label: "hidara.videos.net"))
    }

    /// Whether a video may play now: the setting, and Wi-Fi when it asks for Wi-Fi.
    var allowed: Bool { on && (setting == "always" || (setting == "wifi" && !expensive)) }

    /// The video's id for a song: its counterpart when it's a song, itself when it's a video; nil when none.
    func videoId(for songId: String) async -> String? {
        if let known = ids[songId] { return known }
        if none.contains(songId) { return nil }
        let found = await Self.lookUp(songId)
        if let found { ids[songId] = found } else { none.insert(songId) }
        return found
    }

    /// The video failed or kept stopping to load: the song plays on its own until the app restarts.
    func giveUp(on songId: String) {
        ids[songId] = nil
        none.insert(songId)
    }

    private static func lookUp(_ songId: String) async -> String? {
        guard let page = try? await YouTubeMusic.shared.api.next(videoId: songId) else { return nil }
        let items = page.at("contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer", "watchNextTabbedResultsRenderer",
                            "tabs", 0, "tabRenderer", "content", "musicQueueRenderer", "content", "playlistPanelRenderer", "contents").arr
        for item in items {
            let wrapper = item.at("playlistPanelVideoWrapperRenderer")
            var primary = wrapper.at("primaryRenderer", "playlistPanelVideoRenderer")
            if !primary.exists { primary = item.at("playlistPanelVideoRenderer") }
            guard primary.at("videoId").str == songId else { continue }
            let kind = primary.at("navigationEndpoint", "watchEndpoint", "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType").str
            if let kind, kind != "MUSIC_VIDEO_TYPE_ATV" { return songId }
            return wrapper.at("counterpart", 0, "counterpartRenderer", "playlistPanelVideoRenderer", "videoId").str
        }
        return nil
    }
}

/// The player's picture, while it plays a music video. Let go of in the background, so the sound
/// carries on with the screen off (iOS pauses a player still showing its picture).
struct VideoLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        weak var player: AVPlayer?
        private var watchers: [NSObjectProtocol] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            let center = NotificationCenter.default
            watchers = [
                center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.playerLayer.player = nil }
                },
                center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.playerLayer.player = self?.player }
                },
            ]
        }

        required init?(coder: NSCoder) { fatalError() }

        deinit { watchers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.player = player
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        view.player = player
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    static func dismantleUIView(_ view: LayerView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}
