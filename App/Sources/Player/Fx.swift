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
    /// When the audio thread last moved it (system uptime), so the dial can tell a paused song from a playing one.
    nonisolated(unsafe) static var movedAt: TimeInterval = 0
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

/// 8D: the song carried round the listener's head, built on a spherical head (Brown and Duda's
/// model) so it is heard outside the head rather than as a pan.
///
/// - What's in the middle of the mix (the voice, the drums) is one source that moves. Each ear
///   hears it once, late by the real travel time round a head and through a head-shadow filter.
///   One source and not one for each channel: two would reach each ear a moment apart, and that
///   is a comb filter that swishes as the song turns.
/// - What's at the sides of the mix stays as wide as it was mixed.
/// - Sound behind is a little darker than sound in front; height moves a pinna notch.
/// - Bass under 120 Hz can stay in the middle, so the beat keeps its weight.
/// - A small fixed room of early echoes stays still while the song moves.
final class Orbit8D {
    private static let block = 32
    private static let crossoverHz = 120.0
    fileprivate static let head = 0.0875
    fileprivate static let sound = 343.0
    /// How loud the still room is at the most.
    private static let roomMax = 0.42
    private static let earlyL: [(Double, Double)] = [(7.1, 0.42), (11.9, 0.33), (17.3, 0.27), (23.8, 0.21), (31.1, 0.15)]
    private static let earlyR: [(Double, Double)] = [(8.4, 0.40), (13.6, 0.31), (19.7, 0.25), (26.2, 0.19), (33.5, 0.14)]

    /// Head shadow strength at an angle from an ear: 2 facing it, about 0.3 on the far side.
    static func alpha(_ angle: Double) -> Double {
        let minimum = 0.1, at = 5 * Double.pi / 6
        return (1 + minimum / 2) + (1 - minimum / 2) * cos(angle / at * .pi)
    }

    /// Seconds the sound takes to reach an ear at an angle from it, going round the head.
    static func travel(_ angle: Double) -> Double {
        angle < .pi / 2 ? head / sound * (1 - cos(angle)) : head / sound * (1 + angle - .pi / 2)
    }

    var amount = 0.0, rpm = 6.0, pendulum = false, height = 0.0, anchorBass = true, reverse = false, room = 0.5

    private let rate: Double
    private var phase = 0.0, mixNow = 0.0, heightNow = 0.0, roomNow = 0.0, anchorNow = 1.0
    private var dx = 0.0, dy = 0.0, dz = 1.0
    private let lowL1 = Biquad(), lowL2 = Biquad(), highL1 = Biquad(), highL2 = Biquad()
    private let lowR1 = Biquad(), lowR2 = Biquad(), highR1 = Biquad(), highR2 = Biquad()
    private let source: Source

    /// Everything that doesn't go through the head waits as long as the moving part takes to
    /// reach an ear from straight ahead, so the parts line up and a still song comes back whole.
    private let wait: Int
    private let held: UnsafeMutablePointer<Double>
    private var heldAt = 0
    private var heldL = 0.0, heldR = 0.0, heldSide = 0.0, heldKeep = 0.0

    private let earlyBuf: UnsafeMutablePointer<Double>
    private let earlySize: Int
    private var earlyAt = 0
    private let tapsL: [(Int, Double)]
    private let tapsR: [(Int, Double)]
    private var earlyToneL = 0.0, earlyToneR = 0.0
    private let earlyCoef: Double

    private var blockAt = 0
    private let blockSmooth: Double
    private let sampleSmooth: Double

    /// Once it has turned, the song keeps going through the wait, so switching 8D off never skips.
    private(set) var busy = false

    init(rate: Double) {
        self.rate = rate
        for f in [lowL1, lowL2, lowR1, lowR2] { f.lowpass(rate, Self.crossoverHz) }
        for f in [highL1, highL2, highR1, highR2] { f.highpass(rate, Self.crossoverHz) }
        source = Source(rate: rate)
        wait = Int((Double(Source.base) + Self.head / Self.sound * rate).rounded())
        held = .allocate(capacity: wait * 4)
        held.initialize(repeating: 0, count: wait * 4)
        earlySize = Int(rate * 0.04) + 2
        earlyBuf = .allocate(capacity: earlySize)
        earlyBuf.initialize(repeating: 0, count: earlySize)
        tapsL = Self.earlyL.map { (Int($0.0 * rate / 1000), $0.1) }
        tapsR = Self.earlyR.map { (Int($0.0 * rate / 1000), $0.1) }
        earlyCoef = exp(-2 * .pi * 4500 / rate)
        blockSmooth = 1 - exp(-Double(Self.block) / (0.06 * rate))
        sampleSmooth = 1 - exp(-1 / (0.05 * rate))
    }

    deinit {
        held.deallocate()
        earlyBuf.deallocate()
    }

    func set(_ s: FxSettings) {
        amount = Double(s.orbit); rpm = Double(s.orbitRpm); pendulum = s.orbitPath == 1
        height = Double(s.orbitHeight); anchorBass = s.orbitBass; reverse = s.orbitReverse; room = Double(s.orbitRoom)
    }

    /// Puts this moment's still parts into the wait and takes out the ones whose turn it is.
    @inline(__always) private func hold(_ l: Double, _ r: Double, _ side: Double, _ keep: Double) {
        let i = heldAt * 4
        heldL = held[i]; heldR = held[i + 1]; heldSide = held[i + 2]; heldKeep = held[i + 3]
        held[i] = l; held[i + 1] = r; held[i + 2] = side; held[i + 3] = keep
        heldAt += 1
        if heldAt == wait { heldAt = 0 }
    }

    @inline(__always) func process(_ l: inout Double, _ r: inout Double) {
        busy = true
        let inL = l, inR = r
        if amount <= 0 && mixNow < 1e-4 {
            // Switched off: the song as it was, still in step with where it was a moment ago
            mixNow = 0
            hold(inL, inR, 0, 0)
            l = heldL
            r = heldR
            source.process(0)
            return
        }
        if blockAt == 0 { control() }
        blockAt = (blockAt + 1) % Self.block
        mixNow += (amount - mixNow) * sampleSmooth
        roomNow += (room - roomNow) * sampleSmooth
        anchorNow += ((anchorBass ? 1 : 0) - anchorNow) * sampleSmooth

        // Bass in the middle: split each side at 120 Hz (Linkwitz-Riley, which adds back flat)
        let lowLeft = lowL2.process(lowL1.process(inL)), highLeft = highL2.process(highL1.process(inL))
        let lowRight = lowR2.process(lowR1.process(inR)), highRight = highR2.process(highR1.process(inR))
        let sendL = highLeft + lowLeft * (1 - anchorNow)
        let sendR = highRight + lowRight * (1 - anchorNow)
        // The middle of the mix moves; the sides stay where they were mixed
        let mid = (sendL + sendR) * 0.5
        let side = (sendL - sendR) * 0.5
        source.process(mid)

        // The still room: a few side-wall echoes of what's moving, slightly duller, each ear its own
        earlyBuf[earlyAt] = mid
        var echoL = 0.0, echoR = 0.0
        for (d, g) in tapsL { echoL += earlyBuf[(earlyAt - d + earlySize) % earlySize] * g }
        for (d, g) in tapsR { echoR += earlyBuf[(earlyAt - d + earlySize) % earlySize] * g }
        earlyAt += 1
        if earlyAt == earlySize { earlyAt = 0 }
        earlyToneL = echoL * (1 - earlyCoef) + earlyToneL * earlyCoef
        earlyToneR = echoR * (1 - earlyCoef) + earlyToneR * earlyCoef
        let roomGain = roomNow * Self.roomMax
        let roomTrim = 1 + roomNow * 0.12

        // With bass in the middle the song as it was goes through the same split and back
        // together, so halfway amounts don't cancel round 120 Hz
        let dryL = inL * (1 - anchorNow) + (lowLeft + highLeft) * anchorNow
        let dryR = inR * (1 - anchorNow) + (lowRight + highRight) * anchorNow
        hold(dryL, dryR, side, (lowLeft + lowRight) * 0.5 * anchorNow)

        let wetL = (source.outL + earlyToneL * roomGain) / roomTrim + heldSide + heldKeep
        let wetR = (source.outR + earlyToneR * roomGain) / roomTrim - heldSide + heldKeep
        // Equal power between the song as it was and the song going round
        let w = sin(mixNow * .pi / 2), d = cos(mixNow * .pi / 2)
        l = heldL * d + wetL * w
        r = heldR * d + wetR * w
    }

    /// Moves the song on, every few samples.
    private func control() {
        let step = 2 * .pi * rpm / 60 * Double(Self.block) / rate
        phase += reverse ? -step : step
        if phase > 2 * .pi { phase -= 2 * .pi }
        if phase < 0 { phase += 2 * .pi }
        heightNow += (height - heightNow) * blockSmooth
        let azimuth = pendulum ? .pi / 2 * sin(phase) : phase
        let elevation = heightNow * (.pi / 4) * sin(2 * phase)
        // Smooth the direction itself, so switching path or direction glides instead of jumping
        dx += (sin(azimuth) * cos(elevation) - dx) * blockSmooth
        dy += (sin(elevation) - dy) * blockSmooth
        dz += (cos(azimuth) * cos(elevation) - dz) * blockSmooth
        let norm = max(sqrt(dx * dx + dy * dy + dz * dz), 1e-6)
        dx /= norm; dy /= norm; dz /= norm
        let az = atan2(dx, dz), el = asin(min(max(dy, -1), 1))
        FxShared.azimuth = Float(az)
        FxShared.elevation = Float(el)
        FxShared.movedAt = ProcessInfo.processInfo.systemUptime
        source.aim(az, el)
    }

    /// The moving source and what each ear hears of it.
    private final class Source {
        static let taps = 16
        static let phases = 256
        /// Whole samples the read sits behind the newest one, so the sinc has what it needs each side.
        static let base = taps / 2

        /// `phases + 1` sets of taps, each a sinc centred the fraction on, Kaiser windowed, summing to one.
        /// A straight line between two samples would dull the highs by an amount that changes with
        /// the fraction, so the treble would flutter as the delay slides.
        static let sinc: UnsafeMutablePointer<Double> = {
            let table = UnsafeMutablePointer<Double>.allocate(capacity: (phases + 1) * taps)
            let beta = 7.0
            func bessel(_ x: Double) -> Double {
                var sum = 1.0, term = 1.0, n = 1.0
                while term > 1e-12 * sum {
                    term *= (x / (2 * n)) * (x / (2 * n))
                    sum += term
                    n += 1
                }
                return sum
            }
            let half = Double(taps) / 2
            for p in 0...phases {
                let frac = Double(p) / Double(phases)
                var total = 0.0
                for k in 0..<taps {
                    // Tap k sits at whole - taps/2 + 1 + k; the point wanted is whole + frac
                    let t = Double(k - taps / 2 + 1) - frac
                    let u = t / half
                    let window = abs(u) >= 1 ? 0 : bessel(beta * sqrt(1 - u * u)) / bessel(beta)
                    let s = abs(t) < 1e-9 ? 1 : sin(.pi * t) / (.pi * t)
                    table[p * taps + k] = s * window
                    total += s * window
                }
                for k in 0..<taps { table[p * taps + k] /= total }
            }
            return table
        }()

        private let size: Int
        private let mask: Int
        private let buf: UnsafeMutablePointer<Double>
        private var at = 0
        private let shadowL: Shadow, shadowR: Shadow
        private let notch = Biquad()
        private var rear = 0.0, rearTarget = 0.0, rearLow = 0.0
        private let rearCoef: Double
        private var delayL: Double, delayR: Double, delayLTarget: Double, delayRTarget: Double
        /// Glides over about 10 ms whatever the sample rate.
        private let glide: Double
        private let rate: Double
        var outL = 0.0, outR = 0.0

        init(rate: Double) {
            self.rate = rate
            // Long enough for the longest way round the head at any sample rate, a power of two
            let need = Int(0.0008 * rate) + 2 * Self.taps + Self.base
            var power = 1
            while power <= need { power <<= 1 }
            size = power
            mask = power - 1
            buf = .allocate(capacity: power)
            buf.initialize(repeating: 0, count: power)
            shadowL = Shadow(rate: rate)
            shadowR = Shadow(rate: rate)
            rearCoef = exp(-2 * .pi * 3000 / rate)
            let ahead = Orbit8D.head / Orbit8D.sound * rate
            delayL = ahead; delayR = ahead; delayLTarget = ahead; delayRTarget = ahead
            glide = 1 - exp(-1 / (0.010 * rate))
        }

        deinit { buf.deallocate() }

        func aim(_ azimuth: Double, _ elevation: Double) {
            let x = sin(azimuth) * cos(elevation), z = cos(azimuth) * cos(elevation)
            // Angle from each ear's axis to the source
            let toRight = acos(min(max(x, -1), 1)), toLeft = acos(min(max(-x, -1), 1))
            shadowR.aim(Orbit8D.alpha(toRight))
            shadowL.aim(Orbit8D.alpha(toLeft))
            delayRTarget = Orbit8D.travel(toRight) * rate
            delayLTarget = Orbit8D.travel(toLeft) * rate
            rearTarget = max(-z, 0) * 0.45
            // Pinna: a notch that climbs with the source, from about 5.5 kHz below to 10 kHz above
            let up = min(max(elevation / (.pi / 2), -1), 1)
            notch.peaking(rate, 7500 + up * 2500, -4 * (0.4 + 0.6 * abs(up)), q: 2)
        }

        @inline(__always) func process(_ x: Double) {
            // Behind is darker: take some of the highs off as it goes round the back
            rear += (rearTarget - rear) * glide
            rearLow = x * (1 - rearCoef) + rearLow * rearCoef
            buf[at] = notch.process(x - (x - rearLow) * rear)
            delayL += (delayLTarget - delayL) * glide
            delayR += (delayRTarget - delayR) * glide
            outL = shadowL.process(read(delayL))
            outR = shadowR.process(read(delayR))
            at = (at + 1) & mask
        }

        /// The sound `delay` samples ago (plus `base`), between samples by a windowed sinc.
        @inline(__always) private func read(_ delay: Double) -> Double {
            let pos = Double(at - Self.base + size) - delay
            let whole = Int(pos)
            let f = (pos - Double(whole)) * Double(Self.phases)
            let phase = Int(f)
            let blend = f - Double(phase)
            let a = phase * Self.taps, b = a + Self.taps
            let table = Self.sinc
            var i = (whole - Self.taps / 2 + 1) & mask
            var sum = 0.0
            for k in 0..<Self.taps {
                let c = table[a + k]
                sum += buf[i] * (c + (table[b + k] - c) * blend)
                i = (i + 1) & mask
            }
            return sum
        }
    }

    /// Brown and Duda's head shadow: one pole fixed at the head's own frequency, one zero that
    /// moves with the angle. Near ear gets up to +6 dB of highs, the far side is dulled.
    private final class Shadow {
        private let k: Double
        private let glide: Double
        private let beta = 2 * Orbit8D.sound / Orbit8D.head
        private var alpha = 1.0, alphaTarget = 1.0, x1 = 0.0, y1 = 0.0
        init(rate: Double) {
            k = 2 * rate
            glide = 1 - exp(-1 / (0.010 * rate))
        }
        func aim(_ a: Double) { alphaTarget = a }
        @inline(__always) func process(_ x: Double) -> Double {
            alpha += (alphaTarget - alpha) * glide
            let norm = beta + k
            let b0 = (beta + alpha * k) / norm, b1 = (beta - alpha * k) / norm, a1 = (beta - k) / norm
            let y = b0 * x + b1 * x1 - a1 * y1
            x1 = x
            y1 = y
            return y
        }
    }
}

/// Keeps the sound under full scale after the effects have had their say. An equalizer boost,
/// a bass shelf or the near ear of 8D can lift a loud song past the top, and a sample past the
/// top is simply cut off there, which is heard as crackle.
///
/// It looks 5 ms ahead: the gain starts coming down before a peak arrives and is exactly low
/// enough when it does, then recovers slowly. All channels are turned down together, so the
/// picture between the ears doesn't move. A song that never reaches the top passes unchanged,
/// only 5 ms later.
final class Limiter {
    /// 0.3 dB under full scale.
    static let ceiling = 0.966

    private let look: Int
    private let channels: Int
    private let delay: UnsafeMutablePointer<Double>
    private var at = 0

    // The lowest gain asked for in the last `look` samples: a queue that only ever rises from its front
    private let queueSize: Int
    private let queueGain: UnsafeMutablePointer<Double>
    private let queueTime: UnsafeMutablePointer<Int>
    private var front = 0, count = 0, time = 0

    // That gain, let back up slowly, then averaged over the same stretch so it arrives as a ramp
    private var released = 1.0
    private let release: Double
    private let ramp: UnsafeMutablePointer<Double>
    private var rampSum: Double

    init(rate: Double, channels: Int) {
        look = max(Int(rate * 0.005), 8)
        self.channels = channels
        delay = .allocate(capacity: look * channels)
        delay.initialize(repeating: 0, count: look * channels)
        queueSize = look + 1
        queueGain = .allocate(capacity: queueSize)
        queueGain.initialize(repeating: 1, count: queueSize)
        queueTime = .allocate(capacity: queueSize)
        queueTime.initialize(repeating: 0, count: queueSize)
        release = 1 - exp(-1 / (0.15 * rate))
        ramp = .allocate(capacity: look)
        ramp.initialize(repeating: 1, count: look)
        rampSum = Double(look)
    }

    deinit {
        delay.deallocate()
        queueGain.deallocate()
        queueTime.deallocate()
        ramp.deallocate()
    }

    /// The frame that went in `look - 1` samples ago comes out in place, turned down if it has
    /// to be to stay under `ceiling`.
    @inline(__always) func process(_ frame: UnsafeMutablePointer<Double>, ceiling: Double) {
        var peak = 0.0
        for ch in 0..<channels { peak = max(peak, abs(frame[ch])) }
        let wanted = peak > ceiling ? ceiling / peak : 1

        while count > 0 && queueGain[(front + count - 1) % queueSize] >= wanted { count -= 1 }
        let back = (front + count) % queueSize
        queueGain[back] = wanted
        queueTime[back] = time
        count += 1
        if queueTime[front] <= time - look {
            front = (front + 1) % queueSize
            count -= 1
        }
        time += 1
        let lowest = queueGain[front]

        released = min(lowest, released + (1 - released) * release)
        // The last of the way back is taken in one step too small to hear, so it does arrive
        if released > 0.9999 { released = min(lowest, 1) }
        rampSum += released - ramp[at]
        ramp[at] = released
        let gain = min(rampSum / Double(look), 1)

        // The slot about to be written holds the frame from `look` samples back; the one wanted
        // is a sample newer, so write first and read the next slot round
        let write = at * channels
        for ch in 0..<channels { delay[write + ch] = frame[ch] }
        at += 1
        if at == look { at = 0 }
        let read = at * channels
        for ch in 0..<channels { frame[ch] = delay[read + ch] * gain }
    }
}

/// The whole chain: EQ, bass shelf, drive, reverb, 8D, then a limiter that looks ahead, so a
/// boost never runs a loud song into full scale.
final class FxChain {
    private var rate = 44_100.0
    private var channels = 2
    private var eq: [[Biquad]] = []
    private var bass: [Biquad] = []
    private var reverb: [Reverb] = []
    private var orbit: Orbit8D?
    private var limiter: Limiter?
    /// Once an effect has been on, the song stays in the limiter's 5 ms of looking ahead until
    /// the next song, so switching effects off never skips.
    private var limiting = false
    private var frame = UnsafeMutablePointer<Double>.allocate(capacity: 8)
    private var room = UnsafeMutablePointer<Double>.allocate(capacity: 8)
    private var applied = FxSettings.flat
    private var dirty = true

    deinit {
        frame.deallocate()
        room.deallocate()
    }

    func configure(rate: Double, channels: Int) {
        self.rate = rate
        self.channels = min(channels, 8)
        eq = (0..<self.channels).map { _ in FxSettings.bands.map { _ in Biquad() } }
        bass = (0..<self.channels).map { _ in Biquad() }
        reverb = (0..<self.channels).map { Reverb(rate: rate, spread: $0 * 23) }
        orbit = self.channels == 2 ? Orbit8D(rate: rate) : nil
        limiter = Limiter(rate: rate, channels: self.channels)
        limiting = false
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
        guard !eq.isEmpty, data.count >= channels, let limiter else { return }
        if let latest = FxShared.settings.withLockIfAvailable({ $0 }), latest != applied || dirty { retune(latest) }
        let s = applied
        let turning = orbit != nil && (s.orbit > 0 || (orbit?.busy ?? false))
        let passThrough = s.isFlat
        if !passThrough || turning { limiting = true }
        if !limiting { return }
        let ceiling = passThrough && s.orbit == 0 ? 1.0 : Limiter.ceiling
        let eqOn = s.eq.contains { $0 != 0 }
        let wet = Double(s.reverb) * 0.9, dry = 1 - Double(s.reverb) * 0.35
        let driveGain = 1 + Double(s.drive) * 8
        let driveNorm = s.drive > 0 ? 1 / tanh(driveGain) : 1
        let frame = frame, room = room
        for n in 0..<frames {
            for ch in 0..<channels {
                var x = Double(data[ch][n])
                if eqOn { for f in eq[ch] { x = f.process(x) } }
                if s.bass != 0 { x = bass[ch].process(x) }
                if s.drive > 0 { x = tanh(x * driveGain) * driveNorm }
                room[ch] = s.reverb > 0 ? reverb[ch].process(x) * wet : 0
                frame[ch] = s.reverb > 0 ? x * dry : x
            }
            if turning, let orbit {
                var l = frame[0], r = frame[1]
                orbit.process(&l, &r)
                frame[0] = l
                frame[1] = r
            }
            for ch in 0..<channels { frame[ch] += room[ch] }
            limiter.process(frame, ceiling: ceiling)
            for ch in 0..<channels { data[ch][n] = Float(frame[ch]) }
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
