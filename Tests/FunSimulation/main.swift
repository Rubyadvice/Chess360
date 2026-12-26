// Plays the fun opponent against simulated people, to check and tune it without a phone.
//
//   Tests/run-fun-simulation.sh calibrate           how often simulated people go wrong, by rating
//   Tests/run-fun-simulation.sh play [games] [rating ...]
//   Tests/run-fun-simulation.sh draws [games]       how drawn games ran out of play
//   Tests/run-fun-simulation.sh shuffles [games]    moves without a point, with and without the rule
//   Tests/run-fun-simulation.sh collapses [games]   games where it fell to pieces, before and after the fix
//   Tests/run-fun-simulation.sh review <file>       the opponent's moves in a game saved from the app
//   Tests/run-fun-simulation.sh known [careers]     first games with and without giving an Elo
//   Tests/run-fun-simulation.sh strength [games] [seconds]   Full Strength against the other levels
//   Tests/run-fun-simulation.sh gifts [games]       every deliberate mistake, to read by eye
//
// The simulated people come from the same HumanModel the opponent uses to understand you. So
// this checks that the machinery works together; it can't show that the model is right about
// real people.
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
let book = try OpeningBook(json: Data(contentsOf: URL(fileURLWithPath: arguments[0])))
let mode = arguments.count > 1 ? arguments[1] : "play"
let effort = 0.09

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func with<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&value) } }
}

/// Uses a third of the cores, so the machine stays usable.
func parallel(_ count: Int, _ body: @escaping @Sendable (Int) -> Void) {
    let next = Box(0)
    DispatchQueue.concurrentPerform(iterations: max(ProcessInfo.processInfo.activeProcessorCount / 3, 1)) { _ in
        while true {
            let i = next.with { n -> Int in n += 1; return n - 1 }
            if i >= count { return }
            autoreleasepool { body(i) }
        }
    }
}

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed &+ 1) &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

func mean(_ list: [Double]) -> Double { list.isEmpty ? .nan : list.reduce(0, +) / Double(list.count) }
func percent(_ x: Double) -> String { String(format: "%3.0f%%", x * 100) }
/// The app's rules don't end a game for repetition or few pieces, so the simulation does.
func isDead(_ core: MobileChessCore, _ position: ScoredPosition?) -> Bool {
    if core.moveCount >= 260 || (position?.occurrences ?? 0) >= 3 { return true }
    let pieces = Array(core.squares).filter { $0 & 7 > 1 }
    return pieces.isEmpty || (pieces.count == 1 && (3...4).contains(pieces[0] & 7))
}

/// Full Strength against the adapting opponent set to its limit, and against Advanced.
func strength(games: Int, seconds: Double) {
    let rivals: [(String, FunDirector.Levels)] = [
        ("limit of Matches You", .init(opponent: 2400, player: 2400)),
        ("Advanced", .init(opponent: 1700 + PlayerModel.Tuning.startEdge, player: 1700))
    ]
    let scores = Box([String: [Double]]())
    parallel(rivals.count * games) { i in
        let (name, levels) = rivals[i % rivals.count], strongIsWhite = (i / rivals.count).isMultiple(of: 2)
        var random = Seeded(i)
        let core = MobileChessCore(variant: 0), director = FunDirector(book: book)
        var memory = FunDirector.Memory(), dead = false
        while core.result == "*" {
            if isDead(core, core.candidateMoves(after: [], nodes: 1000).map(ScoredPosition.init)) { dead = true; break }
            let decision = core.whiteToMove == strongIsWhite
                ? director.strongest(in: core, memory: .init(), record: .init(), seconds: seconds, using: &random)
                : director.choose(in: core, memory: memory, record: .init(), levels: { _ in levels }, using: &random)
            guard let decision else { break }
            if core.whiteToMove != strongIsWhite {
                if let gift = decision.gift { memory.gifts.append(gift) }
                memory.losses[core.moveCount] = decision.loss
                memory.standing = decision.standing
            }
            _ = core.play(decision.move)
        }
        let score = dead || core.result == "1/2-1/2" ? 0.5 : (core.result == "1-0") == strongIsWhite ? 1.0 : 0
        scores.with { $0[name, default: []].append(score) }
    }
    for (name, list) in scores.with({ $0 }).sorted(by: { $0.key < $1.key }) {
        let count = { (score: Double) in list.filter { $0 == score }.count }
        print("against \(name): \(count(1)) won, \(count(0.5)) drawn, \(count(0)) lost  (\(percent(mean(list))), \(seconds) s a move)")
    }
}

func calibrate() {
    let ratings = [600.0, 850, 1250, 1600, 2050, 2400], games = 8
    typealias Loss = (lost: Double, move: Int, level: Bool)
    let losses = Box([Double: [Loss]]())
    parallel(ratings.count * games) { i in
        let rating = ratings[i % ratings.count]
        var random = Seeded(i)
        let core = MobileChessCore(variant: 0)
        var mine: [Loss] = []
        while core.result == "*", let view = core.candidateMoves(after: [], nodes: 12_000) {
            let position = ScoredPosition(view)
            if isDead(core, position) { break }
            let odds = HumanModel.probabilities(position, rating: rating)
            let pick = zip(position.moves, odds).map { ($0, $1) }.weighted(using: &random)!
            if position.moves.count > 1, position.moves[0].mate == 0 {
                mine.append((Double(min(position.moves[0].score - pick.score, 1000)), core.moveCount / 2 + 1, abs(position.moves[0].score) < 200))
            }
            _ = core.play(pick.text)
        }
        losses.with { $0[rating, default: []] += mine }
    }
    print("rating  avg loss  blunders(100+)  level positions  moves 1-10")
    for rating in ratings {
        let all = losses.with { $0[rating] ?? [] }
        func rate(_ list: [Loss]) -> String { percent(mean(list.map { $0.lost >= 100 ? 1 : 0 })) }
        print(String(format: "%6.0f  %8.1f", rating, mean(all.map(\.lost))), "       ", rate(all), "          ",
              rate(all.filter(\.level)), "         ", rate(all.filter { $0.move <= 10 }))
    }
    print("published (blitz): 850: 85.6, 25%.  1250: level 15%.  2050: level 9%.  all ratings, moves 1-10: 28.8, 7%")
}

struct GameReport {
    var rating = 0.0, index = 0, score = 0.5, plies = 0, mate = false, leads = 0
    var estimate = 0.0, opening = "", openings: [String] = [], gifts: [(gift: FunDirector.Memory.Gift, fen: String, found: Bool)] = []
    var losses: [Int] = [], streak = "", stood = 3000
    var quiet = 0, aimless: [String] = [], back: [String] = []
    var edge = 0.0, ending = "", trace: [String] = []
}

/// The position, what would have been best, and how the gift can be taken.
func describe(_ core: MobileChessCore, _ move: String) -> String {
    let game = core.gameData(withWhiteHuman: true, blackHuman: false)
        .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    let best = core.candidateMoves(after: [], nodes: 100_000)?.moves.first?.move ?? "?"
    let answer = core.candidateMoves(after: [move], nodes: 100_000)?.moves.first?.line.prefix(4).joined(separator: " ") ?? "?"
    return "\(game?["Position"] as? String ?? "?") | played \(move), best \(best) | then \(answer)"
}

/// One simulated person playing a run of games in a row.
func career(rating: Double, games: Int, seed: Int, known: Int? = nil) -> [GameReport] {
    var random = Seeded(seed), model = known.map(PlayerModel.init(knownRating:)) ?? PlayerModel(), record = OpeningBook.Record(), reports: [GameReport] = []
    let director = FunDirector(book: book, effort: effort)
    for index in 0..<games {
        let core = MobileChessCore(variant: 0), playerWhite = (index + seed).isMultiple(of: 2)
        var memory = FunDirector.Memory(), report = GameReport(rating: rating, index: index)
        while core.result == "*" {
            if core.moveCount % 8 == 0 {
                let letters = Array(core.squares).map { code -> Character in
                    let c = Array("·KQBNRP·")[Int(code & 7)]
                    return code & 8 == 0 ? c : Character(c.lowercased())
                }
                report.trace.append(String(letters.filter { $0 != "·" }.sorted()))
            }
            if core.whiteToMove == playerWhite {
                guard let view = core.candidateMoves(after: [], nodes: 12_000) else { break }
                let position = ScoredPosition(view)
                if isDead(core, position) { break }
                let odds = HumanModel.probabilities(position, rating: rating)
                var pick = zip(position.moves, odds).map { ($0, $1) }.weighted(using: &random)!
                // People know some theory: stronger players more, and further.
                let played = core.moveNotations
                if Double(played.count) < rating / 120, Double.random(in: 0...1, using: &random) < 0.8 {
                    let known = book.lines.filter { $0.moves.count > played.count && $0.moves.starts(with: played) }.map { $0.moves[played.count] }
                    if let next = known.randomElement(using: &random), let move = position.moves.first(where: { $0.text == next }) { pick = move }
                }
                if let gift = report.gifts.last, gift.gift.ply == core.moveCount - 1 {
                    report.gifts[report.gifts.count - 1].found = pick.chance >= position.chance - 0.4 * gift.gift.amount
                }
                model.observe(pick.text, in: position, ply: core.moveCount, seconds: Double.random(in: 2...20, using: &random))
                _ = core.play(pick.text)
            } else {
                if isDead(core, nil) { break }
                let current = model
                let decision = director.choose(in: core, memory: memory, record: record, levels: { phase in
                    let estimate = current.estimate(phase).rating
                    return FunDirector.Levels(opponent: estimate + current.edge, player: estimate)
                }, using: &random)
                guard let decision else { break }
                if let family = decision.family { memory.family = family }
                if let gift = decision.gift {
                    memory.gifts.append(gift)
                    report.gifts.append((gift, describe(core, gift.move), false))
                }
                if let chance = decision.playerChance { memory.course[core.moveCount] = chance }
                memory.losses[core.moveCount] = decision.loss
                memory.standing = decision.standing
                // Losses as a separate search sees them, leaving out lost games ending in mate.
                if let view = core.candidateMoves(after: [], nodes: 25_000) {
                    let position = ScoredPosition(view)
                    if let i = position.moves.firstIndex(where: { $0.text == decision.move }) {
                        let mated = position.moves[i].mate < 0
                        let loss = mated && position.chance < 0.14 ? 0
                            : max(min(position.moves[0].score, report.stood + 50, 3000) - max(position.moves[i].score, -3000), 0)
                        report.stood = max(min(position.moves[i].score, 3000), -3000)
                        report.losses.append(position.chance > 0.9 ? 0 : loss)
                        if report.streak.isEmpty, report.losses.suffix(5).filter({ $0 >= 200 }).count >= 2, loss >= 200 {
                            report.streak = "\(report.losses.suffix(5)) " + describe(core, decision.move)
                        }
                    }
                }
                // Quiet moves that do nothing, and pieces that step away and straight back.
                if decision.family == nil, let view = core.candidateMoves(after: [], nodes: 12_000) {
                    let position = ScoredPosition(view), purpose = Purpose(position, played: core.moveNotations)
                    // Only where there was a choice of sensible moves with a point.
                    let choices = position.moves.indices.filter { !purpose.isAimless($0) && position.moves[0].score - position.moves[$0].score < 150 }.count
                    if choices >= 3, let index = position.moves.firstIndex(where: { $0.text == decision.move }) {
                        report.quiet += 1
                        if purpose.isAimless(index) { report.aimless.append(describe(core, decision.move)) }
                        if purpose.goesBack(index) { report.back.append(describe(core, decision.move)) }
                    }
                }
                _ = core.play(decision.move)
            }
        }
        let result = core.result
        report.mate = result == "1-0" || result == "0-1"
        report.score = report.mate ? ((result == "1-0") == playerWhite ? 1 : 0) : 0.5
        report.plies = core.moveCount
        if !report.mate {
            let last = core.candidateMoves(after: [], nodes: 1000)
            guard last != nil else { fatalError("no moves found after " + core.moveNotations.joined(separator: " ")) }
            report.ending = result != "*" ? "stalemate or rule" : core.moveCount >= 260 ? "too long"
                : (last?.occurrences ?? 0) >= 3 ? "repetition" : "other"
        }
        report.leads = memory.leadChanges
        let line = book.identify(core.moveNotations)
        report.opening = line?.name ?? "—"
        report.openings = record.recent
        if let line {
            record.add(name: line.name, family: line.family,
                       enjoyment: memory.enjoyment(playerScore: report.score, plies: report.plies))
        }
        model.finish(score: report.score)
        report.edge = model.edge
        report.estimate = model.overall.rating
        reports.append(report)
    }
    return reports
}

/// The first three games of players who don't give their Elo, who do, and who give one that's
/// 250 too high (a generous site).
func known(careers: Int) {
    let ratings = [600.0, 900, 1200, 1700, 2100]
    let kinds: [(String, Double?)] = [("no Elo", nil), ("true Elo", 0), ("250 too high", 250)]
    let all = Box([String: [GameReport]]())
    parallel(ratings.count * kinds.count * careers) { i in
        let rating = ratings[i % ratings.count], (name, error) = kinds[i / ratings.count % kinds.count]
        let reports = career(rating: rating, games: 3, seed: 900 + i, known: error.map { Int(rating + $0) })
        all.with { $0["\(Int(rating)) \(name)", default: []] += reports }
    }
    print("rating, start        player score  estimate off after game 1, 3   edge after 3")
    for rating in ratings {
        for (name, _) in kinds {
            let mine = all.with { $0["\(Int(rating)) \(name)"] ?? [] }
            let off = { (game: Int) in mean(mine.filter { $0.index == game }.map { abs($0.estimate - rating) }) }
            print("\(Int(rating)) \(name)".padding(toLength: 22, withPad: " ", startingAt: 0), percent(mean(mine.map(\.score))),
                  String(format: "        %4.0f, %4.0f                   %+.0f", off(0), off(2), mean(mine.filter { $0.index == 2 }.map(\.edge))))
        }
    }
}

func play(games: Int, ratings: [Double]) {
    let run = 10, careers = max(games / run / ratings.count, 1) * ratings.count
    let all = Box([GameReport]())
    let started = Date()
    parallel(careers) { i in
        let reports = career(rating: ratings[i % ratings.count], games: run, seed: i)
        all.with { $0 += reports }
    }
    let reports = all.with { $0 }
    print("rating  games  player score  win/draw/loss   mates  lead change  moves  gifts  found  error after 5, 10     edge")
    for rating in ratings {
        let mine = reports.filter { $0.rating == rating }
        let settled = mine.filter { $0.index >= 3 }
        func share(_ list: [GameReport], _ test: (GameReport) -> Bool) -> String { percent(mean(list.map { test($0) ? 1 : 0 })) }
        let gifts = mine.flatMap(\.gifts)
        let fifth = mine.filter { $0.index == 4 }.map { $0.estimate - rating }, end = mine.filter { $0.index == run - 1 }.map { $0.estimate - rating }
        print(String(format: "%6.0f  %5d", rating, mine.count), "       ", percent(mean(settled.map(\.score))), " ",
              share(settled) { $0.score == 1 }, share(settled) { $0.score == 0.5 }, share(settled) { $0.score == 0 }, " ",
              share(mine, \.mate), "      ", share(mine) { $0.leads > 0 },
              String(format: "  %5.0f  %5.1f ", mean(mine.map { Double($0.plies) / 2 }), Double(gifts.count) / Double(mine.count)),
              percent(mean(gifts.map { $0.found ? 1 : 0 })), String(format: "  %+.0f (±%.0f), %+.0f  %+.0f", mean(fifth), mean(fifth.map(abs)), mean(end), mean(mine.filter { $0.index == run - 1 }.map(\.edge))))
    }
    let named = reports.filter { $0.opening != "—" }
    print("openings repeated within 10 games:", percent(mean(named.map { $0.openings.contains($0.opening) ? 1 : 0 })),
          " different openings:", Set(named.map(\.opening)).count, "of", named.count, "games")
    print("draws:", Dictionary(grouping: reports.filter { !$0.mate }, by: \.ending).mapValues(\.count))
    print(String(format: "%d games in %.0f s", reports.count, Date().timeIntervalSince(started)))
}

/// Moves without a point, with the rule against them off and on.
func shuffles(games: Int) {
    for wanted in [false, true] {
        FunDirector.wantsPurpose = wanted
        let all = Box([GameReport]())
        parallel(games / 5) { i in
            let reports = career(rating: [700.0, 1100, 1600][i % 3], games: 5, seed: 300 + i)
            all.with { $0 += reports }
        }
        let reports = all.with { $0 }
        print(wanted ? "WITH the rule:" : "WITHOUT the rule:", reports.count, "games")
        for rating in [700.0, 1100, 1600] {
            let mine = reports.filter { $0.rating == rating }, all = Double(mine.map(\.quiet).reduce(0, +))
            print(String(format: "  %4.0f  aimless %4.1f%% of moves, %.1f a game;  straight back %.2f a game", rating,
                         100 * Double(mine.flatMap(\.aimless).count) / all, mean(mine.map { Double($0.aimless.count) }),
                         mean(mine.map { Double($0.back.count) })))
        }
        for line in reports.flatMap(\.back).prefix(8) { print("  back   ", line) }
        for line in reports.flatMap(\.aimless).enumerated().filter({ $0.offset % 25 == 0 }).prefix(12) { print("  aimless", line.element) }
    }
}

/// A game saved from the app: what the opponent thought of each move it played, for looking into
/// moves that felt wrong.
/// With a range of moves, also what it would play there now, several times over.
func review(_ path: String, _ range: ClosedRange<Int>?) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let game = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
    let moves = (game["Moves"] as? String ?? "").split(separator: "\n").map { $0.lowercased() }
    let computerWhite = game["WhiteType"] as? String == "program", core = MobileChessCore(variant: 0)
    var memory = FunDirector.Memory(), random = Seeded(1)
    let director = FunDirector(book: OpeningBook(lines: []))
    print("move   eval  lost(cp)  best   lost  likely before > after the rule against pointless moves (at 600)")
    for (ply, move) in moves.enumerated() {
        if core.whiteToMove == computerWhite, let view = core.candidateMoves(after: [], nodes: FunDirector.Tuning.nodes) {
            let position = ScoredPosition(view), purpose = Purpose(position, played: core.moveNotations)
            let odds = HumanModel.probabilities(position, rating: 600)
            let kept = odds.indices.map { odds[$0] * exp(-purpose.objection(to: $0)) }, total = kept.reduce(0, +)
            if let i = position.moves.firstIndex(where: { $0.text == move }) {
                if let range, range.contains(ply / 2 + 1) {
                    var tally: [String: Int] = [:]
                    for _ in 0..<8 {
                        if let now = director.choose(in: core, memory: memory, record: .init(), levels: { _ in .init(opponent: 100, player: 700) }, using: &random)?.move {
                            tally[now, default: 0] += 1
                        }
                    }
                    let now = tally.sorted { $0.value > $1.value }.map { choice in
                        let score = position.moves.first { $0.text == choice.key }?.score ?? 0
                        return "\(choice.key)×\(choice.value) (−\(position.moves[0].score - score))"
                    }
                    print("       now:", now.joined(separator: "  "))
                }
                let par = min(position.moves[0].score, (memory.standing ?? 3000) + 50)
                memory.losses[ply] = max(par - position.moves[i].score, 0)
                memory.standing = position.moves[i].score
                print(String(format: "%2d %@ %5d %5d  %@  %4.2f  %5.1f%% > %5.1f%%  %@%@", ply / 2 + 1, move, position.moves[0].score,
                             position.moves[0].score - position.moves[i].score, position.moves[0].text, position.chance - position.moves[i].chance,
                             odds[i] * 100, kept[i] / total * 100, purpose.isAimless(i) ? "aimless " : "", purpose.goesBack(i) ? "straight back" : ""))
            }
        }
        guard core.play(move) else { print("can't play", move); return }
    }
}

/// Games where the opponent fell to pieces: two or more clear losses within five of its moves.
func collapses(games: Int) {
    for wanted in [false, true] {
        FunDirector.holdsTogether = wanted
        let all = Box([GameReport]())
        parallel(games / 5) { i in
            let reports = career(rating: [600.0, 900, 1400][i % 3], games: 5, seed: 700 + i)
            all.with { $0 += reports }
        }
        let reports = all.with { $0 }
        print(wanted ? "HOLDING TOGETHER:" : "BEFORE:", reports.count, "games")
        for rating in [600.0, 900, 1400] {
            let mine = reports.filter { $0.rating == rating }
            print(String(format: "  %4.0f  fell to pieces in %3.0f%% of games;  losses of 200+: %.1f a game, 500+: %.1f a game", rating,
                         100 * mean(mine.map { $0.streak.isEmpty ? 0 : 1 }), mean(mine.map { Double($0.losses.filter { $0 >= 200 }.count) }),
                         mean(mine.map { Double($0.losses.filter { $0 >= 500 }.count) })))
        }
        for line in reports.map(\.streak).filter({ !$0.isEmpty }).prefix(6) { print("   ", line) }
    }
}

func gifts(games: Int) {
    let all = Box([GameReport]())
    parallel(games / 5) { i in
        let reports = career(rating: [700.0, 1100, 1600][i % 3], games: 5, seed: 900 + i)
        all.with { $0 += reports }
    }
    for report in all.with({ $0 }).sorted(by: { $0.rating < $1.rating }) {
        for (gift, moves, found) in report.gifts {
            print(String(format: "%.0f | gave %.2f%@ | findable %.2f %@ |", report.rating, gift.amount, gift.sacrifice ? " (took an offer)" : "",
                         gift.findable, found ? "found" : "missed"), moves)
        }
    }
}

func draws(games: Int) {
    let all = Box([GameReport]())
    parallel(games / 5) { i in
        let reports = career(rating: [700.0, 1100, 1600][i % 3], games: 5, seed: 500 + i)
        all.with { $0 += reports }
    }
    for report in all.with({ $0 }) where !report.mate {
        print(Int(report.rating), report.ending, "after", report.plies, report.trace.suffix(9).joined(separator: " > "))
    }
}

switch mode {
case "draws": draws(games: arguments.count > 2 ? Int(arguments[2])! : 40)
case "known": known(careers: arguments.count > 2 ? Int(arguments[2])! : 12)
case "strength": strength(games: arguments.dropFirst(2).first.flatMap { Int($0) } ?? 12,
                          seconds: arguments.dropFirst(3).first.flatMap { Double($0) } ?? 0.3)
case "review":
    let range = arguments.dropFirst(3).compactMap { Int($0) }
    try review(arguments[2], range.count == 2 ? range[0]...range[1] : nil)
case "collapses": collapses(games: arguments.count > 2 ? Int(arguments[2])! : 30)
case "shuffles": shuffles(games: arguments.count > 2 ? Int(arguments[2])! : 30)
case "calibrate": calibrate()
case "gifts": gifts(games: arguments.count > 2 ? Int(arguments[2])! : 50)
default:
    let ratings = arguments.dropFirst(3).compactMap(Double.init)
    play(games: arguments.count > 2 ? Int(arguments[2])! : 240, ratings: ratings.isEmpty ? [600, 900, 1200, 1600, 2000] : ratings)
}
