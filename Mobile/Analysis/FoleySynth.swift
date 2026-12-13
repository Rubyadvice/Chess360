import Foundation

/// How heavy a piece sounds. Drives pitch, decay and the sub-thump.
enum PieceWeight: Int, CaseIterable, Sendable {
    case light, medium, heavy

    /// `ChessPiece.type`: 1 king, 2 queen, 3 bishop, 4 knight, 5 rook, 6 pawn.
    init(pieceType: UInt8) {
        switch pieceType {
        case 6: self = .light
        case 3, 4: self = .medium
        default: self = .heavy
        }
    }
}

/// Every procedural sound. Piece, clack and drop sounds depend on the table theme;
/// the brass mechanisms do not.
enum Foley: Hashable, Sendable {
    case piece(PieceWeight)
    case captureClack
    case velvetDrop
    case jogTick
    case toggle
    case plunger
    case needleTick
    case paperFlutter
    case penScratch
    case stampThump

    var themed: Bool {
        switch self {
        case .piece, .captureClack, .velvetDrop: true
        case .jogTick, .toggle, .plunger, .needleTick, .paperFlutter, .penScratch, .stampThump: false
        }
    }

    /// Every sound that does not depend on the table theme.
    static let mechanisms: [Foley] = [.jogTick, .toggle, .plunger, .needleTick, .paperFlutter, .penScratch, .stampThump]

    /// File name used for studio-recording overrides in `Foley/` (e.g. `piece_heavy.caf`).
    var assetName: String {
        switch self {
        case let .piece(weight): "piece_\(["light", "medium", "heavy"][weight.rawValue])"
        case .captureClack: "capture_clack"
        case .velvetDrop: "velvet_drop"
        case .jogTick: "jog_tick"
        case .toggle: "toggle"
        case .plunger: "plunger"
        case .needleTick: "needle_tick"
        case .paperFlutter: "paper_flutter"
        case .penScratch: "pen_scratch"
        case .stampThump: "stamp_thump"
        }
    }
}

/// How a table theme colours its foley.
struct TableAcoustics: Sendable, Hashable {
    /// 1 = warm, damped wood; 0 = bright and ringing.
    var warmth: Float
    /// Crisp stone click in the 1.8–3.5 kHz band.
    var stoneClick: Float
    /// Delicate glassy overtones at ~4.2 and ~6.7 kHz.
    var glass: Float
    /// Centre of each voice's jittered low-pass, Hz.
    var brightness: Float
}

extension AnalysisMaterialTheme {
    var acoustics: TableAcoustics {
        switch self {
        case .classicStudy: TableAcoustics(warmth: 1, stoneClick: 0, glass: 0, brightness: 7_500)
        case .tournamentClub: TableAcoustics(warmth: 0.75, stoneClick: 0, glass: 0, brightness: 9_500)
        case .neroMarble: TableAcoustics(warmth: 0.1, stoneClick: 1, glass: 1, brightness: 15_000)
        case .ebonySalon: TableAcoustics(warmth: 0.85, stoneClick: 0, glass: 0, brightness: 8_500)
        case .verdeImperial: TableAcoustics(warmth: 0.15, stoneClick: 1, glass: 1, brightness: 14_000)
        case .nordicLoft: TableAcoustics(warmth: 0.9, stoneClick: 0, glass: 0, brightness: 8_000)
        case .cinnabarLacquer: TableAcoustics(warmth: 0.55, stoneClick: 0.2, glass: 0, brightness: 11_000)
        case .tuscanVilla: TableAcoustics(warmth: 0.4, stoneClick: 0.7, glass: 0, brightness: 12_000)
        case .glacier: TableAcoustics(warmth: 0.1, stoneClick: 0.9, glass: 1, brightness: 15_500)
        case .artDeco: TableAcoustics(warmth: 0.6, stoneClick: 0, glass: 0, brightness: 10_500)
        case .kyotoWashi: TableAcoustics(warmth: 0.95, stoneClick: 0, glass: 0, brightness: 7_000)
        case .concreteAtelier: TableAcoustics(warmth: 0.3, stoneClick: 0.8, glass: 0.6, brightness: 12_500)
        case .coastalDriftwood: TableAcoustics(warmth: 0.8, stoneClick: 0, glass: 0, brightness: 9_000)
        case .cherryOrchard: TableAcoustics(warmth: 0.9, stoneClick: 0, glass: 0, brightness: 8_200)
        case .roseQuartz: TableAcoustics(warmth: 0.15, stoneClick: 0.9, glass: 1, brightness: 14_500)
        case .volcanic: TableAcoustics(warmth: 0.2, stoneClick: 1, glass: 0.5, brightness: 13_000)
        case .purpleheartRoyale: TableAcoustics(warmth: 0.75, stoneClick: 0, glass: 0, brightness: 9_500)
        case .desertSandstone: TableAcoustics(warmth: 0.5, stoneClick: 0.6, glass: 0, brightness: 11_000)
        case .lapisGold: TableAcoustics(warmth: 0.1, stoneClick: 1, glass: 1, brightness: 15_000)
        case .autumnHarvest: TableAcoustics(warmth: 0.85, stoneClick: 0, glass: 0, brightness: 8_800)
        case .safariLodge: TableAcoustics(warmth: 0.8, stoneClick: 0, glass: 0, brightness: 8_600)
        case .galleryNoir: TableAcoustics(warmth: 0.1, stoneClick: 1, glass: 0.8, brightness: 16_000)
        case .honeyOnyx: TableAcoustics(warmth: 0.25, stoneClick: 0.9, glass: 0.7, brightness: 13_500)
        }
    }
}

/// Offline modal synthesis: a short noise transient plus a few exponentially damped
/// resonant modes. Runs once per sound at launch, off the main thread.
enum FoleySynth {
    struct Mode {
        var frequency: Float
        /// Seconds for the mode to fall by about 26 dB.
        var decay: Float
        var amplitude: Float
    }

    /// Deterministic noise so the same variant always sounds the same.
    struct Noise {
        private var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(state >> 40) / Float(1 << 23) - 1
        }
        mutating func jitter(_ amount: Float) -> Float { 1 + next() * amount }
    }

    static let variants = 3

    // MARK: Sound designs

    static func piece(_ weight: PieceWeight, acoustics a: TableAcoustics, variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(1000 + weight.rawValue * 10 + variant))
        let (f0, decay, peak): (Float, Float, Float) = switch weight {
        case .light: (520, 0.035, 0.55)
        case .medium: (340, 0.055, 0.70)
        case .heavy: (180, 0.080, 0.85)
        }
        // Warm wood keeps near-harmonic, quickly damped partials; stone spreads and brightens them.
        let ratios: [Float] = [1, 2.21 + (1 - a.warmth) * 0.55, 3.95 + (1 - a.warmth) * 1.45]
        let upper = 1 - 0.55 * a.warmth
        var modes = [
            Mode(frequency: f0, decay: decay, amplitude: 1),
            Mode(frequency: f0 * ratios[1], decay: decay * 0.55, amplitude: 0.42 * upper + 0.12),
            Mode(frequency: f0 * ratios[2], decay: decay * 0.30, amplitude: 0.22 * upper + 0.04),
        ]
        if weight == .heavy {
            // The felt-bottomed sub-thump.
            modes.append(Mode(frequency: 90, decay: decay * 1.1, amplitude: 0.75))
        }
        if a.stoneClick > 0 {
            for (frequency, ms, amplitude) in [(1_800, 8, 0.38), (2_600, 11, 0.30), (3_500, 14, 0.22)] as [(Float, Float, Float)] {
                modes.append(Mode(frequency: frequency, decay: ms / 1000, amplitude: amplitude * a.stoneClick))
            }
        }
        if a.glass > 0 {
            modes.append(Mode(frequency: 4_200, decay: 0.16, amplitude: 0.075 * a.glass))
            modes.append(Mode(frequency: 4_212, decay: 0.15, amplitude: 0.05 * a.glass))
            modes.append(Mode(frequency: 6_700, decay: 0.11, amplitude: 0.05 * a.glass))
        }
        for index in modes.indices {
            modes[index].frequency *= noise.jitter(0.015)
            modes[index].amplitude *= noise.jitter(0.10)
        }
        let longest = modes.map(\.decay).max() ?? decay
        var out = [Float](repeating: 0, count: Int((longest * 4 + 0.02) * sampleRate))
        // Felt-bottomed pieces get a darker, longer transient.
        let transientCutoff: Float = weight == .heavy ? 1_400 : (weight == .medium ? 3_500 : 6_500)
        addTransient(&out, length: weight == .heavy ? 0.006 : 0.003, cutoff: transientCutoff * (1 + a.stoneClick),
                     amplitude: 0.35, sampleRate: sampleRate, noise: &noise)
        addModes(modes, to: &out, sampleRate: sampleRate)
        normalize(&out, peak: peak)
        return out
    }

    static func captureClack(acoustics a: TableAcoustics, variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(2000 + variant))
        let shift = 1 - 0.28 * a.warmth
        var modes = [
            Mode(frequency: 1_250 * shift, decay: 0.012, amplitude: 1),
            Mode(frequency: 2_900 * shift, decay: 0.008, amplitude: 0.6),
            Mode(frequency: 4_600 * shift, decay: 0.005, amplitude: 0.35),
        ]
        if a.glass > 0 {
            modes.append(Mode(frequency: 5_100, decay: 0.09, amplitude: 0.22 * a.glass))
            modes.append(Mode(frequency: 7_300, decay: 0.07, amplitude: 0.14 * a.glass))
        }
        for index in modes.indices { modes[index].frequency *= noise.jitter(0.02) }
        var out = [Float](repeating: 0, count: Int(0.4 * sampleRate))
        addTransient(&out, length: 0.002, cutoff: 9_000, amplitude: 0.5, sampleRate: sampleRate, noise: &noise)
        addModes(modes, to: &out, sampleRate: sampleRate)
        normalize(&out, peak: 0.6)
        return out
    }

    /// A cushioned, low-passed thump into velvet.
    static func velvetDrop(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(3000 + variant))
        var out = [Float](repeating: 0, count: Int(0.25 * sampleRate))
        addTransient(&out, length: 0.025, cutoff: 500, amplitude: 0.5, sampleRate: sampleRate, noise: &noise)
        addModes([Mode(frequency: 110 * noise.jitter(0.05), decay: 0.045, amplitude: 0.6),
                  Mode(frequency: 70 * noise.jitter(0.05), decay: 0.05, amplitude: 0.3)],
                 to: &out, sampleRate: sampleRate, attack: 0.004)
        lowPass(&out, cutoff: 700, sampleRate: sampleRate)
        normalize(&out, peak: 0.5)
        return out
    }

    /// A watch-crown detent: a 3 ms high-passed impulse ringing at ~3.2 and ~5.9 kHz,
    /// gone in ~14 ms.
    static func jogTick(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(4000 + variant))
        var out = [Float](repeating: 0, count: Int(0.04 * sampleRate))
        var impulse = [Float](repeating: 0, count: out.count)
        addTransient(&impulse, length: 0.003 / 4, cutoff: 16_000, amplitude: 0.5, sampleRate: sampleRate, noise: &noise)
        highPass(&impulse, cutoff: 2_000, sampleRate: sampleRate)
        for index in out.indices { out[index] += impulse[index] }
        addModes([Mode(frequency: 3_200 * noise.jitter(0.03), decay: 0.014, amplitude: 1),
                  Mode(frequency: 5_900 * noise.jitter(0.03), decay: 0.010, amplitude: 0.55)],
                 to: &out, sampleRate: sampleRate, attack: 0.0003)
        normalize(&out, peak: 0.35)
        return out
    }

    /// A damped galvanometer needle knocking its end stop: soft and short.
    static func needleTick(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(7000 + variant))
        var out = [Float](repeating: 0, count: Int(0.08 * sampleRate))
        addTransient(&out, length: 0.002, cutoff: 4_000, amplitude: 0.3, sampleRate: sampleRate, noise: &noise)
        addModes([Mode(frequency: 1_850 * noise.jitter(0.04), decay: 0.010, amplitude: 1),
                  Mode(frequency: 960 * noise.jitter(0.04), decay: 0.022, amplitude: 0.6)],
                 to: &out, sampleRate: sampleRate, attack: 0.0008)
        lowPass(&out, cutoff: 5_000, sampleRate: sampleRate)
        normalize(&out, peak: 0.25)
        return out
    }

    /// A clock plunger: a dull brass thunk as it seats, then the latch spring 35 ms later.
    static func plunger(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(8000 + variant))
        var out = [Float](repeating: 0, count: Int(0.16 * sampleRate))
        addTransient(&out, length: 0.004, cutoff: 2_500, amplitude: 0.45, sampleRate: sampleRate, noise: &noise)
        addModes([Mode(frequency: 420 * noise.jitter(0.03), decay: 0.035, amplitude: 1),
                  Mode(frequency: 1_130 * noise.jitter(0.03), decay: 0.02, amplitude: 0.45),
                  Mode(frequency: 160, decay: 0.03, amplitude: 0.5)],
                 to: &out, sampleRate: sampleRate)
        var snap = [Float](repeating: 0, count: Int(0.06 * sampleRate))
        addTransient(&snap, length: 0.0012, cutoff: 9_000, amplitude: 0.4, sampleRate: sampleRate, noise: &noise)
        addModes([Mode(frequency: 3_600 * noise.jitter(0.03), decay: 0.008, amplitude: 0.7),
                  Mode(frequency: 6_100 * noise.jitter(0.03), decay: 0.006, amplitude: 0.35)],
                 to: &snap, sampleRate: sampleRate)
        let start = Int(0.035 * sampleRate)
        for index in snap.indices where start + index < out.count { out[start + index] += snap[index] * 0.5 }
        normalize(&out, peak: 0.5)
        return out
    }

    /// Cotton paper turning: 220 ms of noise through a band-pass swept from ~2.4 kHz to
    /// ~900 Hz, in two humps as the page lifts and settles.
    static func paperFlutter(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(9000 + variant))
        let duration: Float = 0.22 * noise.jitter(0.08)
        let count = Int(duration * sampleRate)
        var out = [Float](repeating: 0, count: count)
        var ic1: Float = 0, ic2: Float = 0
        let first = 0.28 + noise.next() * 0.04
        let second = 0.72 + noise.next() * 0.04
        for index in 0..<count {
            let t = Float(index) / Float(count)
            let cutoff = 2_400 * pow(900 / 2_400, t)
            let g = tan(Float.pi * cutoff / sampleRate)
            let k: Float = 1 / 2.2   // Q 2.2: narrow enough that the downward sweep reads
            let a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2
            let v3 = noise.next() - ic2
            let v1 = a1 * ic1 + a2 * v3
            let v2 = ic2 + a2 * ic1 + a3 * v3
            ic1 = 2 * v1 - ic1
            ic2 = 2 * v2 - ic2
            // Two Gaussian humps, the second a little softer, with fibrous flutter on top.
            let hump = exp(-pow((t - first) / 0.13, 2)) + 0.75 * exp(-pow((t - second) / 0.15, 2))
            let flutter = 0.75 + 0.25 * sin(Float(index) / sampleRate * 2 * .pi * 31)
            out[index] = v1 * hump * flutter
        }
        normalize(&out, peak: 0.28)
        return out
    }

    /// A dry 15 ms fountain-pen nib scratch on cotton paper.
    static func penScratch(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(10_000 + variant))
        let count = Int(0.015 * sampleRate)
        var out = [Float](repeating: 0, count: count)
        var grain: Float = 0
        for index in 0..<count {
            let t = Float(index) / Float(count)
            // Paper tooth: the nib catches and releases at random.
            if index % 24 == 0 { grain = 0.4 + 0.6 * abs(noise.next()) }
            out[index] = noise.next() * grain * sin(.pi * t)
        }
        highPass(&out, cutoff: 3_000, sampleRate: sampleRate)
        lowPass(&out, cutoff: 7_500, sampleRate: sampleRate)
        normalize(&out, peak: 0.16)
        return out
    }

    /// A rubber stamp pressed onto the margin: a muted thump with a faint tack.
    static func stampThump(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(11_000 + variant))
        var out = [Float](repeating: 0, count: Int(0.18 * sampleRate))
        addTransient(&out, length: 0.02, cutoff: 900, amplitude: 0.6, sampleRate: sampleRate, noise: &noise)
        addModes([Mode(frequency: 140 * noise.jitter(0.05), decay: 0.05, amplitude: 0.8),
                  Mode(frequency: 82 * noise.jitter(0.05), decay: 0.06, amplitude: 0.5),
                  Mode(frequency: 610 * noise.jitter(0.05), decay: 0.012, amplitude: 0.25)],
                 to: &out, sampleRate: sampleRate, attack: 0.003)
        lowPass(&out, cutoff: 1_500, sampleRate: sampleRate)
        normalize(&out, peak: 0.42)
        return out
    }

    /// A sprung plunger: press click, then the softer return click 35 ms later.
    static func toggle(variant: Int, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: UInt64(5000 + variant))
        var out = [Float](repeating: 0, count: Int(0.12 * sampleRate))
        for (offset, gain) in [(Float(0), Float(1)), (0.035, 0.55)] {
            var click = [Float](repeating: 0, count: Int(0.06 * sampleRate))
            addTransient(&click, length: 0.0015, cutoff: 8_000, amplitude: 0.45, sampleRate: sampleRate, noise: &noise)
            addModes([Mode(frequency: 2_200 * noise.jitter(0.03), decay: 0.006, amplitude: 1),
                      Mode(frequency: 4_000 * noise.jitter(0.03), decay: 0.004, amplitude: 0.5),
                      Mode(frequency: 900 * noise.jitter(0.03), decay: 0.015, amplitude: 0.45)],
                     to: &click, sampleRate: sampleRate)
            let start = Int(offset * sampleRate)
            for index in click.indices where start + index < out.count { out[start + index] += click[index] * gain }
        }
        normalize(&out, peak: 0.5)
        return out
    }

    /// Seamless pink noise for the felt drag. The band-pass is applied live so its centre
    /// can follow the drag velocity.
    static func feltLoop(seconds: Float = 1.5, seed: UInt64 = 6000, sampleRate: Float) -> [Float] {
        var noise = Noise(seed: seed)
        let length = Int(seconds * sampleRate)
        let overlap = Int(0.06 * sampleRate)
        var raw = [Float](repeating: 0, count: length + overlap)
        // Paul Kellet's economy pink filter.
        var b0: Float = 0, b1: Float = 0, b2: Float = 0
        for index in raw.indices {
            let white = noise.next()
            b0 = 0.99765 * b0 + white * 0.0990460
            b1 = 0.96300 * b1 + white * 0.2965164
            b2 = 0.57000 * b2 + white * 1.0526913
            raw[index] = (b0 + b1 + b2 + white * 0.1848) * 0.25
        }
        // Crossfade the tail into the head so the loop point is inaudible.
        var loop = Array(raw[0..<length])
        for index in 0..<overlap {
            let t = Float(index) / Float(overlap)
            loop[index] = loop[index] * sqrt(t) + raw[length + index] * sqrt(1 - t)
        }
        let rms = sqrt(loop.reduce(0) { $0 + $1 * $1 } / Float(loop.count))
        if rms > 0 { for index in loop.indices { loop[index] *= 0.25 / rms } }
        return loop
    }

    // MARK: Building blocks

    private static func addModes(_ modes: [Mode], to out: inout [Float], sampleRate: Float, attack: Float = 0.0012) {
        let attackSamples = max(Int(attack * sampleRate), 1)
        for mode in modes {
            let omega = 2 * Float.pi * mode.frequency / sampleRate
            guard omega < .pi else { continue }
            let tau = mode.decay / 3
            let damping = exp(-1 / (tau * sampleRate))
            let count = min(out.count, Int(mode.decay * 5 * sampleRate))
            // Recursive oscillator: no per-sample sin()/exp().
            var envelope = mode.amplitude
            var s1: Float = 0, s2 = sin(-omega)
            let coefficient = 2 * cos(omega)
            for index in 0..<count {
                let s = coefficient * s1 - s2
                s2 = s1
                s1 = s
                let ramp = index < attackSamples ? Float(index) / Float(attackSamples) : 1
                out[index] += s2 * envelope * ramp
                envelope *= damping
            }
        }
    }

    private static func addTransient(_ out: inout [Float], length: Float, cutoff: Float, amplitude: Float,
                                     sampleRate: Float, noise: inout Noise) {
        let count = min(out.count, Int(length * 4 * sampleRate))
        let tau = length / 2
        let damping = exp(-1 / (tau * sampleRate))
        let alpha = 1 - exp(-2 * Float.pi * min(cutoff, sampleRate * 0.45) / sampleRate)
        var state: Float = 0
        var envelope = amplitude
        for index in 0..<count {
            state += alpha * (noise.next() - state)
            out[index] += state * envelope
            envelope *= damping
        }
    }

    /// One-pole high-pass.
    private static func highPass(_ out: inout [Float], cutoff: Float, sampleRate: Float) {
        let alpha = 1 - exp(-2 * Float.pi * cutoff / sampleRate)
        var low: Float = 0
        for index in out.indices {
            low += alpha * (out[index] - low)
            out[index] -= low
        }
    }

    /// Two cascaded one-pole low-passes.
    private static func lowPass(_ out: inout [Float], cutoff: Float, sampleRate: Float) {
        let alpha = 1 - exp(-2 * Float.pi * cutoff / sampleRate)
        var a: Float = 0, b: Float = 0
        for index in out.indices {
            a += alpha * (out[index] - a)
            b += alpha * (a - b)
            out[index] = b
        }
    }

    private static func normalize(_ out: inout [Float], peak: Float) {
        let maximum = out.reduce(0) { max($0, abs($1)) }
        guard maximum > 0 else { return }
        let gain = peak / maximum
        for index in out.indices { out[index] *= gain }
        // Short fade-out so voice reuse never clicks.
        let fade = min(out.count, 64)
        for index in 0..<fade { out[out.count - 1 - index] *= Float(index) / Float(fade) }
    }
}
