import Foundation

/// Chooses the opponent's moves for an enjoyable game rather than the best result.
///
/// 1. See: score every legal move. 2. Be human: how likely is each from someone at the target
/// level? 3. Imagine the reply: what would the player get to do next, and would they find it?
/// 4. Score the fun. 5. Choose at random among the good options, in proportion.
struct FunDirector: Sendable {
    enum Tuning {
        /// Nodes for the first look, and for each reply looked into.
        static let nodes = 260_000
        /// How long the Full Strength opponent may think about one move.
        static let fullStrengthSeconds = 5.0
        static let replyNodes = 45_000
        /// Moves drawn from what a person might play, to choose the most fun among.
        static let draws = 7
        /// Rating bands: new below the first, strong from the second.
        static let tiers = [800.0, 1400.0]

        // Mistakes. Amounts are win chance, 0...1.
        /// Below this a mistake is an ordinary slip, made as often as a person would: new, casual
        /// and strong players.
        static let clear = [0.21, 0.15, 0.15]
        static let largestGift = [0.48, 0.34, 0.34]
        /// From well ahead it may give more: enough to hand the lead over, down to this chance.
        static let handover = 0.32
        /// How much may be given away in one game: new, casual and strong players.
        static let budget = [3.2, 2.6, 1.6]
        /// Plies between gifts: eight moves.
        static let giftSpacing = 16
        /// A gift should be findable, but not certain to be found.
        static let findable = 0.65
        static let findableSpread = 0.35
        static let gift = 6.0
        /// What giving away a whole game would cost, when there's no reason to.
        static let giftCost = 3.0
        /// When it's time to give something back, this many natural slips are looked at specially,
        /// each at least this likely from a person and counted as this many draws.
        static let slips = 3
        static let natural = 0.003
        static let slipDraws = 0.4
        /// Against players from here up, one-move losses are out of character: anything this much
        /// worse after a single reply, or moving a piece to where it's simply taken.
        static let noBlundersFrom = 800.0
        static let blunder = 0.16
        /// Centipawns a piece may lose where it lands, against those players and against anyone.
        static let throwaway = 180
        static let neverThrowaway = 280

        /// Against a quiet move that does nothing, and one that goes straight back, in log-odds.
        static let aimless = 3.0
        static let backAgain = 4.0
        /// How many of its own moves it remembers for that.
        static let recall = 6
        /// Centipawns by which such a move must beat every useful one to be worth it after all.
        static let worthIt = 40

        // Holding together. Win chances hardly move once a side is behind, so by them alone it
        // would shed one piece after another. Centipawns.
        /// What one move may lose without being a gift, for an opponent as strong as the player
        /// and for one `weaker` rating points below; and the same when already behind.
        static let slack = 130.0...330.0
        static let slackBehind = 220.0...420.0
        static let weaker = 600.0
        /// How far past that it goes on, as a multiple.
        static let weakest = 2.0
        /// Below this win chance it is behind.
        static let behind = 0.35
        /// Recent losses come off that, over this many plies, down to this.
        static let recovery = 6
        /// Level or ahead, and with less than this lost lately, only the win chances above count.
        static let shaken = 200
        /// Less than a piece, so however long this goes on it isn't shedding pieces.
        static let leastSlack = 80.0...160.0
        /// The most a gift may cost, and what nobody leaves to be taken by the very next move.
        static let dearestGift = 520
        static let plainToSee = 300
        /// As a gift, one piece may be left hanging: up to a rook for new players, a knight or
        /// bishop for casual ones. Never a queen.
        static let plainGift = [620, 480, 300]
        /// Standing better than this much over its last move, it was given a chance. New and casual
        /// opponents may overlook one, if they end up no worse than `missed` for it.
        static let windfall = 50
        static let missed = 100
        /// Well ahead it may be careless, as long as it stays this far ahead.
        static let comfortable = 0.75

        // What makes a move fun, in log-odds.
        static let acceptSacrifice = 3.0
        static let findableMate = 3.0
        static let hopelessDelay = 1.0
        static let livelyEndgame = 0.35
        static let repetition = 3.0
        /// Longest mate worth leaving open, in moves.
        static let mateWithin = [2, 3, 5]
        /// The player is winning when their win chance passes this.
        static let winning = 0.86
    }

    /// What the opponent remembers during one game.
    struct Memory: Codable, Equatable, Sendable {
        struct Gift: Codable, Equatable, Sendable {
            let ply: Int, amount: Double, move: String, sacrifice: Bool
            /// How likely the player was thought to be to find the answer.
            let findable: Double
        }
        var gifts: [Gift] = []
        var family: String?
        /// The player's win chance after each of the opponent's moves, by ply.
        var course: [Int: Double] = [:]
        /// What each of the opponent's moves cost it, in centipawns, by ply.
        var losses: [Int: Int] = [:]
        /// How the opponent stood after its last move, in centipawns.
        var standing: Int?
        /// The result has been learned from; a game is only counted once.
        var settled = false

        var spent: Double { gifts.map(\.amount).reduce(0, +) }

        mutating func forget(from ply: Int) {
            gifts.removeAll { $0.ply >= ply }
            course = course.filter { $0.key < ply }
            losses = losses.filter { $0.key < ply }
            standing = nil
        }

        /// Times the game changed hands: one side clearly better, then the other.
        var leadChanges: Int {
            var leader = 0, changes = 0
            for (_, chance) in course.sorted(by: { $0.key < $1.key }) {
                let now = chance > 0.62 ? 1 : chance < 0.38 ? -1 : 0
                if now != 0 {
                    if leader != 0, now != leader { changes += 1 }
                    leader = now
                }
            }
            return changes
        }

        /// How memorable the game was, from 0 to 1, for choosing openings later.
        func enjoyment(playerScore: Double, plies: Int) -> Double {
            let sacrifices = gifts.contains { $0.sacrifice } ? 0.15 : 0
            return min(0.15 + 0.2 * Double(min(leadChanges, 2)) + 0.25 * playerScore + sacrifices + (plies > 40 ? 0.1 : 0), 1)
        }
    }

    struct Decision: Sendable {
        let move: String
        /// 0, an obvious reply, to 1, a hard choice.
        let difficulty: Double
        let gift: Memory.Gift?
        let family: String?
        /// The player's win chance after the move, where known.
        let playerChance: Double?
        /// What the move cost, in centipawns: how much worse the opponent stands for it. A chance
        /// the player gave it and it missed isn't a loss.
        var loss = 0
        /// How it stands now, where known.
        var standing: Int?
    }

    /// The opponent's strength and the player's, for the phase being played.
    struct Levels: Sendable {
        let opponent: Double
        let player: Double
        var tier: Int { Tuning.tiers.firstIndex { player < $0 } ?? Tuning.tiers.count }
    }

    /// Off only to compare, in the simulation.
    nonisolated(unsafe) static var wantsPurpose = true
    nonisolated(unsafe) static var holdsTogether = true

    let book: OpeningBook
    var nodes = Tuning.nodes
    var replyNodes = Tuning.replyNodes

    init(book: OpeningBook, effort: Double = 1) {
        self.book = book
        nodes = Int(Double(Tuning.nodes) * effort)
        replyNodes = Int(Double(Tuning.replyNodes) * effort)
    }

    /// The opponent's move in `core`'s current position. Nil when it has none, or for variants
    /// the fast search doesn't play. `levels` is asked once the phase is known.
    func choose<R: RandomNumberGenerator>(in core: MobileChessCore, memory: Memory, record: OpeningBook.Record,
                                          levels: (GamePhase) -> Levels, using random: inout R) -> Decision? {
        let played = core.moveNotations
        let phase = GamePhase(squares: Array(core.squares))
        let level = levels(phase)
        // A game set up from a position has no opening.
        if core.variant == 0, core.startsNormally,
           let line = book.move(after: played, tier: level.tier, family: memory.family, record: record, using: &random),
           core.legalMoves.contains(line.moves[played.count]) {
            return Decision(move: line.moves[played.count], difficulty: 0.1, gift: nil, family: line.family, playerChance: nil)
        }
        guard let view = core.candidateMoves(after: [], nodes: nodes) else { return nil }
        let position = ScoredPosition(view)
        guard let best = position.moves.first else { return nil }
        if position.moves.count == 1 {
            return Decision(move: best.text, difficulty: 0, gift: nil, family: nil, playerChance: 1 - best.chance)
        }

        let human = HumanModel.probabilities(position, rating: level.opponent)
        let par = memory.standing.map { Double($0 + Tuning.windfall) } ?? .infinity
        let slack = slack(in: position, memory: memory, ply: played.count, level: level)
        let drawn = draw(position, human, played: played, slack: slack, par: par, level: level,
                         generous: mayGive(memory, ply: played.count) && best.chance > 0.45,
                         using: &random)
        var weighed: [(Choice, Double)] = []
        let replies = drawn.keys.sorted().compactMap { index -> (Int, ScoredPosition)? in
            core.candidateMoves(after: [position.moves[index].text], nodes: replyNodes).map { (index, ScoredPosition($0)) }
        }
        // The replies were searched a move deeper, so they have the better view of what's best.
        let chances = replies.map { index, reply in reply.moves.isEmpty ? position.moves[index].chance : 1 - reply.chance }
        let ceiling = chances.max() ?? best.chance
        let scores = replies.map { index, reply in Self.plain(reply.moves.first.map { -Double($0.score) } ?? Double(position.moves[index].score)) }
        let highest = scores.max() ?? 0
        for (((index, reply), chance), score) in zip(zip(replies, chances), scores) {
            let choice = judge(position.moves[index], chance: chance, lost: max(ceiling - chance, 0), loss: Int(max(min(highest, par) - score, 0)), standing: Int(score),
                               slack: slack, reply: reply, in: position, ply: played.count, memory: memory, level: level)
            guard let choice else { continue }
            weighed.append((choice, drawn[index]! * exp(choice.fun)))
        }
        let spread = -human.filter { $0 > 1e-6 }.map { $0 * log($0) }.reduce(0, +) / log(Double(max(human.count, 2)))
        guard let choice = weighed.weighted(using: &random) else {
            return Decision(move: best.text, difficulty: spread, gift: nil, family: nil, playerChance: 1 - best.chance)
        }
        return Decision(move: choice.move, difficulty: min(spread * 1.6, 1), gift: choice.gift, family: nil,
                        playerChance: choice.playerChance, loss: choice.loss, standing: choice.standing)
    }

    /// The Full Strength opponent: a sound opening, then the best move it can find in `seconds`.
    /// No mistakes on purpose, no presents, no adapting. `cancelled` ends the search early.
    func strongest<R: RandomNumberGenerator>(in core: MobileChessCore, memory: Memory, record: OpeningBook.Record,
                                             seconds: Double = Tuning.fullStrengthSeconds, cancelled: (() -> Bool)? = nil,
                                             using random: inout R) -> Decision? {
        let played = core.moveNotations
        if core.variant == 0, core.startsNormally,
           let line = book.move(after: played, tier: Tuning.tiers.count, family: memory.family, record: record, strict: true, using: &random),
           core.legalMoves.contains(line.moves[played.count]) {
            return Decision(move: line.moves[played.count], difficulty: 0.1, gift: nil, family: line.family, playerChance: nil)
        }
        return core.strongestMove(within: seconds, cancelled: cancelled)
            .map { Decision(move: $0, difficulty: 0, gift: nil, family: nil, playerChance: nil) }
    }

    /// Centipawns with mates brought into range.
    private static func plain(_ score: Double) -> Double { min(max(score, -3000), 3000) }

    /// What the opponent may lose with this move without it being more than a slip: no limit
    /// while things go well, little once it is behind or has just lost something.
    private func slack(in position: ScoredPosition, memory: Memory, ply: Int, level: Levels) -> Int {
        guard Self.holdsTogether else { return .max }
        let recent = memory.losses.filter { ply - $0.key <= Tuning.recovery }.map(\.value).reduce(0, +)
        if position.chance >= Tuning.behind, recent < Tuning.shaken { return .max }
        let weakness = min(max((level.player - level.opponent) / Tuning.weaker, 0), Tuning.weakest)
        func allowed(_ range: ClosedRange<Double>) -> Int { Int(range.lowerBound + weakness * (range.upperBound - range.lowerBound)) }
        if recent < Tuning.shaken { return allowed(Tuning.slackBehind) }
        return max(allowed(Tuning.slack) - recent, allowed(Tuning.leastSlack))
    }

    /// The dearest gift there may be, given the opponent's lead.
    private static func dearest(ahead: Double) -> Int { max(Tuning.dearestGift, Int(min(ahead, 1500)) + 50) }

    /// Whether losing this much is more than a slip. Letting a lost game end in mate isn't.
    private func fallsApart(loss: Int, chance: Double, slack: Int, mated: Bool, in position: ScoredPosition) -> Bool {
        if mated, 1 - position.chance > Tuning.winning { return false }
        if Self.holdsTogether, loss > Tuning.dearestGift { return true }
        return loss > slack && chance < Tuning.comfortable
    }

    private struct Choice {
        let move: String, fun: Double, gift: Memory.Gift?, playerChance: Double, loss: Int, standing: Int
    }

    /// Moves worth looking into, with how often each came up when asking what a person would play.
    /// Drawing them, rather than taking the likeliest, keeps the rare slips people really make.
    private func draw<R: RandomNumberGenerator>(_ position: ScoredPosition, _ human: [Double], played: [String], slack: Int, par: Double, level: Levels,
                                                generous: Bool, using random: inout R) -> [Int: Double] {
        var odds = human
        // Rule out what anyone would see after one reply. A piece given up for good reason is fine.
        let careful = level.player >= Tuning.noBlundersFrom
        let top = position.moves.compactMap { $0.looks.dropFirst().first }.max() ?? 0.5
        for index in odds.indices.dropFirst() where !isWinningCapture(position.moves[index], in: position) {
            let move = position.moves[index]
            let thrown = move.enPrise - PieceCode.value(move.captured) * 100
            let sound = position.chance - move.chance < Tuning.blunder / 4
            let seen = careful && top - (move.looks.dropFirst().first ?? 0) >= Tuning.blunder
            if seen || (!sound && thrown >= (careful ? Tuning.throwaway : Tuning.neverThrowaway)) { odds[index] = 0 }
        }
        if Self.holdsTogether {
            let highest = Self.plain(Double(position.moves[0].score))
            let plain = position.moves.map { Self.plain($0.scores.dropFirst().first ?? Double($0.score)) }, safest = plain.max() ?? 0
            let tooPlain = generous ? Tuning.plainGift[level.tier] : Tuning.plainToSee
            for (index, move) in position.moves.enumerated().dropFirst() {
                // A capture of something offered is weighed later, with the reply in view.
                guard !isWinningCapture(move, in: position) else { continue }
                let loss = Int(max(min(highest, par) - Self.plain(Double(move.score)), 0))
                let falls = fallsApart(loss: loss, chance: move.chance, slack: slack, mated: move.mate < 0, in: position)
                let hangs = Int(safest - plain[index]) >= tooPlain && loss >= Tuning.plainToSee / 2
                    && !(move.mate < 0 && 1 - position.chance > Tuning.winning)
                if hangs || (falls && (!generous || loss > Self.dearest(ahead: highest))) { odds[index] = 0 }
            }
        }
        if Self.wantsPurpose {
            let purpose = Purpose(position, played: played)
            for index in odds.indices { odds[index] *= exp(-purpose.objection(to: index)) }
        }
        let options = odds.enumerated().map { ($0.offset, $0.element) }
        var drawn: [Int: Double] = [:]
        for _ in 0..<Tuning.draws {
            if let index = options.weighted(using: &random) { drawn[index, default: 0] += 1 }
        }
        // Leaving a free piece alone isn't a present anyone would believe.
        let best = position.chance
        let hasFreePiece = position.moves.contains { isWinningCapture($0, in: position) && best - $0.chance < Tuning.clear[level.tier] / 2 }
        if generous, !hasFreePiece {
            let slips = odds.indices.filter { odds[$0] >= Tuning.natural && (Tuning.clear[level.tier]...largest(best, level)).contains(best - position.moves[$0].chance) }
            for index in slips.sorted(by: { odds[$0] > odds[$1] }).prefix(Tuning.slips) where drawn[index] == nil {
                drawn[index] = Tuning.slipDraws
            }
        }
        // The best move is always there to fall back on, and so is anything the player offered.
        drawn[0, default: 0] += odds[0]
        if let offer = position.moves.indices.filter({ isWinningCapture(position.moves[$0], in: position) })
            .max(by: { human[$0] < human[$1] }) { drawn[offer, default: 0] += odds[offer] }
        return drawn
    }

    private func largest(_ chance: Double, _ level: Levels) -> Double { max(Tuning.largestGift[level.tier], chance - Tuning.handover) }

    private func mayGive(_ memory: Memory, ply: Int) -> Bool {
        memory.gifts.last.map { ply - $0.ply >= Tuning.giftSpacing } ?? true
    }

    /// A capture that wins at least a piece's worth on the spot.
    private func isWinningCapture(_ move: ScoredPosition.Move, in position: ScoredPosition) -> Bool {
        PieceCode.value(move.captured) * 100 - move.enPrise >= 180
    }

    private func judge(_ move: ScoredPosition.Move, chance: Double, lost: Double, loss: Int, standing: Int, slack: Int, reply: ScoredPosition,
                       in position: ScoredPosition, ply: Int, memory: Memory, level: Levels) -> Choice? {
        var fun = 0.0
        var gift: Memory.Gift?
        let player = 1 - chance, playerWinning = 1 - position.chance > Tuning.winning
        let answers = HumanModel.probabilities(reply, rating: level.player)
        let falls = fallsApart(loss: loss, chance: chance, slack: slack, mated: (reply.moves.first?.mate ?? 0) > 0, in: position)

        if playerWinning {
            // The game is lost: leave a finish the player can find, but don't give everything away.
            if falls { return nil }
            if let mate = reply.moves.first?.mate, mate > 0 {
                let finds = zip(reply.moves, answers).filter { $0.0.mate > 0 && $0.0.mate <= mate + 1 }.map(\.1).reduce(0, +)
                fun += mate <= Tuning.mateWithin[level.tier] ? Tuning.findableMate * (0.4 + 0.6 * finds) : 0
            } else {
                fun -= Tuning.hopelessDelay
            }
        } else if falls || (lost > Tuning.clear[level.tier] && !(level.tier < 2 && loss < Tuning.missed)) {
            // How likely is the player to find a reply that keeps most of what this gives away?
            let keeps = reply.chance - 0.4 * lost
            let finds = zip(reply.moves, answers).filter { $0.0.chance >= keeps }.map(\.1).reduce(0, +)
            let offered = isWinningCapture(move, in: position)
            guard lost <= largest(position.chance, level), memory.spent + lost <= Tuning.budget[level.tier] else { return nil }
            gift = Memory.Gift(ply: ply, amount: lost, move: move.text, sacrifice: offered, findable: finds)
            if offered {
                fun += Tuning.acceptSacrifice
            } else {
                guard mayGive(memory, ply: ply) else { return nil }
                if falls, position.chance < Tuning.behind || loss > Self.dearest(ahead: Self.plain(Double(position.moves[0].score))) { return nil }
                // Give when ahead or level, not when already worse.
                let generosity = min(max((position.chance - 0.3) / 0.3, 0), 1)
                let away = (finds - Tuning.findable) / Tuning.findableSpread
                fun += Tuning.gift * generosity * min(lost / 0.3, 1.3) * exp(-away * away / 2) - lost * Tuning.giftCost
            }
        } else if isWinningCapture(move, in: position) {
            fun += Tuning.acceptSacrifice * 0.4
        }

        if !playerWinning, chance >= 0.25, reply.occurrences > 1 { fun -= Tuning.repetition }
        if !playerWinning, (0.25...0.75).contains(chance) {
            if position.phase != .opening { fun += Tuning.livelyEndgame * endgameLife(reply.squares) }
        }
        return Choice(move: move.text, fun: fun, gift: gift, playerChance: player, loss: loss, standing: standing)
    }

    /// How promising a position is for a lively ending: passed pawns to race, rooks to use, enough
    /// pawns to play for. Zero while the queens and most pieces are still on.
    private func endgameLife(_ squares: [UInt8]) -> Double {
        let pieces = squares.map(PieceCode.weight).reduce(0, +)
        guard pieces <= 34 else { return 0 }
        var files = [[Int]](repeating: [], count: 16)       // pawn ranks by colour and file
        var pawns = 0, rooks = 0
        for (square, code) in squares.enumerated() {
            if code & 7 == 5 { rooks += 1 }
            guard code & 7 == 6 else { continue }
            pawns += 1
            files[(PieceCode.isWhite(code) ? 0 : 8) + square % 8].append(square / 8)
        }
        var life = pawns >= 5 ? 0.5 : pawns <= 1 ? -2 : -0.5
        if rooks >= 2 { life += 0.4 }
        for file in 0..<8 {
            let near = max(file - 1, 0)...min(file + 1, 7)
            if let front = files[file].max(), !near.contains(where: { files[8 + $0].contains { $0 > front } }) { life += 0.6 }
            if let front = files[8 + file].min(), !near.contains(where: { files[$0].contains { $0 < front } }) { life += 0.6 }
        }
        return life
    }
}

/// Whether moves have a point a person would recognise. Judging moves only by what they gain or
/// lose makes stepping a safe rook sideways and back as good as anything else in a quiet
/// position, and nothing looks more like a machine.
struct Purpose {
    private let position: ScoredPosition
    private let useful: [Bool]
    private let back: [Bool]
    /// The best score among moves with a point.
    private let bar: Int?

    init(_ position: ScoredPosition, played: [String]) {
        self.position = position
        let board = Board(position.squares)
        useful = position.moves.map { Self.hasPoint($0, in: position, board: board) }
        // This side's latest moves, newest first.
        let mine = stride(from: 2, through: 2 * FunDirector.Tuning.recall, by: 2).filter { $0 <= played.count }
            .map { played[played.count - $0].prefix(4).lowercased() }
        back = position.moves.map { move in
            guard move.captured == 0, !position.inCheck, move.text.utf8.count == 4,
                  !board.isThreatened(move.from) else { return false }
            // How the piece came to where it stands, if that was lately.
            return mine.first { $0.hasSuffix(move.text.prefix(2)) }?.hasPrefix(move.text.dropFirst(2)) ?? false
        }
        bar = zip(position.moves, zip(useful, back)).filter { $0.1.0 && !$0.1.1 }.map(\.0.score).max()
    }

    func isAimless(_ index: Int) -> Bool { !useful[index] && !isWorthIt(index) }
    func goesBack(_ index: Int) -> Bool { back[index] && !isWorthIt(index) }

    /// In log-odds.
    func objection(to index: Int) -> Double {
        (isAimless(index) ? FunDirector.Tuning.aimless : 0) + (goesBack(index) ? FunDirector.Tuning.backAgain : 0)
    }

    /// The search sees something in it that the rules here don't.
    private func isWorthIt(_ index: Int) -> Bool {
        guard let bar else { return false }
        return position.moves[index].score >= bar + FunDirector.Tuning.worthIt
    }

    private static func hasPoint(_ move: ScoredPosition.Move, in position: ScoredPosition, board: Board) -> Bool {
        let code = position.squares[move.from], kind = code & 7
        if kind == 6 || move.captured != 0 || move.givesCheck || move.mate > 0 || position.inCheck { return true }
        if board.isThreatened(move.from) { return true }
        let fromFile = move.from % 8, toFile = move.to % 8
        if kind == 1 {
            if abs(toFile - fromFile) == 2 { return true }
            // A king walks to the middle once the big pieces are gone; before that it stays put.
            func out(_ square: Int) -> Double { max(abs(Double(square % 8) - 3.5), abs(Double(square / 8) - 3.5)) }
            return position.phase == .endgame && out(move.to) < out(move.from)
        }
        let home = PieceCode.isWhite(code) ? 0 : 7
        if kind == 3 || kind == 4, move.from / 8 == home, move.to / 8 != home { return true }
        var after = position.squares
        after[move.to] = code
        after[move.from] = 0
        let before = Set(Board.reach(from: move.from, in: position.squares)), now = Set(Board.reach(from: move.to, in: after))
        for square in now.subtracting(before) where square != move.from {
            let other = position.squares[square]
            guard other != 0 else { continue }
            if PieceCode.isWhite(other) == PieceCode.isWhite(code) {
                // Comes to the help of a piece in trouble.
                if board.isThreatened(square) { return true }
            } else if other & 7 != 1, PieceCode.value(other) > PieceCode.value(code) || !board.isGuarded(square) {
                return true
            }
        }
        if kind == 5 {
            func isOpen(_ file: Int) -> Bool {
                !(0..<8).contains { position.squares[$0 * 8 + file] & 15 == (code & 8) | 6 }
            }
            if toFile != fromFile, isOpen(toFile), !isOpen(fromFile) { return true }
        }
        func freedom(_ squares: Set<Int>, _ board: [UInt8]) -> Int { squares.filter { board[$0] == 0 }.count }
        return freedom(now, after) - freedom(before, position.squares) >= (kind == 4 ? 2 : 3)
    }

    /// Who attacks and guards what.
    struct Board {
        private let squares: [UInt8]
        private var watchers = [[UInt8]](repeating: [], count: 64)

        init(_ squares: [UInt8]) {
            self.squares = squares
            for square in 0..<64 where squares[square] != 0 {
                for target in Self.reach(from: square, in: squares) { watchers[target].append(squares[square]) }
            }
        }

        func isGuarded(_ square: Int) -> Bool {
            watchers[square].contains { PieceCode.isWhite($0) == PieceCode.isWhite(squares[square]) }
        }

        /// Attacked by something cheaper, or attacked and not guarded.
        func isThreatened(_ square: Int) -> Bool {
            let code = squares[square]
            let enemies = watchers[square].filter { PieceCode.isWhite($0) != PieceCode.isWhite(code) }
            guard !enemies.isEmpty else { return false }
            return !isGuarded(square) || enemies.contains { $0 & 7 != 1 && PieceCode.value($0) < PieceCode.value(code) }
        }

        /// Every square a piece attacks or guards, up to and including the first piece in the way.
        static func reach(from square: Int, in squares: [UInt8]) -> [Int] {
            let code = squares[square], straight = [(1, 0), (-1, 0), (0, 1), (0, -1)], slanted = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
            let steps: [(Int, Int)], slides: Bool
            switch code & 7 {
            case 1: (steps, slides) = (straight + slanted, false)
            case 2: (steps, slides) = (straight + slanted, true)
            case 3: (steps, slides) = (slanted, true)
            case 4: (steps, slides) = ([(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)], false)
            case 5: (steps, slides) = (straight, true)
            case 6: (steps, slides) = (PieceCode.isWhite(code) ? [(-1, 1), (1, 1)] : [(-1, -1), (1, -1)], false)
            default: return []
            }
            var found: [Int] = []
            for (across, up) in steps {
                var file = square % 8 + across, rank = square / 8 + up
                while (0..<8).contains(file), (0..<8).contains(rank) {
                    found.append(rank * 8 + file)
                    if !slides || squares[rank * 8 + file] != 0 { break }
                    file += across
                    rank += up
                }
            }
            return found
        }
    }
}
