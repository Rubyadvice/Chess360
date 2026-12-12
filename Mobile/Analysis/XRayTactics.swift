import Foundation

/// A line of force that passes through one piece to reach another.
struct XRayThread: Equatable, Sendable {
    enum Kind: Sendable {
        /// `through` cannot move off the line without exposing the more valuable `to`.
        case pin
        /// `through` is the more valuable piece; once it moves, `to` falls.
        case skewer
        /// `through` belongs to the attacker: moving it unmasks an attack on `to`.
        case discovered
    }

    /// The long-range piece doing the attacking.
    var from: Int
    /// The piece in between.
    var through: Int
    /// The piece behind, on the far end of the line.
    var to: Int
    var kind: Kind
}

/// Finds pins, skewers and discovered attacks that involve one piece. Pure and thread-safe:
/// run it off the main thread.
enum XRayTactics {
    /// Material for deciding pin versus skewer; the king outranks everything.
    static func value(_ type: UInt8) -> Int {
        [0, 100, 9, 3, 3, 5, 1][Int(type)]
    }

    private static let rookDirections = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    private static let bishopDirections = [(1, 1), (1, -1), (-1, 1), (-1, -1)]

    private static func slides(_ type: UInt8, diagonal: Bool) -> Bool {
        type == 2 || type == (diagonal ? 3 : 5)
    }

    /// Every thread in which the piece on `square` is the attacker, the piece in between,
    /// or the piece behind. `squares` uses `ChessPiece` codes, index = file + 8 × rank.
    static func threads(involving square: Int, squares: [UInt8]) -> [XRayThread] {
        guard squares.indices.contains(square), ChessPiece(squares[square] & 15) != nil else { return [] }
        var found: [XRayThread] = []
        for attacker in 0..<64 {
            guard let piece = ChessPiece(squares[attacker] & 15), [2, 3, 5].contains(piece.type) else { continue }
            for (dx, dy) in rookDirections + bishopDirections {
                let diagonal = dx != 0 && dy != 0
                guard slides(piece.type, diagonal: diagonal),
                      let thread = trace(from: attacker, piece: piece, dx: dx, dy: dy, squares: squares),
                      [thread.from, thread.through, thread.to].contains(square)
                else { continue }
                found.append(thread)
            }
        }
        return found
    }

    /// Follows one ray to its first and second pieces and names the relationship, if any.
    private static func trace(from attacker: Int, piece: ChessPiece, dx: Int, dy: Int, squares: [UInt8]) -> XRayThread? {
        var file = attacker % 8 + dx, rank = attacker / 8 + dy
        var first: (square: Int, piece: ChessPiece)?
        while (0..<8).contains(file), (0..<8).contains(rank) {
            let square = file + rank * 8
            if let occupant = ChessPiece(squares[square] & 15) {
                guard let blocker = first else {
                    first = (square, occupant)
                    file += dx
                    rank += dy
                    continue
                }
                let behind = occupant
                // Only threats against the other side count.
                guard behind.white != piece.white else { return nil }
                if blocker.piece.white == piece.white {
                    // Our own piece masks the attack: a discovered attack waiting to happen,
                    // worth showing only against something that matters. A blocker that
                    // already attacks along the same line is a battery, not a discovery.
                    guard behind.type != 6 || blocker.piece.type == 6,
                          !slides(blocker.piece.type, diagonal: dx != 0 && dy != 0) else { return nil }
                    return XRayThread(from: attacker, through: blocker.square, to: square, kind: .discovered)
                }
                let front = value(blocker.piece.type), back = value(behind.type)
                if front < back { return XRayThread(from: attacker, through: blocker.square, to: square, kind: .pin) }
                if front > back, front > value(piece.type) || blocker.piece.type == 1 {
                    return XRayThread(from: attacker, through: blocker.square, to: square, kind: .skewer)
                }
                return nil
            }
            file += dx
            rank += dy
        }
        return nil
    }
}
