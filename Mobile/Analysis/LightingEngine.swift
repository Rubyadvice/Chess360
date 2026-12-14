import CoreGraphics
import CoreMotion
import QuartzCore
import UIKit
import os
import simd

/// Shared lighting state for every analysis surface (SceneKit and SwiftUI alike).
struct LightingUniforms: Sendable, Equatable {
    /// Toward the ~3200 K study lamp, world space (y up, +z toward the player).
    var lightDir: SIMD3<Float>
    /// Cool room fill, linear RGB.
    var ambientColor: SIMD3<Float>
    /// Warm lamp, linear RGB.
    var lampColor: SIMD3<Float>
    /// Device tilt in [-1, 1]: x right, y toward the top of the screen.
    var tiltOffset: SIMD2<Float>
    var roughnessScale: Float
    var patinaAmount: Float

    static let neutral = LightingUniforms(lightDir: simd_normalize(SIMD3(-0.35, 1, -0.45)),
                                          ambientColor: SIMD3(0.10, 0.12, 0.16), lampColor: SIMD3(1.0, 0.80, 0.60),
                                          tiltOffset: .zero, roughnessScale: 1, patinaAmount: 0.3)

    /// Lamp position for flat SwiftUI surfaces, in the coordinate space of `space`
    /// (the full window). It hangs above the upper left and sweeps with tilt.
    func lampPosition(in space: CGSize) -> SIMD3<Float> {
        let width = Float(space.width), height = Float(space.height)
        return SIMD3(width * (0.30 + tiltOffset.x * 0.32),
                     height * (0.10 - tiltOffset.y * 0.28),
                     max(width, height) * 0.75)
    }
}

/// Interface-orientation mapping from device gravity to screen axes.
enum ScreenAxes: Sendable {
    case portrait, upsideDown, landscapeLeft, landscapeRight

    init(_ orientation: UIInterfaceOrientation) {
        switch orientation {
        case .portraitUpsideDown: self = .upsideDown
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        default: self = .portrait
        }
    }

    /// Gravity's in-plane component in screen axes (x right, y up).
    func map(_ g: SIMD3<Float>) -> SIMD2<Float> {
        switch self {
        case .portrait: SIMD2(g.x, g.y)
        case .upsideDown: SIMD2(-g.x, -g.y)
        case .landscapeRight: SIMD2(-g.y, g.x)
        case .landscapeLeft: SIMD2(g.y, -g.x)
        }
    }
}

/// Reads device attitude through CoreMotion, low-pass filters it into a tilt vector,
/// slowly re-centres on however the device is being held, and falls back to a gentle
/// "breathing" drift when the device is still or has no gyroscope (Simulator).
///
/// `uniforms(at:)` is lock-protected and safe to call from SceneKit's render thread.
final class LightingEngine: @unchecked Sendable {
    static let shared = LightingEngine()

    struct Tuning: Sendable {
        /// Tilt gain: gravity change (in g) to full-scale tilt.
        var tiltGain: Float = 2.6
        /// Low-pass time constant for tilt, seconds.
        var smoothing: Float = 0.12
        /// How fast the neutral pose follows the way the device is held, seconds.
        var recentering: Float = 3.5
        /// Idle drift amplitude in tilt units.
        var driftAmplitude: Float = 0.22
        /// How far the lamp travels with full tilt (direction units).
        var lampTravel: Float = 0.35
    }

    private struct State: Sendable {
        var tilt = SIMD2<Float>.zero
        var baseline: SIMD2<Float>?
        var lastTimestamp: TimeInterval = 0
        var motionEnergy: Float = 0
        var idle: Float = 1
        var roughnessScale: Float = 1
        var patina: Float = 0.3
        var axes = ScreenAxes.portrait
        var tuning = Tuning()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let motion = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ViennaChess.LightingEngine"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()
    @MainActor private var clients = 0

    var tuning: Tuning {
        get { state.withLock { $0.tuning } }
        set { state.withLock { $0.tuning = newValue } }
    }

    @MainActor
    func start() {
        clients += 1
        refreshOrientation()
        guard clients == 1, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.startDeviceMotionUpdates(to: queue) { [weak self] data, _ in
            guard let self, let data else { return }
            let g = data.gravity
            self.ingest(gravity: SIMD3(Float(g.x), Float(g.y), Float(g.z)), timestamp: data.timestamp)
        }
    }

    @MainActor
    func stop() {
        clients = max(clients - 1, 0)
        guard clients == 0 else { return }
        motion.stopDeviceMotionUpdates()
        state.withLock {
            $0.baseline = nil
            $0.lastTimestamp = 0
        }
    }

    /// Call when the interface rotates so tilt stays aligned with the screen.
    @MainActor
    func refreshOrientation() {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ??
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let axes = ScreenAxes(scene?.effectiveGeometry.interfaceOrientation ?? .portrait)
        state.withLock {
            if $0.axes != axes { $0.baseline = nil }
            $0.axes = axes
        }
    }

    func setMaterialTuning(roughnessScale: Float, patina: Float) {
        state.withLock {
            $0.roughnessScale = roughnessScale
            $0.patina = patina
        }
    }

    func uniforms(at time: TimeInterval = CACurrentMediaTime()) -> LightingUniforms {
        let s = state.withLock { $0 }
        let t = Float(time.truncatingRemainder(dividingBy: 3600))
        let breathing = SIMD2<Float>(sin(t * 0.31) * 0.8 + sin(t * 0.87 + 0.6) * 0.2,
                                     cos(t * 0.23) * 0.8 + sin(t * 0.61 + 1.3) * 0.2)
        let tilt = simd_clamp(s.tilt + breathing * s.tuning.driftAmplitude * s.idle,
                              SIMD2(repeating: -1), SIMD2(repeating: 1))
        let travel = s.tuning.lampTravel
        let direction = simd_normalize(SIMD3<Float>(-0.35 + tilt.x * travel, 1.0, -0.45 - tilt.y * travel))
        return LightingUniforms(lightDir: direction, ambientColor: LightingUniforms.neutral.ambientColor,
                                lampColor: LightingUniforms.neutral.lampColor, tiltOffset: tilt,
                                roughnessScale: s.roughnessScale, patinaAmount: s.patina)
    }

    private func ingest(gravity: SIMD3<Float>, timestamp: TimeInterval) {
        state.withLock { s in
            let screen = s.axes.map(gravity)
            let dt = s.lastTimestamp > 0 ? Float(min(max(timestamp - s.lastTimestamp, 0.001), 0.1)) : 1.0 / 60.0
            s.lastTimestamp = timestamp
            var baseline = s.baseline ?? screen
            baseline += (screen - baseline) * min(dt / s.tuning.recentering, 1)
            s.baseline = baseline
            let target = simd_clamp((screen - baseline) * s.tuning.tiltGain, SIMD2(repeating: -1), SIMD2(repeating: 1))
            let previous = s.tilt
            s.tilt += (target - s.tilt) * min(dt / s.tuning.smoothing, 1)
            let speed = simd_length(s.tilt - previous) / dt
            s.motionEnergy += (speed - s.motionEnergy) * min(dt / 0.5, 1)
            let goal: Float = s.motionEnergy < 0.05 ? 1 : 0
            s.idle += (goal - s.idle) * min(dt / 1.5, 1)
        }
    }
}
