import AudioToolbox
import Foundation
import QuartzCore
import UIKit

/// One player's side of the clock.
enum ClockSide: Int, Codable, CaseIterable {
    case white, black

    var other: ClockSide { self == .white ? .black : .white }
    var title: String { self == .white ? "White" : "Black" }
}

/// How time is counted, as on a tournament clock.
enum ClockMode: Codable, Hashable {
    /// Plain countdown.
    case suddenDeath
    /// Fischer: `increment` seconds added after every move.
    case fischer(increment: TimeInterval)
    /// Bronstein: time used is given back after each move, up to `delay` seconds.
    case bronstein(delay: TimeInterval)
    /// Simple (US) delay: the clock waits `delay` seconds each move before counting down.
    case simpleDelay(delay: TimeInterval)
    /// Hourglass: the time one player uses is added to the other's.
    case hourglass
    /// Byo-yomi: after the main time, `periods` periods of `period` seconds. Moving inside a
    /// period keeps it; overrunning one uses it up.
    case byoyomi(periods: Int, period: TimeInterval)

    var label: String {
        switch self {
        case .suddenDeath: "SUDDEN DEATH"
        case let .fischer(increment): "FISCHER +\(Self.seconds(increment))"
        case let .bronstein(delay): "BRONSTEIN \(Self.seconds(delay))"
        case let .simpleDelay(delay): "DELAY \(Self.seconds(delay))"
        case .hourglass: "HOURGLASS"
        case let .byoyomi(periods, period): "BYO-YOMI \(periods)×\(Self.seconds(period))"
        }
    }

    static func seconds(_ value: TimeInterval) -> String { "\(Int(value))s" }
}

/// One stage of a time control: `time` for the next `moves` moves (nil: the rest of the game).
struct ClockStage: Codable, Hashable {
    var time: TimeInterval
    var moves: Int?
}

/// A complete time control, like the presets stored in a tournament clock.
struct TimeControl: Codable, Hashable, Identifiable {
    var name: String
    var stages: [ClockStage]
    var mode: ClockMode

    var id: String { name + summary }

    /// For example "90 min / 40 + 30 min · Fischer +30s".
    var summary: String {
        let parts = stages.map { stage -> String in
            let time = Self.duration(stage.time)
            return stage.moves.map { "\(time) / \($0)" } ?? time
        }
        let modeText: String
        switch mode {
        case .suddenDeath: modeText = "sudden death"
        case let .fischer(increment): modeText = "+\(Int(increment))s per move"
        case let .bronstein(delay): modeText = "Bronstein \(Int(delay))s"
        case let .simpleDelay(delay): modeText = "\(Int(delay))s delay"
        case .hourglass: modeText = "hourglass"
        case let .byoyomi(periods, period): modeText = "\(periods) × \(Int(period))s byo-yomi"
        }
        return parts.joined(separator: " + ") + " · " + modeText
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60, rest = Int(seconds) % 60
        if minutes == 0 { return "\(rest) s" }
        return rest == 0 ? "\(minutes) min" : "\(minutes):\(String(format: "%02d", rest))"
    }

    static let presets: [TimeControl] = [
        TimeControl(name: "Bullet 1 | 0", stages: [ClockStage(time: 60)], mode: .suddenDeath),
        TimeControl(name: "Bullet 2 | 1", stages: [ClockStage(time: 120)], mode: .fischer(increment: 1)),
        TimeControl(name: "Blitz 3 | 2", stages: [ClockStage(time: 180)], mode: .fischer(increment: 2)),
        TimeControl(name: "Blitz 5 | 0", stages: [ClockStage(time: 300)], mode: .suddenDeath),
        TimeControl(name: "Blitz 5 | 3 Bronstein", stages: [ClockStage(time: 300)], mode: .bronstein(delay: 3)),
        TimeControl(name: "Rapid 10 | 0", stages: [ClockStage(time: 600)], mode: .suddenDeath),
        TimeControl(name: "Rapid 15 | 10", stages: [ClockStage(time: 900)], mode: .fischer(increment: 10)),
        TimeControl(name: "Rapid 25 | 10", stages: [ClockStage(time: 1500)], mode: .fischer(increment: 10)),
        TimeControl(name: "G/30 with 5s delay", stages: [ClockStage(time: 1800)], mode: .simpleDelay(delay: 5)),
        TimeControl(name: "Classical FIDE 90/40 + 30 | 30",
                    stages: [ClockStage(time: 5400, moves: 40), ClockStage(time: 1800)], mode: .fischer(increment: 30)),
        TimeControl(name: "Classical 2h/40 + 1h",
                    stages: [ClockStage(time: 7200, moves: 40), ClockStage(time: 3600)], mode: .suddenDeath),
        TimeControl(name: "Hourglass 1 min", stages: [ClockStage(time: 60)], mode: .hourglass),
        TimeControl(name: "Byo-yomi 10 min + 5 × 30s", stages: [ClockStage(time: 600)], mode: .byoyomi(periods: 5, period: 30)),
    ]

    static let standard = presets[6]
}

/// What one side of the display shows at a moment.
struct ClockReading: Equatable {
    var time: TimeInterval
    /// Simple-delay seconds still to wait before the main time moves.
    var delay: TimeInterval?
    /// Byo-yomi periods left, and the time left in the current one once the main time is gone.
    var periodsLeft: Int?
    var periodTime: TimeInterval?
    var moves: Int
    var flagged: Bool
    var running: Bool
}

/// A tournament chess clock: two countdowns, one running at a time, switched by the players.
@MainActor
final class ChessClock: ObservableObject {
    @Published private(set) var control: TimeControl
    /// The side whose time is running (or would be, while paused).
    @Published private(set) var running: ClockSide?
    @Published private(set) var paused = false
    /// The game ended: the clock is frozen until it is reset.
    @Published private(set) var finished = false
    @Published private(set) var flagged: ClockSide?
    /// The side the − and + keys adjust.
    @Published var selected: ClockSide = .white
    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: Keys.enabled) } }
    @Published var soundOn: Bool { didSet { defaults.set(soundOn, forKey: Keys.sound) } }

    /// Called once when a flag falls.
    var onFlag: ((ClockSide) -> Void)?

    /// Remaining time at the start of the current turn (or now, for the side not moving).
    private var base: [TimeInterval] = [0, 0]
    private var periods: [Int] = [0, 0]
    private var stage: [Int] = [0, 0]
    private(set) var moves: [Int] = [0, 0]
    private var turnStart: CFTimeInterval = 0
    private var pausedElapsed: TimeInterval = 0
    private var ticker: Timer?
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let control = "ChessMobile.clock.control"
        static let enabled = "ChessMobile.clock.enabled"
        static let sound = "ChessMobile.clock.sound"
    }

    init() {
        if let data = defaults.data(forKey: Keys.control),
           let saved = try? JSONDecoder().decode(TimeControl.self, from: data), !saved.stages.isEmpty {
            control = saved
        } else {
            control = .standard
        }
        enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        soundOn = defaults.object(forKey: Keys.sound) as? Bool ?? true
        reset()
    }

    // MARK: State

    /// Nobody has started the clock yet.
    var isIdle: Bool { running == nil && flagged == nil }
    /// Time is passing right now.
    var isTicking: Bool { running != nil && !paused && flagged == nil && !finished }
    /// The keys may change the times: before the start, or while paused.
    var canAdjust: Bool { (isIdle || paused) && flagged == nil && !finished }

    func reading(_ side: ClockSide, at now: CFTimeInterval = CACurrentMediaTime()) -> ClockReading {
        let index = side.rawValue
        var reading = ClockReading(time: base[index], moves: moves[index], flagged: flagged == side,
                                   running: running == side && flagged == nil)
        if case .byoyomi = control.mode { reading.periodsLeft = periods[index] }
        guard let running, flagged == nil else {
            if flagged == side { reading.time = 0 }
            return reading
        }
        let elapsed = self.elapsed(at: now)
        if running == side {
            switch control.mode {
            case let .simpleDelay(delay):
                reading.time = base[index] - max(0, elapsed - delay)
                reading.delay = max(0, delay - elapsed)
            case let .byoyomi(_, period):
                if elapsed <= base[index] {
                    reading.time = base[index] - elapsed
                } else {
                    let overflow = elapsed - base[index]
                    let used = Int(overflow / period)
                    reading.time = 0
                    reading.periodsLeft = max(periods[index] - used, 0)
                    reading.periodTime = period - overflow.truncatingRemainder(dividingBy: period)
                }
            default:
                reading.time = base[index] - elapsed
            }
        } else if case .hourglass = control.mode {
            reading.time = base[index] + elapsed
        }
        reading.time = max(reading.time, 0)
        return reading
    }

    // MARK: Players

    /// `side` has finished a move and presses their lever: their time stops, the other's starts.
    func press(_ side: ClockSide) {
        guard flagged == nil, !finished else { return }
        guard let running else {
            // The first press starts the opponent's clock.
            start(side.other)
            return
        }
        guard running == side else { return }
        let elapsed = self.elapsed(at: CACurrentMediaTime())
        if flagCheck(side, elapsed: elapsed) { return }
        commit(side, elapsed: elapsed, bonus: true)
        moves[side.rawValue] += 1
        advanceStage(side)
        self.running = side.other
        pausedElapsed = 0
        turnStart = CACurrentMediaTime()
        click()
    }

    /// The lever on `side` was tapped by hand. It only starts the clock: once the game is
    /// under way, the board presses the clock when a move is made.
    func leverTapped(_ side: ClockSide) {
        if isIdle && !finished { press(side) } else { click() }
    }

    /// Play / pause key. Before the start it starts White's clock.
    func togglePause() {
        guard flagged == nil, !finished else { return }
        if running == nil {
            start(.white)
        } else if paused {
            resume()
        } else {
            pause()
        }
    }

    func pause() {
        guard running != nil, !paused, flagged == nil, !finished else { return }
        pausedElapsed = CACurrentMediaTime() - turnStart
        paused = true
        stopTicker()
    }

    private func resume() {
        guard paused else { return }
        turnStart = CACurrentMediaTime() - pausedElapsed
        paused = false
        startTicker()
    }

    /// − / + keys: change the selected side's time, before the start or while paused.
    func adjust(by seconds: TimeInterval) {
        guard canAdjust else { return }
        let index = selected.rawValue
        base[index] = max(0, base[index] + seconds)
        objectWillChange.send()
    }

    /// Moves were taken back on the board: keep the times, take the moves off the counters
    /// and pause with the side to move on the clock.
    func takeBack(plies: Int, sideToMove: ClockSide) {
        guard running != nil || flagged != nil || finished else { return }
        if let running, flagged == nil {
            // Time spent so far still counts, without an increment.
            commit(running, elapsed: elapsed(at: CACurrentMediaTime()), bonus: false)
        }
        // The earliest undone move was the side to move's; the rest alternate.
        moves[sideToMove.rawValue] = max(0, moves[sideToMove.rawValue] - (plies + 1) / 2)
        moves[sideToMove.other.rawValue] = max(0, moves[sideToMove.other.rawValue] - plies / 2)
        flagged = nil
        finished = false
        running = sideToMove
        paused = true
        pausedElapsed = 0
        stopTicker()
    }

    /// The game is over: freeze the display.
    func stop() {
        guard !finished else { return }
        if running != nil, !paused, flagged == nil {
            pausedElapsed = CACurrentMediaTime() - turnStart
            paused = true
        }
        finished = true
        stopTicker()
    }

    /// Back to the start of the current time control.
    func reset() {
        stopTicker()
        let first = control.stages.first?.time ?? 300
        base = [first, first]
        stage = [0, 0]
        moves = [0, 0]
        if case let .byoyomi(count, _) = control.mode { periods = [count, count] } else { periods = [0, 0] }
        running = nil
        paused = false
        finished = false
        flagged = nil
        pausedElapsed = 0
    }

    func apply(_ control: TimeControl) {
        self.control = control
        if let data = try? JSONEncoder().encode(control) { defaults.set(data, forKey: Keys.control) }
        reset()
    }

    // MARK: Counting

    private func start(_ side: ClockSide) {
        running = side
        paused = false
        pausedElapsed = 0
        turnStart = CACurrentMediaTime()
        startTicker()
        click()
    }

    private func elapsed(at now: CFTimeInterval) -> TimeInterval {
        guard running != nil else { return 0 }
        return paused || finished ? pausedElapsed : now - turnStart
    }

    /// Takes the time used this turn off `side` and applies the mode's bonus.
    private func commit(_ side: ClockSide, elapsed: TimeInterval, bonus: Bool) {
        let index = side.rawValue
        switch control.mode {
        case .suddenDeath:
            base[index] -= elapsed
        case let .fischer(increment):
            base[index] -= elapsed
            if bonus { base[index] += increment }
        case let .bronstein(delay):
            base[index] -= elapsed
            if bonus { base[index] += min(elapsed, delay) }
        case let .simpleDelay(delay):
            base[index] -= max(0, elapsed - delay)
        case .hourglass:
            base[index] -= elapsed
            base[side.other.rawValue] += elapsed
        case let .byoyomi(_, period):
            if elapsed <= base[index] {
                base[index] -= elapsed
            } else {
                periods[index] = max(periods[index] - Int((elapsed - base[index]) / period), 0)
                base[index] = 0
            }
        }
        base[index] = max(base[index], 0)
    }

    /// Multi-stage controls: reaching a stage's move count adds the next stage's time.
    private func advanceStage(_ side: ClockSide) {
        let index = side.rawValue
        let stages = control.stages
        guard stage[index] + 1 < stages.count else { return }
        let target = stages[0...stage[index]].reduce(0) { $0 + ($1.moves ?? .max / 4) }
        if moves[index] >= target {
            stage[index] += 1
            base[index] += stages[stage[index]].time
        }
    }

    /// True (and the flag falls) when `side` has no time left after `elapsed`.
    @discardableResult
    private func flagCheck(_ side: ClockSide, elapsed: TimeInterval) -> Bool {
        let index = side.rawValue
        let out: Bool
        switch control.mode {
        case let .simpleDelay(delay):
            out = base[index] - max(0, elapsed - delay) <= 0
        case let .byoyomi(_, period):
            out = elapsed > base[index] && periods[index] - Int((elapsed - base[index]) / period) <= 0
        default:
            out = base[index] - elapsed <= 0
        }
        if out { flag(side) }
        return out
    }

    private func flag(_ side: ClockSide) {
        guard flagged == nil else { return }
        if case .hourglass = control.mode {
            let elapsed = self.elapsed(at: CACurrentMediaTime())
            base[side.other.rawValue] += min(elapsed, base[side.rawValue])
        }
        base[side.rawValue] = 0
        flagged = side
        stopTicker()
        if soundOn {
            for beep in 0..<3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(beep) * 0.22) {
                    AudioServicesPlaySystemSound(1057)
                }
            }
        }
        TouchFeedback.warning()
        onFlag?(side)
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard let running, isTicking else { return }
        flagCheck(running, elapsed: elapsed(at: CACurrentMediaTime()))
    }

    private func click() {
        guard soundOn else { return }
        AnalysisFoley.shared.toggle(pan: 0)
        TouchFeedback.thunk(0.7)
    }
}

/// Shared, pre-warmed haptic generators. Creating a generator per tap (and never calling
/// `prepare()`) lets the Taptic Engine spin up late, so taps land a beat after the touch.
@MainActor
enum TouchFeedback {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let notice = UINotificationFeedbackGenerator()
    private static let ticker = UISelectionFeedbackGenerator()

    /// Call when a touch begins, so the feedback that follows is immediate.
    static func prepare() {
        light.prepare()
        ticker.prepare()
        rigid.prepare()
    }

    /// A light tick: picking up a piece, pressing a key.
    static func tap(_ intensity: CGFloat) {
        light.impactOccurred(intensity: intensity)
        light.prepare()
    }

    /// A firm click: the clock lever.
    static func thunk(_ intensity: CGFloat) {
        rigid.impactOccurred(intensity: intensity)
        rigid.prepare()
    }

    /// The faint tick of the drop shadow moving to another square.
    static func selection() {
        ticker.selectionChanged()
        ticker.prepare()
    }

    static func warning() {
        notice.notificationOccurred(.warning)
    }
}
