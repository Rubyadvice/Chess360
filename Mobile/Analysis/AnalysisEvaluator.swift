import Foundation
import os

/// One engine verdict on a position.
struct Evaluation: Equatable, Sendable {
    /// Centipawns from White's point of view.
    var score: Int
    /// Moves to mate: positive when White mates, negative when Black mates, 0 for none.
    var mate: Int
    /// Principal variation in engine notation, starting with the side to move.
    var pv: [String]
    var depth: Int
    /// Centipawn swing between the last two search depths: how sharp the position is.
    var volatility: Int
    /// The move a depth-1 search would choose: a different deep choice marks a hard-to-find move.
    var shallowBest: String?
    /// True once the deep pass has run on this position.
    var deep: Bool

    init(score: Int, mate: Int, pv: [String], depth: Int, volatility: Int, shallowBest: String?, deep: Bool) {
        self.score = score
        self.mate = mate
        self.pv = pv
        self.depth = depth
        self.volatility = volatility
        self.shallowBest = shallowBest
        self.deep = deep
    }

    init(_ analysis: [String: Any], deep: Bool) {
        self.init(score: (analysis["score"] as? NSNumber)?.intValue ?? 0,
                  mate: (analysis["mate"] as? NSNumber)?.intValue ?? 0,
                  pv: analysis["pv"] as? [String] ?? [],
                  depth: (analysis["depth"] as? NSNumber)?.intValue ?? 0,
                  volatility: (analysis["volatility"] as? NSNumber)?.intValue ?? 0,
                  shallowBest: analysis["shallowBest"] as? String,
                  deep: deep)
    }

    /// Score in pawns, with forced mates pinned just past the end of any dial.
    var pawns: Double {
        if mate != 0 { return mate > 0 ? 20 : -20 }
        if abs(score) >= 49_000 { return score > 0 ? 20 : -20 }
        return Double(score) / 100
    }

    /// Centipawns clamped for move-quality arithmetic, so mates compare sensibly.
    var clampedScore: Int {
        if mate != 0 || abs(score) >= 49_000 { return (mate > 0 || score > 0) ? 2_000 : -2_000 }
        return max(min(score, 2_000), -2_000)
    }

    /// "+0.4", "−2.1", "M3", "−M2".
    var label: String {
        if mate != 0 { return mate > 0 ? "M\(mate)" : "−M\(-mate)" }
        if abs(score) >= 49_000 { return score > 0 ? "1–0" : "0–1" }
        let pawns = Double(score) / 100
        return pawns == 0 ? "0.0" : (pawns > 0 ? "+" : "−") + String(format: "%.1f", abs(pawns))
    }
}

/// How a played move compares with the engine, for the scorebook's marginalia.
enum MoveQuality: String, Sendable {
    case brilliant = "!!"
    case dubious = "?!"
    case mistake = "?"
    case blunder = "??"

    /// Red ink for errors; gold for brilliancies.
    var isError: Bool { self != .brilliant }

    struct Thresholds {
        /// Centipawns the mover gave away.
        static let blunder = 300
        static let mistake = 150
        static let dubious = 70
        /// A brilliancy may give away at most this much against the engine's own line.
        static let brilliantSlack = 25
    }

    /// `before` is the engine's view of the position the move was played from.
    static func classify(move: String?, whiteMoved: Bool, before: Evaluation?, after: Evaluation?) -> MoveQuality? {
        guard let before, let after, let move else { return nil }
        let sign = whiteMoved ? 1 : -1
        let loss = sign * (before.clampedScore - after.clampedScore)
        if loss >= Thresholds.blunder { return .blunder }
        if loss >= Thresholds.mistake { return .mistake }
        if loss >= Thresholds.dubious { return .dubious }
        // The engine's deep choice, which its shallow search would have missed.
        if before.deep, move == before.pv.first, let shallow = before.shallowBest, shallow != move,
           loss <= Thresholds.brilliantSlack {
            return .brilliant
        }
        return nil
    }
}

/// Analyses every ply of a game on a background thread: a quick pass over all plies
/// (nearest the cursor first), then a deep pass on whichever ply is in focus.
final class AnalysisEvaluator: @unchecked Sendable {
    struct Tuning {
        static let quickDepth = 2
        static let quickNodes = 2_500
        static let deepDepth = 3
        static let deepNodes = 24_000
    }

    private let gameData: Data?
    private let variant: ChessVariant
    private let plyCount: Int
    private let condition = NSCondition()
    // Guarded by `condition`.
    private var focus = 0
    private var deepEnabled = true
    private var quick: Set<Int> = []
    private var deepDone: Set<Int> = []
    private var cancelled = false
    private var thread: Thread?
    private let deliver: @Sendable (Int, Evaluation) -> Void

    /// `deliver` is called on the main queue.
    init(gameData: Data?, variant: ChessVariant, plyCount: Int,
         deliver: @escaping @Sendable @MainActor (Int, Evaluation) -> Void) {
        self.gameData = gameData
        self.variant = variant
        self.plyCount = plyCount
        self.deliver = { index, evaluation in
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(index, evaluation) } }
        }
    }

    deinit { cancel() }

    func start() {
        condition.lock()
        defer { condition.unlock() }
        guard thread == nil else { return }
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "Vienna Chess analysis"
        thread.qualityOfService = .utility
        self.thread = thread
        thread.start()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    /// The ply on screen: analysed first, and deeply.
    func setFocus(_ ply: Int, deep: Bool) {
        condition.lock()
        focus = ply
        deepEnabled = deep
        condition.broadcast()
        condition.unlock()
    }

    private enum Job { case quick(Int), deep(Int) }

    private func nextJob() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while !cancelled {
            if deepEnabled, !deepDone.contains(focus) { return .deep(focus) }
            // Nearest unanalysed ply to the focus.
            for distance in 0..<plyCount {
                for ply in [focus - distance, focus + distance] where (0..<plyCount).contains(ply) && !quick.contains(ply) {
                    return .quick(ply)
                }
            }
            condition.wait()
        }
        return nil
    }

    private func run() {
        let started = CFAbsoluteTimeGetCurrent()
        var reportedSweep = false
        while let job = nextJob() {
            let (ply, deep) = switch job {
            case let .quick(ply): (ply, false)
            case let .deep(ply): (ply, true)
            }
            let evaluation = autoreleasepool { analyse(ply: ply, deep: deep) }
            condition.lock()
            quick.insert(ply)
            if deep { deepDone.insert(ply) }
            let sweepDone = quick.count == plyCount
            condition.unlock()
            if let evaluation { deliver(ply, evaluation) }
            if sweepDone, !reportedSweep {
                reportedSweep = true
                Logger.analysis.debug("Analysed \(self.plyCount) plies in \(Int((CFAbsoluteTimeGetCurrent() - started) * 1000)) ms")
            }
        }
    }

    private func analyse(ply: Int, deep: Bool) -> Evaluation? {
        let core = MobileChessCore(variant: variant.rawValue)
        if let gameData { _ = core.loadGameData(gameData) }
        let back = core.moveCount - ply
        if back > 0, !core.undo(back) { return nil }
        let analysis = core.analyze(withDepth: deep ? Tuning.deepDepth : Tuning.quickDepth,
                                    nodes: deep ? Tuning.deepNodes : Tuning.quickNodes)
        return Evaluation(analysis, deep: deep)
    }
}

extension Logger {
    static let analysis = Logger(subsystem: "com.viennachess.mobile", category: "Analysis")
}
