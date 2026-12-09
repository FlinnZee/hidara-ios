import Foundation
import Observation
import UIKit

/// Carry on where another device left off. While signed in, this phone tells the account what it's
/// playing (on a new song, on pause, and every 30 seconds while playing); when the app comes to the
/// front it asks what the account's latest device played, and offers to continue that when it was
/// another device in the last 12 hours.
@MainActor
@Observable
final class Handoff {
    static let shared = Handoff()

    struct Offer: Equatable {
        var deviceName: String
        var kind: String
        var song: Song
        var positionMs: Int64
        var at: Int64
    }

    private(set) var offer: Offer?
    @ObservationIgnored let deviceId: String
    @ObservationIgnored private var pending: JSONObject?
    @ObservationIgnored private var pushing: Task<Void, Never>?
    @ObservationIgnored private var lastPush = Date.distantPast

    init() {
        if let id = UserDefaults.standard.string(forKey: "handoff.device") {
            deviceId = id
        } else {
            deviceId = UUID().uuidString.lowercased()
            UserDefaults.standard.set(deviceId, forKey: "handoff.device")
        }
    }

    private var deviceName: String { String(UIDevice.current.name.prefix(60)) }

    /// Tell the account what's playing here. Cheap to call often: sends are spaced out and the latest wins.
    func push(_ song: Song, positionMs: Int64, playing: Bool) {
        guard Cloud.shared.signedIn, !song.id.hasPrefix(LocalMusic.prefix) else { return }
        pending = [
            // The account server knows "android" and "desktop"; an iPhone is a phone
            "device": ["id": deviceId, "name": deviceName, "kind": "android"] as JSONObject,
            "song": ["id": song.id, "data": Cloud.shared.songData(song)] as JSONObject,
            "positionMs": NSNumber(value: max(positionMs, 0)),
            "playing": playing,
            "at": NSNumber(value: nowMs()),
        ]
        offer = nil
        guard pushing == nil else { return }
        pushing = Task {
            let wait = 8 - Date().timeIntervalSince(lastPush)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            defer { pushing = nil }
            guard let body = pending, let token = Cloud.shared.token else { return }
            pending = nil
            lastPush = Date()
            _ = try? await CloudAPI.call("PUT", "/v1/handoff", token: token, body: body)
        }
    }

    /// Ask the account what was playing elsewhere.
    func check(playingHere: Bool) {
        guard Cloud.shared.signedIn, let token = Cloud.shared.token else { offer = nil; return }
        Task {
            guard let answer = try? await CloudAPI.call("GET", "/v1/handoff", token: token) else { return }
            offer = parse(answer.at("handoff"), playingHere: playingHere)
        }
    }

    func dismiss() {
        if let offer { UserDefaults.standard.set(Int(offer.at), forKey: "handoff.dismissed") }
        offer = nil
    }

    func accept() {
        guard let offer else { return }
        Player.shared.play([offer.song], radio: true)
        let seconds = Double(offer.positionMs) / 1000
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if Player.shared.current?.id == offer.song.id { Player.shared.seek(to: seconds) }
        }
        self.offer = nil
    }

    private func parse(_ remote: JSON, playingHere: Bool) -> Offer? {
        guard remote.exists, !playingHere else { return nil }
        let device = remote.at("device")
        guard device.at("id").str != deviceId, let at = remote.at("at").int64 else { return nil }
        guard nowMs() - at < 12 * 3_600_000, at > Int64(UserDefaults.standard.integer(forKey: "handoff.dismissed")) else { return nil }
        guard let song = Cloud.shared.songFrom(remote.at("song")) else { return nil }
        return Offer(deviceName: device.at("name").str?.nilIfBlank ?? "your other device", kind: device.at("kind").str ?? "",
                     song: song, positionMs: remote.at("positionMs").int64 ?? 0, at: at)
    }
}
