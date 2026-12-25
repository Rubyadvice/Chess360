import Foundation

/// A position with every legal move scored, in plain Swift values.
struct ScoredPosition: Sendable {
    struct Move: Sendable {
        let text: String
        let from: Int, to: Int
        let score: Int
        /// + the side to move mates, − it is mated, 0 neither.
        let mate: Int
        /// Win chance for the side to move, as it looks at each depth. [0] is before any reply.
        let looks: [Double]
        /// The same, plus a little for sheer progress: with the game nearly won, a bigger lead or a
        /// quicker mate still looks better, which is what gets games finished.
        let appeal: [Double]
        let line: [String]
        /// Centipawns by depth, mates included as large scores.
        let scores: [Double]
        let enPrise: Int
        let givesCheck: Bool
        let captured: UInt8
        var chance: Double { looks.last ?? 0.5 }
    }

    let moves: [Move]
    let squares: [UInt8]
    let white: Bool
    let inCheck: Bool
    let occurrences: Int

    init(_ view: EngineView) {
        let board = Array(view.squares)
        squares = board
        white = view.whiteToMove
        inCheck = view.inCheck
        occurrences = view.occurrences
        moves = view.moves.map { candidate in
            let text = Array(candidate.move.utf8)
            let from = Int(text[0] - 97) + 8 * Int(text[1] - 49), to = Int(text[2] - 97) + 8 * Int(text[3] - 49)
            return Move(text: candidate.move, from: from, to: to, score: candidate.score, mate: candidate.mate,
                        looks: candidate.byDepth.map { Self.chance(centipawns: $0.doubleValue) },
                        appeal: candidate.byDepth.map { Self.appeal($0.doubleValue) },
                        line: candidate.line, scores: candidate.byDepth.map(\.doubleValue), enPrise: candidate.enPrise, givesCheck: candidate.givesCheck,
                        captured: board[to])
        }
    }

    /// The usual curve from centipawns to winning chances.
    static func chance(centipawns: Double) -> Double { 1 / (1 + exp(-0.00368 * centipawns)) }

    private static func appeal(_ score: Double) -> Double { chance(centipawns: score) + lead(score) / 3000 }

    /// Centipawns, with a mate worth more the closer it is.
    static func lead(_ score: Double) -> Double {
        let size = abs(score) > 29_000 ? max(2600 - (30_000 - abs(score)) * 30, 1700) : min(abs(score), 1600)
        return score < 0 ? -size : size
    }

    /// Win chance for the side to move with best play.
    var chance: Double { moves.first?.chance ?? 0.5 }
    var phase: GamePhase { GamePhase(squares: squares) }
}

enum GamePhase: Int, CaseIterable, Codable, Sendable {
    case opening, middlegame, endgame

    init(squares: [UInt8]) {
        var pieces = 0, home = 0
        for (square, code) in squares.enumerated() {
            pieces += PieceCode.weight(code)
            // Knights and bishops still on their first rank mean the opening isn't over.
            if (3...4).contains(code & 7), square / 8 == (PieceCode.isWhite(code) ? 0 : 7) { home += 1 }
        }
        self = pieces <= 26 ? .endgame : home >= 4 && pieces >= 50 ? .opening : .middlegame
    }
}

/// The board bytes: 1 king, 2 queen, 3 bishop, 4 knight, 5 rook, 6 pawn, +8 for Black.
enum PieceCode {
    static func isWhite(_ code: UInt8) -> Bool { code & 8 == 0 }
    /// Material without pawns and kings.
    static func weight(_ code: UInt8) -> Int {
        switch code & 7 {
        case 2: 9
        case 3, 4: 3
        case 5: 5
        default: 0
        }
    }
    static func value(_ code: UInt8) -> Int { code & 7 == 6 ? 1 : weight(code) }
}

/// How likely a person of a given rating is to play each move. This stands alone so it could be
/// replaced by a trained model without touching the rest.
///
/// Someone weaker weighs a move by how it looks a step or two ahead; someone stronger by how it
/// looks several steps ahead. So a move that looks good and turns out badly is a common mistake,
/// and one that looks bad from the start is a rare one.
struct HumanModel: Sendable {
    enum Tuning {
        /// Below 400 nobody is measured, but the opponent may need to play that weakly.
        static let ratings: ClosedRange<Double> = -600...2400
        /// How many plies ahead a player of 400 sees, and how much rating buys one more.
        static let sightAt400 = 0.7
        static let ratingPerPly = 330.0
        /// How blurred that horizon is, in plies.
        static let sightSpread = 0.9
        /// Win chance that feels like nothing: at 400, and the rating over which it halves.
        static let blurAt400 = 0.125
        static let blurHalving = 1100.0
        /// How strongly habits and blind spots pull, against judgement.
        static let habit = 1.0
        /// Someone clearly winning knows how to finish: from this win chance, centipawns count too,
        /// this many to the unit at 400 and at 2400.
        static let finishing = 0.93
        static let techniqueAt400 = 110.0
        static let techniqueAt2400 = 45.0
        /// Chance of any legal move at all, so nothing is ever impossible.
        static let slip = 0.0008
    }

    static func probabilities(_ position: ScoredPosition, rating: Double) -> [Double] {
        let r = min(max(rating, Tuning.ratings.lowerBound), Tuning.ratings.upperBound)
        let sight = Tuning.sightAt400 + (r - 400) / Tuning.ratingPerPly
        let blur = Tuning.blurAt400 * pow(0.5, (r - 400) / Tuning.blurHalving)
        // Blind spots fade with strength.
        let naive = 1 - (r - 400) / 2400
        let opening = position.phase == .opening
        let finishing = position.chance > Tuning.finishing
        let technique = Tuning.techniqueAt400 + (r - 400) / 2000 * (Tuning.techniqueAt2400 - Tuning.techniqueAt400)
        let logits = position.moves.map { move -> Double in
            seen(move, sight: sight) / blur + habits(move, in: position, opening: opening, naive: naive) * Tuning.habit
                + (finishing ? ScoredPosition.lead(Double(move.score)) / technique : 0)
        }
        let top = logits.max() ?? 0
        let weights = logits.map { exp($0 - top) }
        let total = weights.reduce(0, +), floor = Tuning.slip / Double(max(weights.count, 1))
        return weights.map { $0 / total * (1 - Tuning.slip) + floor }
    }

    /// The move's worth as this player judges it.
    private static func seen(_ move: ScoredPosition.Move, sight: Double) -> Double {
        var sum = 0.0, weight = 0.0
        for (depth, chance) in move.appeal.enumerated() {
            let last = depth == move.appeal.count - 1
            // Whoever sees past the search is served by its last word.
            let away = last ? min(Double(depth) - sight, 0) : Double(depth) - sight
            let w = exp(-away * away / (2 * Tuning.sightSpread * Tuning.sightSpread))
            sum += chance * w
            weight += w
        }
        return weight > 1e-9 ? sum / weight : move.appeal.last ?? 0.5
    }

    /// Pulls toward moves people like, and away from ones they overlook, in log-odds.
    private static func habits(_ move: ScoredPosition.Move, in position: ScoredPosition,
                               opening: Bool, naive: Double) -> Double {
        let kind = position.squares[move.from] & 7
        let white = position.white
        let fromFile = move.from % 8, toFile = move.to % 8
        let fromRank = white ? move.from / 8 : 7 - move.from / 8, toRank = white ? move.to / 8 : 7 - move.to / 8
        let across = abs(toFile - fromFile), up = toRank - fromRank, distance = max(across, abs(up))
        var pull = 0.0
        if move.captured != 0 { pull += 0.5 * naive + 0.2 }
        if move.givesCheck { pull += 0.5 * naive }
        // Easy to miss: long slides, above all diagonal ones, and pieces going backwards.
        if kind == 2 || kind == 3 || kind == 5, distance >= 4 { pull -= (across == abs(up) ? 0.8 : 0.4) * naive }
        if up < 0, kind != 1 { pull -= (kind == 4 ? 0.8 : 0.5) * naive }
        if opening {
            switch kind {
            case 6: pull += (3...4).contains(fromFile) ? 0.6 : (fromFile < 2 || fromFile > 5) ? -0.7 : 0
            case 3, 4:
                pull += fromRank == 0 ? 0.7 : -0.4
                if kind == 4, toFile == 0 || toFile == 7 { pull -= 0.8 }
            case 1: pull += across == 2 ? 1.2 : -1.8
            case 2: pull -= 0.4 * (1 - naive)
            case 5: pull -= 0.7
            default: break
            }
        }
        // Promoting to anything but a queen.
        if let last = move.text.utf8.dropFirst(4).first, last != 113 { pull -= 4 }
        return pull
    }
}
