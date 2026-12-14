import CoreHaptics
import os

/// Core Haptics vocabulary for Analysis Mode. On hardware without a Taptic Engine (most
/// iPads, the Simulator) every call is a silent no-op.
final class TactileHaptics: @unchecked Sendable {
    static let shared = TactileHaptics()

    enum Pattern: CaseIterable, Sendable {
        case jogTick, pawn, minorPiece, heavyPiece, plunger, needle, stamp, page

        /// (intensity, sharpness, offset in seconds) per transient.
        fileprivate var transients: [(Float, Float, TimeInterval)] {
            switch self {
            case .jogTick: [(0.45, 0.85, 0)]
            case .pawn: [(0.40, 0.60, 0)]
            case .minorPiece: [(0.60, 0.40, 0)]
            case .heavyPiece: [(0.80, 0.20, 0)]
            case .plunger: [(0.70, 0.70, 0), (0.50, 0.55, 0.035)]
            case .needle: [(0.30, 0.90, 0)]
            case .stamp: [(0.65, 0.25, 0)]
            case .page: [(0.22, 0.35, 0.03), (0.16, 0.30, 0.15)]
            }
        }

        static func landing(_ weight: PieceWeight) -> Pattern {
            switch weight {
            case .light: .pawn
            case .medium: .minorPiece
            case .heavy: .heavyPiece
            }
        }
    }

    /// Felt slide: a looping continuous event, intensity modulated by drag speed.
    struct SlideTuning {
        static let sharpness: Float = 0.10
        static let restingIntensity: Float = 0.15
        static let peakIntensity: Float = 0.30
    }

    let isSupported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    /// The user's haptics switch (Phase 6). Read from any thread; a stale read costs one tap.
    var isEnabled = true

    // Owned by `queue`.
    private let queue = DispatchQueue(label: "com.viennachess.tactile-haptics", qos: .userInitiated)
    private var engine: CHHapticEngine?
    private var needsStart = true
    private var patterns: [Pattern: CHHapticPattern] = [:]
    private var slidePlayer: CHHapticAdvancedPatternPlayer?
    private var sliding = false
    private var clients = 0

    private init() {}

    func start() {
        guard isSupported else { return }
        queue.async { [self] in
            clients += 1
            guard engine == nil else { return }
            makeEngine()
        }
    }

    func stop() {
        guard isSupported else { return }
        queue.async { [self] in
            clients = max(clients - 1, 0)
            guard clients == 0, let engine else { return }
            try? slidePlayer?.stop(atTime: CHHapticTimeImmediate)
            slidePlayer = nil
            sliding = false
            engine.stop(completionHandler: nil)
            self.engine = nil
            needsStart = true
        }
    }

    /// Fires one transient pattern; `scale` multiplies its intensity.
    func play(_ pattern: Pattern, scale: Float = 1) {
        guard isSupported, isEnabled else { return }
        queue.async { [self] in
            guard let engine, startIfNeeded(), let definition = patterns[pattern] else { return }
            do {
                let player = try engine.makePlayer(with: definition)
                if scale != 1 {
                    try player.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                                                        value: min(max(scale, 0), 1),
                                                                        relativeTime: 0)],
                                              atTime: CHHapticTimeImmediate)
                }
                try player.start(atTime: CHHapticTimeImmediate)
            } catch {
                Logger.haptics.debug("Haptic \(String(describing: pattern)) failed: \(error.localizedDescription)")
            }
        }
    }

    /// Felt-slide rumble. `normalizedSpeed` is 0…1; 0 stops it.
    func slide(_ normalizedSpeed: Float) {
        guard isSupported else { return }
        queue.async { [self] in
            guard let engine else { return }
            if normalizedSpeed <= 0.01 || !isEnabled {
                if sliding { try? slidePlayer?.stop(atTime: CHHapticTimeImmediate) }
                sliding = false
                return
            }
            guard startIfNeeded() else { return }
            do {
                if slidePlayer == nil {
                    let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: SlideTuning.sharpness),
                    ], relativeTime: 0, duration: 30)
                    let player = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
                    player.loopEnabled = true
                    slidePlayer = player
                }
                let intensity = SlideTuning.restingIntensity
                    + (SlideTuning.peakIntensity - SlideTuning.restingIntensity) * normalizedSpeed
                try slidePlayer?.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                                                          value: intensity, relativeTime: 0)],
                                                atTime: CHHapticTimeImmediate)
                if !sliding {
                    try slidePlayer?.start(atTime: CHHapticTimeImmediate)
                    sliding = true
                }
            } catch {
                slidePlayer = nil
                sliding = false
            }
        }
    }

    // MARK: Engine

    private func makeEngine() {
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = { [weak self] in
                // The haptic server restarted: players are invalid, the engine must restart.
                self?.queue.async {
                    self?.slidePlayer = nil
                    self?.sliding = false
                    self?.needsStart = true
                    _ = self?.startIfNeeded()
                }
            }
            engine.stoppedHandler = { [weak self] reason in
                Logger.haptics.debug("Haptic engine stopped: \(reason.rawValue)")
                self?.queue.async {
                    self?.slidePlayer = nil
                    self?.sliding = false
                    self?.needsStart = true
                }
            }
            self.engine = engine
            needsStart = true
            for pattern in Pattern.allCases {
                let events = pattern.transients.map { intensity, sharpness, offset in
                    CHHapticEvent(eventType: .hapticTransient, parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                    ], relativeTime: offset)
                }
                patterns[pattern] = try CHHapticPattern(events: events, parameters: [])
            }
            _ = startIfNeeded()
        } catch {
            engine = nil
            Logger.haptics.error("Core Haptics unavailable: \(error.localizedDescription)")
        }
    }

    private func startIfNeeded() -> Bool {
        guard let engine else { return false }
        guard needsStart else { return true }
        do {
            try engine.start()
            needsStart = false
            return true
        } catch {
            return false
        }
    }
}

extension Logger {
    static let haptics = Logger(subsystem: "com.viennachess.mobile", category: "TactileHaptics")
}
