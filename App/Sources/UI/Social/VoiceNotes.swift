import AVFoundation
import Observation
import SwiftUI

/// Voice messages stop here, as the server allows.
let voiceMaxMs = 60_000

/// Records a voice message: AAC at 64 kbps, mono, 44.1 kHz in an .m4a. Clear speech at about
/// 480 KB a minute, and every hidara (and the desktop app) plays it.
@MainActor
@Observable
final class VoiceRecorder {
    private(set) var recording = false
    private(set) var elapsedMs = 0
    /// The minute is up: whoever shows the recording sends it.
    @ObservationIgnored var onLimit: () -> Void = {}

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var started = Date()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var musicWasOn = false

    /// Asks for the microphone the first time, then starts. False when it can't record.
    func start() async -> Bool {
        stopQuietly()
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        VoicePlayback.shared.stop()
        // The music waits while the microphone is open, and comes back after
        musicWasOn = Player.shared.isPlaying
        if musicWasOn { Player.shared.pause() }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(nowMs()).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let r = try AVAudioRecorder(url: out, settings: settings)
            guard r.record(forDuration: Double(voiceMaxMs) / 1000 + 2) else { throw CloudError(message: "", status: 0) }
            recorder = r
        } catch {
            try? FileManager.default.removeItem(at: out)
            release()
            return false
        }
        started = Date()
        elapsedMs = 0
        recording = true
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.recording else { return }
                self.elapsedMs = min(Int(Date().timeIntervalSince(self.started) * 1000), voiceMaxMs)
                if self.elapsedMs >= voiceMaxMs { self.onLimit(); return }
            }
        }
        return true
    }

    /// Stops and answers the recording and its length, or nil when it was too short to keep.
    func finish() -> (URL, Int)? {
        guard let r = recorder else { return nil }
        let ms = min(Int(Date().timeIntervalSince(started) * 1000), voiceMaxMs)
        let file = r.url
        stopQuietly()
        guard ms >= 700, FileManager.default.fileExists(atPath: file.path) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return (file, ms)
    }

    func cancel() {
        let file = recorder?.url
        stopQuietly()
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private func stopQuietly() {
        ticker?.cancel()
        ticker = nil
        guard recorder != nil else { return }
        recorder?.stop()
        recorder = nil
        recording = false
        release()
    }

    /// The microphone closes and the music gets its session back.
    private func release() {
        Player.shared.restoreSession()
        if musicWasOn { Player.shared.resume() }
        musicWasOn = false
    }
}

/// One voice message playing at a time, across every chat. It plays over the music, which never stops for it.
@MainActor
@Observable
final class VoicePlayback {
    static let shared = VoicePlayback()

    /// The message playing, and the one being fetched.
    private(set) var playing: String?
    private(set) var loading: String?
    private(set) var progress = 0.0

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    func toggle(id: String, key: String) {
        if playing == id { stop(); return }
        guard loading == nil else { return }
        stop()
        loading = id
        Task {
            let file = await Social.shared.voiceFile(key)
            guard loading == id else { return }
            loading = nil
            guard let file, let p = try? AVAudioPlayer(contentsOf: file), p.play() else {
                Social.shared.say("That voice message can't be played right now.")
                return
            }
            player = p
            playing = id
            progress = 0
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard let self, let p = self.player, self.playing == id else { return }
                    if !p.isPlaying { self.stop(); return }
                    self.progress = p.duration > 0 ? min(max(p.currentTime / p.duration, 0), 1) : 0
                }
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        player?.stop()
        player = nil
        playing = nil
        loading = nil
        progress = 0
    }
}

func voiceClock(_ ms: Int) -> String {
    let s = max(ms, 0) / 1000
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// A voice message inside its bubble: play or pause, how far along, how long.
struct VoiceBubble: View {
    let id: String
    let key: String
    let ms: Int
    let mine: Bool

    var body: some View {
        let playback = VoicePlayback.shared
        let on = playback.playing == id
        let tint: Color = mine ? .white : Theme.accent
        HStack(spacing: 10) {
            Button { playback.toggle(id: id, key: key) } label: {
                ZStack {
                    Circle().fill(mine ? Color.white : Theme.accent)
                    if playback.loading == id {
                        ProgressView().controlSize(.small).tint(mine ? Theme.accent : .white)
                    } else {
                        Image(systemName: on ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(mine ? Theme.accent : .white)
                    }
                }
                .frame(width: 38, height: 38)
            }
            .buttonStyle(PressDip())
            .accessibilityLabel(on ? "Pause voice message" : "Play voice message")
            VStack(spacing: 5) {
                // A simple level line: filled as it plays
                Capsule().fill(tint.opacity(0.3)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule().fill(tint).frame(width: geo.size.width * (on ? playback.progress : 0))
                        }
                    }
                HStack {
                    Text(on ? voiceClock(Int(playback.progress * Double(ms))) : voiceClock(ms))
                        .font(Theme.font(11, .medium)).monospacedDigit().foregroundStyle(mine ? .white.opacity(0.85) : Theme.fg2)
                    Spacer()
                    Image(systemName: "mic.fill").font(.system(size: 11)).foregroundStyle(tint.opacity(0.8))
                }
            }
            .frame(width: 150)
        }
        .padding(.vertical, 2)
    }
}

/// In place of the composer while recording: delete, a red dot and the time, send.
struct RecordingBar: View {
    let elapsedMs: Int
    let onCancel: () -> Void
    let onSend: () -> Void
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                Image(systemName: "trash").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.danger)
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glass(Circle(), interactive: true)
            .accessibilityLabel("Delete recording")
            HStack(spacing: 10) {
                Circle().fill(Theme.danger).frame(width: 10, height: 10).opacity(pulse ? 0.25 : 1)
                    .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                Text(voiceClock(elapsedMs)).font(Theme.font(16, .semibold)).monospacedDigit().foregroundStyle(Theme.fg0)
                Text(elapsedMs >= voiceMaxMs ? "Voice messages stop at one minute." : "/ " + voiceClock(voiceMaxMs))
                    .font(Theme.label).foregroundStyle(Theme.fg2).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).frame(height: 44)
            .glass(Capsule())
            Button(action: onSend) {
                Image(systemName: "paperplane.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(Theme.accent, in: Circle())
            }
            .buttonStyle(PressDip())
            .accessibilityLabel("Send voice message")
        }
        .onAppear { pulse = true }
    }
}
