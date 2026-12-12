import Foundation

/// Which line the board shows: the moves actually played, or the engine's best continuation.
enum AnalysisLine: String, Sendable {
    case game, engine
}

/// A read-only replay of a game for Analysis Mode: one snapshot per ply, plus a cursor,
/// background engine evaluations, and the engine's best line from the cursor.
@MainActor
final class AnalysisSession: ObservableObject {
    struct Ply: Equatable {
        var squares: [UInt8]
        var reserves: [UInt8]
        var lastMove: ChessMove?
        var inCheck: Bool
        var whiteToMove: Bool
        /// Display label of the move that produced this position (nil for the start).
        var label: String?
        /// Engine notation of that move.
        var notation: String?
    }

    let variant: ChessVariant
    let result: String
    private let gameData: Data?
    @Published private(set) var plies: [Ply]
    @Published var cursor: Int {
        didSet {
            // Assigning through @Published re-enters didSet, so only write when out of range.
            let clamped = min(max(cursor, 0), plies.count - 1)
            if clamped != cursor { cursor = clamped; return }
            if cursor != oldValue { cursorMoved() }
        }
    }

    /// Engine verdicts, one slot per ply; filled in the background.
    @Published private(set) var evaluations: [Evaluation?]
    @Published private(set) var line: AnalysisLine = .game
    /// The engine's best line from `cursor`: index 0 is the cursor position itself.
    @Published private(set) var variation: [Ply] = []
    @Published private(set) var variationCursor = 0
    /// Deep (depth 3) search on the ply in focus; off leaves only the quick sweep.
    @Published var deepAnalysis = true { didSet { refocus() } }

    private var evaluator: AnalysisEvaluator?

    init(gameData: Data?, variant: ChessVariant, result: String) {
        self.gameData = gameData
        self.variant = variant
        self.result = result
        let worker = MobileChessCore(variant: variant.rawValue)
        // A save that fails to load leaves the worker at the variant's starting position.
        if let gameData { _ = worker.loadGameData(gameData) }
        let labels = worker.moveLabels
        let notations = worker.moveNotations
        var snapshots: [Ply] = []
        var index = worker.moveCount
        while true {
            snapshots.append(Self.snapshot(worker, label: index > 0 && index <= labels.count ? labels[index - 1] : nil,
                                           notation: index > 0 && index <= notations.count ? notations[index - 1] : nil))
            guard index > 0, worker.undo(1) else { break }
            index -= 1
        }
        plies = snapshots.reversed()
        evaluations = Array(repeating: nil, count: snapshots.count)
        cursor = max(snapshots.count - 1, 0)
    }

    private static func snapshot(_ core: MobileChessCore, label: String?, notation: String?) -> Ply {
        Ply(squares: Array(core.squares), reserves: Array(core.reserves),
            lastMove: core.lastMove.flatMap(ChessMove.init), inCheck: core.inCheck,
            whiteToMove: core.whiteToMove, label: label, notation: notation)
    }

    // MARK: Engine

    /// Starts background analysis. Idempotent; stopped by `stopAnalysis()`.
    func startAnalysis() {
        guard evaluator == nil else { return }
        let evaluator = AnalysisEvaluator(gameData: gameData, variant: variant, plyCount: plies.count) { [weak self] ply, evaluation in
            self?.receive(evaluation, for: ply)
        }
        self.evaluator = evaluator
        refocus()
        evaluator.start()
    }

    func stopAnalysis() {
        evaluator?.cancel()
        evaluator = nil
    }

    private func refocus() {
        evaluator?.setFocus(cursor, deep: deepAnalysis)
    }

    private func receive(_ evaluation: Evaluation, for ply: Int) {
        guard evaluations.indices.contains(ply) else { return }
        // A late quick result never replaces a deep one.
        if let existing = evaluations[ply], existing.deep, !evaluation.deep { return }
        evaluations[ply] = evaluation
        // Keep the engine line in step with the newest verdict while the user is at its root.
        if ply == cursor, line == .engine, variationCursor == 0 { rebuildVariation() }
    }

    private func cursorMoved() {
        refocus()
        if line == .engine {
            variationCursor = 0
            rebuildVariation()
        }
    }

    private func rebuildVariation() {
        guard let pv = evaluations[cursor]?.pv, !pv.isEmpty else {
            variation = [plies[cursor]]
            return
        }
        let core = MobileChessCore(variant: variant.rawValue)
        if let gameData { _ = core.loadGameData(gameData) }
        let back = core.moveCount - cursor
        guard back <= 0 || core.undo(back) else { return }
        var positions = [plies[cursor]]
        for move in pv {
            guard core.play(move) else { break }
            positions.append(Self.snapshot(core, label: core.moveLabels.last, notation: move))
        }
        variation = positions
        variationCursor = min(variationCursor, positions.count - 1)
    }

    // MARK: Lines

    func setLine(_ newLine: AnalysisLine) {
        guard newLine != line else { return }
        line = newLine
        variationCursor = 0
        if newLine == .engine { rebuildVariation() } else { variation = [] }
    }

    // MARK: Display

    var current: Ply { plies[cursor] }
    var moveCount: Int { plies.count - 1 }

    /// The position the board shows: a game ply, or a step along the engine line.
    var displayed: Ply {
        line == .engine && variation.indices.contains(variationCursor) ? variation[variationCursor] : current
    }

    /// Changes by exactly one for a single step on either line, so the board animates it.
    var displayIndex: Int {
        line == .engine ? 1_000_000 + cursor * 1_000 + variationCursor : cursor
    }

    /// A stable name for the position on screen; chalk drawings are filed under it.
    var displayKey: String {
        guard line == .engine, variationCursor > 0 else { return "\(cursor)" }
        return "\(cursor)+" + variation[1...variationCursor].compactMap(\.notation).joined(separator: ",")
    }

    /// The engine's view of the game ply under the cursor.
    var evaluation: Evaluation? { evaluations[cursor] }

    /// Engine line still to come from the displayed position, for the ghost pieces.
    var ghostLine: [String] {
        guard let pv = evaluation?.pv else { return [] }
        let start = line == .engine ? variationCursor : 0
        return start < pv.count ? Array(pv[start...]) : []
    }

    var canStepBack: Bool { line == .engine ? variationCursor > 0 : cursor > 0 }
    var canStepForward: Bool { line == .engine ? variationCursor < variation.count - 1 : cursor < plies.count - 1 }

    var boardState: BoardState {
        let ply = displayed
        return BoardState(squares: ply.squares, lastMove: ply.lastMove, inCheck: ply.inCheck, whiteToMove: ply.whiteToMove)
    }

    /// "Start position", "12. Nf3" or "12… Nf6".
    var plyTitle: String {
        if line == .engine, variationCursor > 0, let label = variation[variationCursor].label {
            return Self.moveTitle(ply: cursor + variationCursor, label: label)
        }
        guard cursor > 0, let label = current.label else { return "Start position" }
        return Self.moveTitle(ply: cursor, label: label)
    }

    static func moveTitle(ply: Int, label: String) -> String {
        let number = (ply + 1) / 2
        return ply.isMultiple(of: 2) ? "\(number)… \(label)" : "\(number). \(label)"
    }

    /// How the move that produced `ply` compares with the engine; nil when unremarkable or not yet known.
    func quality(of ply: Int) -> MoveQuality? {
        guard ply > 0, plies.indices.contains(ply) else { return nil }
        return MoveQuality.classify(move: plies[ply].notation, whiteMoved: plies[ply - 1].whiteToMove,
                                    before: evaluations[ply - 1], after: evaluations[ply])
    }

    // MARK: Navigation

    func step(_ delta: Int) {
        if line == .engine {
            variationCursor = min(max(variationCursor + delta, 0), max(variation.count - 1, 0))
        } else {
            cursor += delta
        }
    }

    /// Jumps to a game ply, returning to the game line if the engine line was showing.
    func jump(to ply: Int) {
        if line == .engine { setLine(.game) }
        cursor = ply
    }

    /// Moves along the engine line to `index` (0 is the game position it branches from).
    func jumpVariation(to index: Int) {
        guard line == .engine else { return }
        variationCursor = min(max(index, 0), max(variation.count - 1, 0))
    }

    /// First or last position of whichever line is showing.
    func jumpToEnd(_ forward: Bool) {
        if line == .engine {
            variationCursor = forward ? max(variation.count - 1, 0) : 0
        } else {
            cursor = forward ? moveCount : 0
        }
    }
}
