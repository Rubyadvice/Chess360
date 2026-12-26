import Foundation

/// Named openings, and which one to play this time.
struct OpeningBook: Sendable {
    enum Style: String, Codable, Sendable { case classic, lively, wide }

    struct Line: Sendable {
        let name: String, family: String, style: Style
        /// Centipawns for White at the end of the line.
        let score: Int
        let moves: [String]
    }

    enum Tuning {
        /// How far to follow the book, in plies: new, casual and strong players.
        static let depth = [8, 12, 18]
        /// How willing each level's opponent is to enter a line that is worse for it, in centipawns.
        static let tolerance = [70, 80, 60]
        /// The same at full strength: only lines that cost next to nothing.
        static let strictTolerance = 25
        static let styles: [[Style: Double]] = [
            [.classic: 1.0, .lively: 0.35, .wide: 0.15],
            [.classic: 0.6, .lively: 1.0, .wide: 0.4],
            [.classic: 0.6, .lively: 0.8, .wide: 1.0]
        ]
        /// Openings from this many games back are avoided.
        static let memory = 10
        static let repeated = 0.02
    }

    /// Which openings were played lately and how those games went.
    struct Record: Codable, Equatable, Sendable {
        private(set) var recent: [String] = []
        private(set) var enjoyment: [String: Double] = [:]

        /// `enjoyment` runs from 0, a dull game, to 1, a memorable one.
        mutating func add(name: String, family: String, enjoyment value: Double) {
            recent = ([name] + recent).prefix(Tuning.memory).map { $0 }
            enjoyment[family] = enjoyment[family].map { $0 * 0.7 + value * 0.3 } ?? value
        }
    }

    let lines: [Line]

    init(lines: [Line]) { self.lines = lines }

    init(json: Data) throws {
        struct Entry: Decodable { let name, family: String; let style: Style; let score: Int; let moves: String }
        lines = try JSONDecoder().decode([Entry].self, from: json).map {
            Line(name: $0.name, family: $0.family, style: $0.style, score: $0.score,
                 moves: $0.moves.split(separator: " ").map(String.init))
        }
    }

    /// The app's own copy.
    static let shared: OpeningBook = {
        guard let url = Bundle.main.url(forResource: "Openings", withExtension: "json"),
              let data = try? Data(contentsOf: url), let book = try? OpeningBook(json: data)
        else { return OpeningBook(lines: []) }
        return book
    }()

    /// The most specific name for a game that began with these moves.
    func identify(_ played: [String]) -> Line? {
        lines.filter { $0.moves.count <= played.count && played.starts(with: $0.moves) }.max { $0.moves.count < $1.moves.count }
    }

    /// A book move for the side to move, or nil to start thinking. `family` is the opening the
    /// opponent had in mind last move; it keeps to it while it can. `strict` leaves out gambits
    /// and other lines that give something away.
    func move<R: RandomNumberGenerator>(after played: [String], tier: Int, family: String?, record: Record, strict: Bool = false,
                                        using random: inout R) -> Line? {
        guard played.count < Tuning.depth[tier] else { return nil }
        let white = played.count.isMultiple(of: 2)
        let tolerance = strict ? Tuning.strictTolerance : Tuning.tolerance[tier]
        let open = lines.filter {
            $0.moves.count > played.count && $0.moves.starts(with: played)
                && (white ? $0.score : -$0.score) >= -tolerance
        }
        guard !open.isEmpty else { return nil }
        let families = Dictionary(grouping: open, by: \.family)
        let recentFamilies = lines.isEmpty ? [] : Set(record.recent.map { $0.split(separator: ":").first.map(String.init) ?? $0 })
        func weight(_ line: Line) -> Double {
            (Tuning.styles[tier][line.style] ?? 0) * (record.recent.contains(line.name) ? Tuning.repeated : 1)
        }
        let chosen: String
        if let family, families[family] != nil {
            chosen = family
        } else {
            let options = families.keys.sorted().map { name -> (String, Double) in
                let lines = families[name]!
                let style = lines.map(weight).reduce(0, +) / Double(lines.count)
                let taste = 0.6 + 0.8 * (record.enjoyment[name] ?? 0.5)
                // A family with many lines is a bigger subject, but not in proportion.
                let breadth = pow(Double(lines.count), 0.35)
                return (name, style * taste * breadth * (recentFamilies.contains(name) ? 0.15 : 1))
            }
            guard let pick = options.weighted(using: &random) else { return nil }
            chosen = pick
        }
        return families[chosen]!.map { ($0, weight($0)) }.weighted(using: &random)
    }
}

extension Array {
    /// One element, chosen in proportion to its weight.
    func weighted<T, R: RandomNumberGenerator>(using random: inout R) -> T? where Element == (T, Double) {
        let total = reduce(0) { $0 + Swift.max($1.1, 0) }
        guard total > 0 else { return first?.0 }
        var roll = Double.random(in: 0..<total, using: &random)
        for (item, weight) in self {
            roll -= Swift.max(weight, 0)
            if roll < 0 { return item }
        }
        return last?.0
    }
}
