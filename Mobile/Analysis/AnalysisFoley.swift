import Foundation

/// Physical events from the analysis tabletop. The board calls these from the main thread
/// or SceneKit's render thread, so implementations must be thread-safe.
protocol TabletopFoley: AnyObject, Sendable {
    /// Fastest sliding piece, in board squares per second; 0 when nothing slides.
    func slideSpeed(_ squaresPerSecond: Float)
    /// A piece set down on a square. `pan` is -1 (screen left) … 1 (screen right).
    func pieceLanded(type: UInt8, pan: Float)
    /// The mover struck a piece: clack now, the victim lands in the velvet tray `trayDelay` later.
    func pieceCaptured(pan: Float, trayPan: Float, trayDelay: TimeInterval)
}

/// Routes tabletop events to `TactileSoundEngine` and `TactileHaptics`.
final class AnalysisFoley: TabletopFoley, @unchecked Sendable {
    static let shared = AnalysisFoley()

    /// Time between the piece-to-piece clack and the cushioned velvet drop.
    static let trayDelay: TimeInterval = 0.09

    private let sound = TactileSoundEngine.shared
    private let haptics = TactileHaptics.shared

    private init() {}

    func start(theme: AnalysisMaterialTheme) {
        sound.setTheme(theme)
        sound.start()
        haptics.start()
    }

    func stop() {
        sound.setDragSpeed(0)
        haptics.slide(0)
        sound.stop()
        haptics.stop()
    }

    func setTheme(_ theme: AnalysisMaterialTheme) {
        sound.setTheme(theme)
    }

    /// Brass push-buttons and toggle switches: press, then the 35 ms spring latch.
    func toggle(pan: Float = 0) {
        sound.play(.toggle, pan: pan)
        haptics.play(.plunger)
    }

    /// The clock plunger that switches between the game and the engine line.
    func plunger(pan: Float = 0) {
        sound.play(.plunger, pan: pan)
        haptics.play(.plunger)
    }

    /// One detent of the jog wheel. `velocity` is 0…1: faster scrubs click a little louder.
    func jogTick(pan: Float = 0, velocity: Float = 0.5) {
        let v = min(max(velocity, 0), 1)
        sound.play(.jogTick, pan: pan, gain: 0.7 + 0.45 * v)
        haptics.play(.jogTick, scale: 0.6 + 0.4 * v)
    }

    /// The eval needle swinging hard against its damper.
    func needleTick(pan: Float = 0) {
        sound.play(.needleTick, pan: pan)
        haptics.play(.needle)
    }

    /// Scorebook page turning to another variation.
    func pageFlutter(pan: Float = 0.5) {
        sound.play(.paperFlutter, pan: pan)
        haptics.play(.page)
    }

    /// A new move inked into the scorebook.
    func penScratch(pan: Float = 0.5) {
        sound.play(.penScratch, pan: pan, gain: 0.9)
    }

    /// A marginal mark stamped beside a move.
    func stamp(pan: Float = 0.5) {
        sound.play(.stampThump, pan: pan)
        haptics.play(.stamp, scale: 0.7)
    }

    /// Chalk friction from Pencil speed in points per second; 0 when lifted.
    func chalk(speed: Float) {
        sound.setChalkSpeed(speed)
    }

    /// Applies the user's audio and haptics settings.
    func configure(_ config: AudioHapticsConfig) {
        sound.configure(volume: config.volume, muted: config.muted, warmth: config.warmth)
        haptics.isEnabled = config.hapticsEnabled
    }

    // MARK: TabletopFoley

    func slideSpeed(_ squaresPerSecond: Float) {
        sound.setDragSpeed(squaresPerSecond)
        haptics.slide(min(squaresPerSecond / TactileSoundEngine.Tuning.fullDragSpeed, 1))
    }

    func pieceLanded(type: UInt8, pan: Float) {
        let weight = PieceWeight(pieceType: type)
        sound.play(.piece(weight), pan: pan)
        haptics.play(.landing(weight))
    }

    func pieceCaptured(pan: Float, trayPan: Float, trayDelay: TimeInterval) {
        sound.play(.captureClack, pan: pan)
        sound.play(.velvetDrop, pan: trayPan, gain: 0.9, delay: trayDelay)
        haptics.play(.heavyPiece, scale: 0.6)
    }
}
