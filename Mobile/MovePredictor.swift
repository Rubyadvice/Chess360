import simd

/// Works out which piece the player meant to touch, and where they meant to put it down, the
/// way the iOS keyboard quietly grows the keys you're likely to type next. Every candidate is
/// scored by how close it is to the finger, weighed by how likely that choice is in this
/// position: pawns and knights in the opening, a recapture, a winning capture, the only piece
/// that can move, the suggested move. A piece the finger lands squarely on still wins unless
/// another is far more likely.
///
/// Positions are board space: x runs from file a (−4) to h (+4), z from rank 8 (−4) to rank 1
/// (+4); one square is one unit.
struct MovePredictor {
    let squares: [UInt8]
    /// Legal moves by source square, for the side to move. Empty when the player can't move.
    let targets: [Int: Set<Int>]
    let plies: Int
    let lastMove: ChessMove?
    let hint: ChessMove?

    struct Tuning {
        /// Spread of the finger's aim, in squares: how quickly closeness stops counting.
        static let aim: Float = 0.42
        /// Farthest a touch may land from a square's centre and still choose it, in squares.
        static let reach: Float = 0.95
        /// A piece the finger is actually touching counts as this close to it.
        static let directHit: Float = 0.2
        /// Plies counted as the opening, when development moves dominate.
        static let openingPlies = 16
        /// Weight for leaving the piece where it was, when it's dropped near home.
        static let stayHome: Float = 1.4
    }

    init(_ state: BoardState) {
        squares = state.squares
        targets = state.targets
        plies = state.plies
        lastMove = state.lastMove
        hint = state.hint
    }

    static func center(of square: Int) -> SIMD2<Float> {
        SIMD2(Float(square % 8) - 3.5, 3.5 - Float(square / 8))
    }

    /// The piece to pick up for a touch at `point`. `touching` is the piece the finger's ray
    /// actually hit, if any. Nil when no movable piece is within reach.
    func source(near point: SIMD2<Float>, touching direct: Int?) -> Int? {
        var best: (square: Int, score: Float)?
        for (square, moves) in targets where !moves.isEmpty {
            var distance = simd_distance(point, Self.center(of: square))
            if square == direct { distance = min(distance, Tuning.directHit) }
            guard distance <= Tuning.reach else { continue }
            let score = sourcePrior(square, moves: moves) * closeness(distance)
            if score > best?.score ?? 0 { best = (square, score) }
        }
        return best?.square
    }

    /// Where a piece from `source` lands if let go over `point`: the likeliest legal square
    /// within reach, `source` itself when home is the best fit, nil when nothing is in reach.
    func destination(for source: Int, near point: SIMD2<Float>) -> Int? {
        let moves = targets[source] ?? []
        var best: (square: Int, score: Float)?
        for square in moves.union([source]) {
            let distance = simd_distance(point, Self.center(of: square))
            guard distance <= Tuning.reach else { continue }
            let prior = square == source ? Tuning.stayHome : destinationPrior(source, square)
            let score = prior * closeness(distance)
            if score > best?.score ?? 0 { best = (square, score) }
        }
        return best?.square
    }

    // MARK: Likelihood

    private func closeness(_ distance: Float) -> Float {
        exp(-distance * distance / (2 * Tuning.aim * Tuning.aim))
    }

    /// Rough material values; the king counts as priceless only as a victim, never as a mover.
    private static func value(_ type: UInt8) -> Float {
        switch type {
        case 2: 9
        case 3, 4: 3
        case 5: 5
        case 6: 1
        default: 0
        }
    }

    private func piece(_ square: Int) -> ChessPiece? { ChessPiece(squares[square]) }

    private func sourcePrior(_ square: Int, moves: Set<Int>) -> Float {
        guard let mover = piece(square) else { return 0 }
        let opening = plies < Tuning.openingPlies
        var weight: Float
        switch mover.type {
        case 6:
            // Centre pawns open the game.
            weight = opening ? 2.0 : 1.2
            if opening, (2...5).contains(square % 8) { weight *= 1.4 }
        case 4: weight = opening ? 1.7 : 1.0
        case 3: weight = opening ? 1.2 : 1.0
        case 2: weight = opening ? 0.6 : 1.1
        case 5: weight = opening ? 0.5 : 1.0
        case 1:
            // Castling is a likely king move; otherwise kings move rarely.
            let castles = moves.contains { abs($0 - square) == 2 }
            weight = castles ? 1.4 : (opening ? 0.35 : 0.7)
        default: weight = 1
        }
        // Captures, best first: winning material, then the piece that just moved.
        var capture: Float = 1
        for target in moves {
            guard let victim = piece(target), victim.white != mover.white else { continue }
            let gain: Float = Self.value(victim.type) >= Self.value(mover.type) ? 2.2 : 1.4
            capture = max(capture, target == lastMove?.destination ? gain * 1.5 : gain)
        }
        weight *= capture
        if targets.values.filter({ !$0.isEmpty }).count == 1 { weight *= 4 }
        if hint?.source == square { weight *= 3 }
        return weight
    }

    private func destinationPrior(_ source: Int, _ square: Int) -> Float {
        var weight: Float = 1
        if let victim = piece(square), let mover = piece(source), victim.white != mover.white {
            weight *= 1.3 + 0.1 * Self.value(victim.type)
            if square == lastMove?.destination { weight *= 1.4 }
        }
        if hint?.source == source && hint?.destination == square { weight *= 3 }
        // In the opening a centre pawn usually takes the double step.
        if plies < Tuning.openingPlies, piece(source)?.type == 6, abs(square - source) == 16,
           (3...4).contains(source % 8) { weight *= 1.3 }
        return weight
    }
}
