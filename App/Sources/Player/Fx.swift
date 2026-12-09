import AVFoundation
import Foundation
import MediaToolbox
import os

/// The effect settings, the same fields, ranges and presets as the desktop and Android apps.
struct FxSettings: Codable, Equatable {
    /// Ten band gains in dB, -12...12 (31 Hz to 16 kHz).
    var eq: [Float] = Array(repeating: 0, count: 10)
    /// Slowed or sped up, pitch following like a record: 0.5...1.5.
    var rate: Float = 1
    /// Tempo with the pitch kept: 0.5...2.
    var speed: Float = 1
    /// 0...1
    var reverb: Float = 0
    /// Bass shelf in dB, 0...15.
    var bass: Float = 0
    /// Soft distortion, 0...1.
    var drive: Float = 0
    /// 8D: how much of the song goes round the head, 0...1.
    var orbit: Float = 0
    /// 8D: turns a minute, 2...15.
    var orbitRpm: Float = 6
    /// 8D: 0 round the head, 1 ear to ear through the front.
    var orbitPath: Int = 0
    /// 8D: how far it rises and dips, 0...1.
    var orbitHeight: Float = 0
    /// 8D: bass under 120 Hz stays in the middle.
    var orbitBass: Bool = true
    /// 8D: turns the other way.
    var orbitReverse: Bool = false
    /// 8D: the still room it moves in, 0...1.
    var orbitRoom: Float = 0.5

    static let flat = FxSettings()

    var isFlat: Bool { eq.allSatisfy { $0 == 0 } && reverb == 0 && bass == 0 && drive == 0 && orbit == 0 }
    var isDefault: Bool { isFlat && rate == 1 && speed == 1 }

    static let bands = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
}

enum FxPreset: String, CaseIterable, Identifiable {
    case flat = "Flat", bass = "Bass boost", slowed = "Slowed + reverb", nightcore = "Nightcore", vocals = "Vocals"
    case electronic = "Electronic", rock = "Rock", lofi = "Lo-fi", hall = "Concert hall", eightD = "8D"

    var id: String { rawValue }

    var settings: FxSettings {
        var s = FxSettings()
        switch self {
        case .flat: break
        case .bass: s.eq = [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]; s.bass = 4
        case .slowed: s.rate = 0.85; s.reverb = 0.45; s.eq = [2, 2, 1, 0, 0, 0, -1, -2, -3, -4]
        case .nightcore: s.rate = 1.25; s.eq = [1, 1, 0, 0, 0, 0, 1, 2, 2, 1]
        case .vocals: s.eq = [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1]
        case .electronic: s.eq = [5, 4, 1, 0, -2, 1, 0, 1, 4, 5]
        case .rock: s.eq = [4, 3, 2, 0, -1, -1, 0, 2, 3, 4]
        case .lofi: s.rate = 0.95; s.drive = 0.12; s.eq = [2, 2, 1, 0, -1, -2, -4, -6, -8, -10]
        case .hall: s.reverb = 0.7; s.eq = [1, 1, 0, 0, 0, 0, 0, 1, 1, 0]
        case .eightD: s.orbit = 1; s.orbitHeight = 0.3; s.reverb = 0.14; s.eq = [1, 0, 0, 0, 0, 0, 0, 0, 1, 1]
        }
        return s
    }
}

/// Settings shared with the audio thread, and where the 8D sound is (for the dial).
enum FxShared {
    static let settings = OSAllocatedUnfairLock(initialState: FxSettings.flat)
    /// Radians, 0 straight ahead, positive to the right.
    nonisolated(unsafe) static var azimuth: Float = 0
    nonisolated(unsafe) static var elevation: Float = 0
}

// MARK: - DSP

/// One RBJ cookbook biquad, state kept per channel.
final class Biquad {
    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0, z1 = 0.0, z2 = 0.0

    @inline(__always) func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    private func set(_ nb0: Double, _ nb1: Double, _ nb2: Double, _ na0: Double, _ na1: Double, _ na2: Double) {
        b0 = nb0 / na0; b1 = nb1 / na0; b2 = nb2 / na0; a1 = na1 / na0; a2 = na2 / na0
    }

    func peaking(_ rate: Double, _ hz: Double, _ db: Double, q: Double) {
        let a = pow(10, db / 40)
        let w = 2 * .pi * min(hz, rate * 0.45) / rate
        let alpha = sin(w) / (2 * q)
        set(1 + alpha * a, -2 * cos(w), 1 - alpha * a, 1 + alpha / a, -2 * cos(w), 1 - alpha / a)
    }

    func shelf(_ rate: Double, _ hz: Double, _ db: Double, low: Bool) {
        let a = pow(10, db / 40)
        let w = 2 * .pi * min(hz, rate * 0.45) / rate
        let cw = cos(w)
        let alpha = sin(w) / 2 * sqrt(2.0)
        let s = 2 * sqrt(a) * alpha
        if low {
            set(a * ((a + 1) - (a - 1) * cw + s), 2 * a * ((a - 1) - (a + 1) * cw), a * ((a + 1) - (a - 1) * cw - s),
                (a + 1) + (a - 1) * cw + s, -2 * ((a - 1) + (a + 1) * cw), (a + 1) + (a - 1) * cw - s)
        } else {
            set(a * ((a + 1) + (a - 1) * cw + s), -2 * a * ((a - 1) + (a + 1) * cw), a * ((a + 1) + (a - 1) * cw - s),
                (a + 1) - (a - 1) * cw + s, 2 * ((a - 1) - (a + 1) * cw), (a + 1) - (a - 1) * cw - s)
        }
    }

    func lowpass(_ rate: Double, _ hz: Double) {
        let w = 2 * .pi * hz / rate, alpha = sin(w) / (2 * 0.7071067811865476), c = cos(w)
        set((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + alpha, -2 * c, 1 - alpha)
    }

    func highpass(_ rate: Double, _ hz: Double) {
        let w = 2 * .pi * hz / rate, alpha = sin(w) / (2 * 0.7071067811865476), c = cos(w)
        set((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
    }
}

/// A small room (Freeverb's layout: eight damped combs into four all-passes).
final class Reverb {
    private final class Comb {
        var buffer: [Double]
        var index = 0
        var store = 0.0
        var feedback = 0.84
        var damp = 0.2
        init(_ size: Int) { buffer = Array(repeating: 0, count: max(size, 1)) }
        @inline(__always) func process(_ x: Double) -> Double {
            let out = buffer[index]
            store = out * (1 - damp) + store * damp
            buffer[index] = x + store * feedback
            index += 1
            if index == buffer.count { index = 0 }
            return out
        }
    }

    private final class AllPass {
        var buffer: [Double]
        var index = 0
        init(_ size: Int) { buffer = Array(repeating: 0, count: max(size, 1)) }
        @inline(__always) func process(_ x: Double) -> Double {
            let delayed = buffer[index]
            buffer[index] = x + delayed * 0.5
            index += 1
            if index == buffer.count { index = 0 }
            return -x + delayed
        }
    }

    private let combs: [Comb]
    private let allPasses: [AllPass]

    init(rate: Double, spread: Int) {
        let scale = rate / 44_100
        combs = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617].map { Comb(Int(Double($0 + spread) * scale)) }
        allPasses = [556, 441, 341, 225].map { AllPass(Int(Double($0 + spread) * scale)) }
    }

    /// Bigger amounts give a longer, darker tail.
    func room(_ amount: Float) {
        let feedback = 0.7 + 0.28 * Double(amount), damp = 0.2 + 0.3 * Double(amount)
        for c in combs { c.feedback = feedback; c.damp = damp }
    }

    @inline(__always) func process(_ x: Double) -> Double {
        let input = x * 0.015
        var out = 0.0
        for c in combs { out += c.process(input) }
        for p in allPasses { out = p.process(out) }
        return out
    }
}

/// 8D: the song carried round the listener's head on a spherical head model (Brown and Duda),
/// ported from Android's Orbit8D.kt: two sources a third of a turn apart, interaural delay and
/// head shadow per ear, darker behind, a pinna notch that follows height, bass kept in the
/// middle, and a still room of early echoes so it sounds outside the head.
final class Orbit8D {
    private static let block = 32
    private static let crossoverHz = 120.0
    private static let spread = Double.pi / 6
    private static let head = 0.0875
    private static let sound = 343.0
    private static let trim = 0.96
    private static let earlyL: [(Double, Double)] = [(7.1, 0.42), (11.9, 0.33), (17.3, 0.27), (23.8, 0.21), (31.1, 0.15)]
    private static let earlyR: [(Double, Double)] = [(8.4, 0.40), (13.6, 0.31), (19.7, 0.25), (26.2, 0.19), (33.5, 0.14)]

    static func alpha(_ angle: Double) -> Double {
        let minimum = 0.1, at = 5 * Double.pi / 6
        return (1 + minimum / 2) + (1 - minimum / 2) * cos(angle / at * .pi)
    }

    static func travel(_ angle: Double) -> Double {
        angle < .pi / 2 ? head / sound * (1 - cos(angle)) : head / sound * (1 + angle - .pi / 2)
    }

    var amount = 0.0, rpm = 6.0, pendulum = false, height = 0.0, anchorBass = true, reverse = false, room = 0.5

    private let rate: Double
    private var phase = 0.0, mixNow = 0.0, heightNow = 0.0, roomNow = 0.0, anchorNow = 1.0
    private var dx = 0.0, dy = 0.0, dz = 1.0
    private let lowL1 = Biquad(), lowL2 = Biquad(), highL1 = Biquad(), highL2 = Biquad()
    private let lowR1 = Biquad(), lowR2 = Biquad(), highR1 = Biquad(), highR2 = Biquad()
    private let sources: [Source]
    private var earlyBuf: [Double]
    private var earlyAt = 0
    private let tapsL: [(Int, Double)]
    private let tapsR: [(Int, Double)]
    private var earlyToneL = 0.0, earlyToneR = 0.0
    private let earlyCoef: Double
    private var blockAt = 0
    private let blockSmooth: Double
    private let sampleSmooth: Double

    var busy: Bool { mixNow > 1e-4 }

    init(rate: Double) {
        self.rate = rate
        for f in [lowL1, lowL2, lowR1, lowR2] { f.lowpass(rate, Self.crossoverHz) }
        for f in [highL1, highL2, highR1, highR2] { f.highpass(rate, Self.crossoverHz) }
        sources = [Source(rate: rate), Source(rate: rate)]
        earlyBuf = Array(repeating: 0, count: Int(rate * 0.04) + 2)
        tapsL = Self.earlyL.map { (Int($0.0 * rate / 1000), $0.1) }
        tapsR = Self.earlyR.map { (Int($0.0 * rate / 1000), $0.1) }
        earlyCoef = exp(-2 * .pi * 4500 / rate)
        blockSmooth = 1 - exp(-Double(Self.block) / (0.06 * rate))
        sampleSmooth = 1 - exp(-1 / (0.05 * rate))
    }

    func set(_ s: FxSettings) {
        amount = Double(s.orbit); rpm = Double(s.orbitRpm); pendulum = s.orbitPath == 1
        height = Double(s.orbitHeight); anchorBass = s.orbitBass; reverse = s.orbitReverse; room = Double(s.orbitRoom)
    }

    @inline(__always) func process(_ l: inout Double, _ r: inout Double) {
        if blockAt == 0 { control() }
        blockAt = (blockAt + 1) % Self.block
        mixNow += (amount - mixNow) * sampleSmooth
        roomNow += (room - roomNow) * sampleSmooth
        anchorNow += ((anchorBass ? 1 : 0) - anchorNow) * sampleSmooth

        let inL = l, inR = r
        let lowLeft = lowL2.process(lowL1.process(inL)), highLeft = highL2.process(highL1.process(inL))
        let lowRight = lowR2.process(lowR1.process(inR)), highRight = highR2.process(highR1.process(inR))
        let sendL = highLeft + lowLeft * (1 - anchorNow)
        let sendR = highRight + lowRight * (1 - anchorNow)
        let keep = (lowLeft + lowRight) * 0.5 * anchorNow

        sources[0].process(sendL)
        sources[1].process(sendR)
        let earL = sources[0].outL + sources[1].outL
        let earR = sources[0].outR + sources[1].outR

        let n = earlyBuf.count
        earlyBuf[earlyAt] = (sendL + sendR) * 0.5
        var echoL = 0.0, echoR = 0.0
        for (d, g) in tapsL { echoL += earlyBuf[(earlyAt - d + n) % n] * g }
        for (d, g) in tapsR { echoR += earlyBuf[(earlyAt - d + n) % n] * g }
        earlyAt = (earlyAt + 1) % n
        earlyToneL = echoL * (1 - earlyCoef) + earlyToneL * earlyCoef
        earlyToneR = echoR * (1 - earlyCoef) + earlyToneR * earlyCoef
        let roomGain = roomNow * 0.55

        let wetL = (earL * Self.trim + earlyToneL * roomGain) / (1 + roomNow * 0.18) + keep
        let wetR = (earR * Self.trim + earlyToneR * roomGain) / (1 + roomNow * 0.18) + keep
        let w = sin(mixNow * .pi / 2), d = cos(mixNow * .pi / 2)
        let dryL = inL * (1 - anchorNow) + (lowLeft + highLeft) * anchorNow
        let dryR = inR * (1 - anchorNow) + (lowRight + highRight) * anchorNow
        l = dryL * d + wetL * w
        r = dryR * d + wetR * w
    }

    private func control() {
        let step = 2 * .pi * rpm / 60 * Double(Self.block) / rate
        phase += reverse ? -step : step
        if phase > 2 * .pi { phase -= 2 * .pi }
        if phase < 0 { phase += 2 * .pi }
        heightNow += (height - heightNow) * blockSmooth
        let azimuth = pendulum ? .pi / 2 * sin(phase) : phase
        let elevation = heightNow * (.pi / 4) * sin(2 * phase)
        dx += (sin(azimuth) * cos(elevation) - dx) * blockSmooth
        dy += (sin(elevation) - dy) * blockSmooth
        dz += (cos(azimuth) * cos(elevation) - dz) * blockSmooth
        let norm = max(sqrt(dx * dx + dy * dy + dz * dz), 1e-6)
        dx /= norm; dy /= norm; dz /= norm
        let az = atan2(dx, dz), el = asin(min(max(dy, -1), 1))
        FxShared.azimuth = Float(az)
        FxShared.elevation = Float(el)
        sources[0].aim(az - Self.spread, el)
        sources[1].aim(az + Self.spread, el)
    }

    private final class Source {
        private var buf = [Double](repeating: 0, count: 64)
        private var at = 0
        private let shadowL: Shadow, shadowR: Shadow
        private let notch = Biquad()
        private var rear = 0.0, rearTarget = 0.0, rearLow = 0.0
        private let rearCoef: Double
        private var delayL = 0.0, delayR = 0.0, delayLTarget = 0.0, delayRTarget = 0.0
        private let rate: Double
        var outL = 0.0, outR = 0.0

        init(rate: Double) {
            self.rate = rate
            shadowL = Shadow(rate: rate)
            shadowR = Shadow(rate: rate)
            rearCoef = exp(-2 * .pi * 3000 / rate)
        }

        func aim(_ azimuth: Double, _ elevation: Double) {
            let x = sin(azimuth) * cos(elevation), z = cos(azimuth) * cos(elevation)
            let toRight = acos(min(max(x, -1), 1)), toLeft = acos(min(max(-x, -1), 1))
            shadowR.aim(Orbit8D.alpha(toRight))
            shadowL.aim(Orbit8D.alpha(toLeft))
            delayRTarget = Orbit8D.travel(toRight) * rate
            delayLTarget = Orbit8D.travel(toLeft) * rate
            rearTarget = max(-z, 0) * 0.45
            let up = min(max(elevation / (.pi / 2), -1), 1)
            notch.peaking(rate, 7500 + up * 2500, -4 * (0.4 + 0.6 * abs(up)), q: 2)
        }

        @inline(__always) func process(_ x: Double) {
            rear += (rearTarget - rear) * 0.002
            rearLow = x * (1 - rearCoef) + rearLow * rearCoef
            let s = notch.process(x - (x - rearLow) * rear)
            buf[at] = s
            delayL += (delayLTarget - delayL) * 0.002
            delayR += (delayRTarget - delayR) * 0.002
            outL = shadowL.process(read(delayL))
            outR = shadowR.process(read(delayR))
            at = (at + 1) % buf.count
        }

        @inline(__always) private func read(_ delay: Double) -> Double {
            var pos = Double(at) - delay
            while pos < 0 { pos += Double(buf.count) }
            let i = Int(pos), f = pos - Double(i)
            let a = buf[i % buf.count], b = buf[(i + 1) % buf.count]
            return a + (b - a) * f
        }
    }

    /// Brown and Duda's head shadow: one fixed pole, one zero that moves with the angle.
    private final class Shadow {
        private let k: Double
        private let beta = 2 * Orbit8D.sound / Orbit8D.head
        private var alpha = 1.0, alphaTarget = 1.0, x1 = 0.0, y1 = 0.0
        init(rate: Double) { k = 2 * rate }
        func aim(_ a: Double) { alphaTarget = a }
        @inline(__always) func process(_ x: Double) -> Double {
            alpha += (alphaTarget - alpha) * 0.002
            let norm = beta + k
            let b0 = (beta + alpha * k) / norm, b1 = (beta - alpha * k) / norm, a1 = (beta - k) / norm
            let y = b0 * x + b1 * x1 - a1 * y1
            x1 = x
            y1 = y
            return y
        }
    }
}

/// The whole chain (Android's FxProcessor): EQ, bass shelf, drive, reverb, then 8D.
final class FxChain {
    private var rate = 44_100.0
    private var channels = 2
    private var eq: [[Biquad]] = []
    private var bass: [Biquad] = []
    private var reverb: [Reverb] = []
    private var orbit: Orbit8D?
    private var applied = FxSettings.flat
    private var dirty = true

    func configure(rate: Double, channels: Int) {
        self.rate = rate
        self.channels = channels
        eq = (0..<channels).map { _ in FxSettings.bands.map { _ in Biquad() } }
        bass = (0..<channels).map { _ in Biquad() }
        reverb = (0..<channels).map { Reverb(rate: rate, spread: $0 * 23) }
        orbit = channels == 2 ? Orbit8D(rate: rate) : nil
        dirty = true
    }

    private func retune(_ s: FxSettings) {
        applied = s
        for ch in 0..<channels {
            for (i, hz) in FxSettings.bands.enumerated() {
                let gain = Double(i < s.eq.count ? s.eq[i] : 0)
                if i == 0 { eq[ch][i].shelf(rate, Double(hz), gain, low: true) }
                else if i == FxSettings.bands.count - 1 { eq[ch][i].shelf(rate, Double(hz), gain, low: false) }
                else { eq[ch][i].peaking(rate, Double(hz), gain, q: 1.1) }
            }
            bass[ch].shelf(rate, 90, Double(s.bass), low: true)
            reverb[ch].room(s.reverb)
        }
        orbit?.set(s)
        dirty = false
    }

    /// Processes non-interleaved float channels in place.
    func process(_ data: [UnsafeMutablePointer<Float>], frames: Int) {
        guard !eq.isEmpty, data.count >= channels else { return }
        if let latest = FxShared.settings.withLockIfAvailable({ $0 }), latest != applied || dirty { retune(latest) }
        let s = applied
        let turning = orbit != nil && (s.orbit > 0 || (orbit?.busy ?? false))
        if s.isFlat && !turning { return }
        let eqOn = s.eq.contains { $0 != 0 }
        let wet = Double(s.reverb) * 0.9, dry = 1 - Double(s.reverb) * 0.35
        let driveGain = 1 + Double(s.drive) * 8
        let driveNorm = s.drive > 0 ? 1 / tanh(driveGain) : 1
        var frame = [Double](repeating: 0, count: channels)
        var room = [Double](repeating: 0, count: channels)
        for n in 0..<frames {
            for ch in 0..<channels {
                var x = Double(data[ch][n])
                if eqOn { for f in eq[ch] { x = f.process(x) } }
                if s.bass != 0 { x = bass[ch].process(x) }
                if s.drive > 0 { x = tanh(x * driveGain) * driveNorm }
                room[ch] = s.reverb > 0 ? reverb[ch].process(x) * wet : 0
                frame[ch] = s.reverb > 0 ? x * dry : x
            }
            if turning, let orbit, channels == 2 {
                var l = frame[0], r = frame[1]
                orbit.process(&l, &r)
                frame[0] = l
                frame[1] = r
            }
            for ch in 0..<channels { data[ch][n] = Float(min(max(frame[ch] + room[ch], -1), 1)) }
        }
    }
}

// MARK: - The tap on AVPlayer

/// Runs FxChain inside AVPlayer through an MTAudioProcessingTap on the item's audio mix.
final class FxTap {
    let chain = FxChain()
    private var interleaved = false
    private var channels = 2
    private var scratch: [[Float]] = []

    fileprivate func prepare(_ format: AudioStreamBasicDescription) {
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        channels = Int(format.mChannelsPerFrame)
        guard isFloat, format.mBitsPerChannel == 32 else { channels = 0; trace("fx tap: unsupported format"); return }
        chain.configure(rate: format.mSampleRate, channels: channels)
        trace("fx tap ready: \(Int(format.mSampleRate)) Hz, \(channels) ch\(interleaved ? ", interleaved" : "")")
    }

    fileprivate func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard channels > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        if !interleaved {
            let pointers = buffers.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
            chain.process(pointers, frames: frames)
            return
        }
        // Interleaved: split, process, put back
        guard let raw = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        if scratch.count != channels || (scratch.first?.count ?? 0) < frames {
            scratch = (0..<channels).map { _ in [Float](repeating: 0, count: max(frames, 4096)) }
        }
        for ch in 0..<channels { for n in 0..<frames { scratch[ch][n] = raw[n * channels + ch] } }
        var pointers: [UnsafeMutablePointer<Float>] = []
        for ch in 0..<channels { scratch[ch].withUnsafeMutableBufferPointer { pointers.append($0.baseAddress!) } }
        chain.process(pointers, frames: frames)
        for ch in 0..<channels { for n in 0..<frames { raw[n * channels + ch] = scratch[ch][n] } }
    }

    /// An audio mix that runs the effects on the item's audio track.
    static func mix(for track: AVAssetTrack) -> AVAudioMix? {
        let tapContext = FxTap()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(tapContext).toOpaque()),
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<FxTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<FxTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut)
                guard status == noErr else { return }
                Unmanaged<FxTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(bufferList, frames: Int(framesOut.pointee))
            }
        )
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else { return nil }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}
