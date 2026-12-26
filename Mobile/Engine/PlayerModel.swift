import Foundation

/// What the app believes about the player's strength: one rating each for the opening, the
/// middlegame and the endgame, with how sure it is of each. Every move is weighed by how likely
/// it would be from players of each rating (see HumanModel). Results are kept apart: they set how
/// hard the opponent plays against that rating, so games come out even whoever the player is.
/// It stays on the device.
struct PlayerModel: Codable, Equatable, Sendable {
    enum Tuning {
        static let ratings = Array(stride(from: 400.0, through: 2400, by: 100))
        static let startRating = 900.0
        static let startSpread = 420.0
        /// How far off a rating the player gives may be: sites and federations differ by this much.
        static let knownSpread = 150.0
        /// Moves in one game aren't independent evidence.
        static let moveWeight = 0.75
        /// How much a move in one phase says about the others.
        static let shared = 0.45
        /// A mistake counts this much if it was played quickly.
        static let hastyWeight = 0.35
        /// Quicker than this share of the player's usual time is quick.
        static let hasty = 0.45
        /// Win chance lost that makes a move a mistake.
        static let mistake = 0.08
        /// The opponent's nominal strength against the player's estimate, to begin with and at most.
        /// It starts below because the opponent also looks before it moves: played level on paper,
        /// it won well over half its games against simulated people.
        static let startEdge = -640.0
        static let edgeLimits = -1200.0...500.0
        /// The same for a player who gave their rating. Simulated careers settled lower for weaker
        /// players and higher for stronger ones.
        static func startEdge(knowing rating: Double) -> Double { -750 + 0.27 * (rating - 600) }
        /// How far one result moves it: early on, and once settled.
        static let firstStep = 260.0
        static let step = 100.0
        /// The score to aim for, new players a little higher.
        static let targetScore = 0.5
        static let targetScoreForNew = 0.58
        /// Between games the belief loosens by this much, so it can follow a player who improves.
        static let drift = 35.0
    }

    /// One move's evidence: log-likelihood by rating.
    struct Evidence: Codable, Equatable, Sendable {
        let ply: Int
        let phase: GamePhase
        let support: [Double]
        let seconds: Double?
    }

    /// Log-belief by phase and rating, from finished games.
    private var belief: [[Double]]
    /// The game in progress; taken-back moves are removed.
    private(set) var evidence: [Evidence] = []
    private(set) var games = 0
    /// How far above the player's rating the opponent plays.
    private(set) var edge = Tuning.startEdge
    /// The Elo the player gave, if they did. Only where learning started from: play moves on from it.
    private(set) var knownRating: Int?

    init() { belief = Self.belief(around: Tuning.startRating, spread: Tuning.startSpread) }

    init(knownRating: Int) {
        let rating = min(max(Double(knownRating), Tuning.ratings.first!), Tuning.ratings.last!)
        belief = Self.belief(around: rating, spread: Tuning.knownSpread)
        edge = Tuning.startEdge(knowing: rating)
        self.knownRating = knownRating
    }

    private static func belief(around rating: Double, spread: Double) -> [[Double]] {
        Array(repeating: Tuning.ratings.map { -pow(($0 - rating) / spread, 2) / 2 }, count: GamePhase.allCases.count)
    }

    /// Starts over from a rating the player gives. The same one again changes nothing, and taking
    /// it away keeps what has been learned.
    mutating func setKnownRating(_ rating: Int?) {
        guard rating != knownRating else { return }
        if let rating { self = PlayerModel(knownRating: rating) } else { knownRating = nil }
    }

    struct Estimate: Equatable, Sendable { let rating: Double, spread: Double }

    func estimate(_ phase: GamePhase) -> Estimate { Self.summary(posterior(phase)) }

    /// All phases together.
    var overall: Estimate {
        let all = GamePhase.allCases.map(estimate)
        return Estimate(rating: all.map(\.rating).reduce(0, +) / Double(all.count),
                        spread: all.map(\.spread).reduce(0, +) / Double(all.count))
    }

    /// Learns from a move the player chose, `seconds` being the time they took (nil if unknown).
    mutating func observe(_ text: String, in position: ScoredPosition, ply: Int, seconds: Double?) {
        guard position.moves.count > 1, let index = position.moves.firstIndex(where: { $0.text == text }) else { return }
        var weight = Tuning.moveWeight
        let lost = position.chance - position.moves[index].chance
        let times = evidence.compactMap(\.seconds).sorted()
        if lost > Tuning.mistake, let seconds, times.count >= 5, seconds < times[times.count / 2] * Tuning.hasty {
            weight *= Tuning.hastyWeight
        }
        let support = Tuning.ratings.map { log(HumanModel.probabilities(position, rating: $0)[index]) * weight }
        forget(from: ply)
        evidence.append(Evidence(ply: ply, phase: position.phase, support: support, seconds: seconds))
    }

    /// Drops moves that were taken back.
    mutating func forget(from ply: Int) { evidence.removeAll { $0.ply >= ply } }

    /// Closes the game. `score` is the player's: 1, ½ or 0; nil if it was abandoned or wasn't a
    /// fair test.
    mutating func finish(score: Double?) {
        guard !evidence.isEmpty else { return }
        let next = GamePhase.allCases.map(posterior)
        if let score, evidence.count >= 8 {
            let target = overall.rating < 800 ? Tuning.targetScoreForNew : Tuning.targetScore
            let step = max(Tuning.firstStep / pow(Double(games + 1), 0.5), Tuning.step)
            edge = min(max(edge + step * (score - target), Tuning.edgeLimits.lowerBound), Tuning.edgeLimits.upperBound)
        }
        belief = next.map(Self.loosened)
        evidence = []
        games += 1
    }

    mutating func abandon() { finish(score: nil) }

    private func posterior(_ phase: GamePhase) -> [Double] {
        var sum = belief[phase.rawValue]
        for move in evidence {
            let share = move.phase == phase ? 1 : Tuning.shared
            for i in sum.indices { sum[i] += move.support[i] * share }
        }
        let top = sum.max() ?? 0
        return sum.map { $0 - top }
    }

    private static func summary(_ log: [Double]) -> Estimate {
        let weights = log.map { exp($0) }, total = weights.reduce(0, +)
        let mean = zip(weights, Tuning.ratings).map(*).reduce(0, +) / total
        let variance = zip(weights, Tuning.ratings).map { $0 * ($1 - mean) * ($1 - mean) }.reduce(0, +) / total
        return Estimate(rating: mean, spread: variance.squareRoot())
    }

    private static func loosened(_ log: [Double]) -> [Double] {
        let weights = log.map { exp($0) }
        let blurred = Tuning.ratings.map { centre in
            zip(weights, Tuning.ratings).map { $0 * exp(-pow(($1 - centre) / (Tuning.drift + 45), 2) / 2) }.reduce(0, +)
        }
        let top = blurred.max() ?? 1
        return blurred.map { Foundation.log(max($0 / top, 1e-12)) }
    }
}
