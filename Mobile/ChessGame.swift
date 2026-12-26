import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum ChessVariant: Int, CaseIterable, Identifiable {
    case standard, crazyhouse, suicide, losers
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .crazyhouse: "Crazyhouse"
        case .suicide: "Suicide"
        case .losers: "Losers"
        }
    }
}

enum ChessPlayers: Int, CaseIterable, Identifiable {
    case twoPlayers, computerBlack, computerWhite, twoComputers
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .twoPlayers: "Two players"
        case .computerBlack: "Play as White"
        case .computerWhite: "Play as Black"
        case .twoComputers: "Watch the computer"
        }
    }
    var whiteHuman: Bool { self == .twoPlayers || self == .computerBlack }
    var blackHuman: Bool { self == .twoPlayers || self == .computerWhite }
}

enum ChessLevel: Int, CaseIterable, Identifiable {
    case casual, club, advanced, matched, full
    static let allCases: [ChessLevel] = [.matched, .casual, .club, .advanced, .full]
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .matched: "Matches you"
        case .casual: "Casual"
        case .club: "Club"
        case .advanced: "Advanced"
        case .full: "Full Strength"
        }
    }

    /// The player this level is an even game for; nil when it follows the player, or plays its
    /// best whoever they are.
    var rating: Double? {
        switch self {
        case .matched, .full: nil
        case .casual: 700
        case .club: 1200
        case .advanced: 1700
        }
    }

    /// How hard to search in the variants the fun engine doesn't play.
    var searchLevel: Int {
        switch self {
        case .matched: ChessLevel.club.rawValue
        case .full: ChessLevel.advanced.rawValue
        default: rawValue
        }
    }
}

struct ChessPiece: Equatable {
    let code: UInt8
    var type: UInt8 { code & 7 }
    var white: Bool { code & 8 == 0 }
    var name: String { ["", "King", "Queen", "Bishop", "Knight", "Rook", "Pawn"][Int(type)] }
    var glyph: String { ["", "♚", "♛", "♝", "♞", "♜", "♟"][Int(type)] + "\u{FE0E}" }
    var letter: String {
        let letter = ["", "K", "Q", "B", "N", "R", "P"][Int(type)]
        return white ? letter : letter.lowercased()
    }

    init?(_ code: UInt8) {
        guard (1...6).contains(code & 7) else { return nil }
        self.code = code
    }

    static func promotion(_ letter: UInt8, white: Bool) -> ChessPiece? {
        let types: [UInt8: UInt8] = [107: 1, 113: 2, 98: 3, 110: 4, 114: 5]
        guard let type = types[letter | 32] else { return nil }
        return ChessPiece(type | (white ? 0 : 8))
    }
}

struct ChessMove: Equatable, Identifiable {
    let notation: String
    let source: Int?
    let destination: Int
    let dropLetter: UInt8?
    let promotion: UInt8?
    var id: String { notation }

    init?(_ notation: String) {
        let bytes = Array(notation.utf8)
        guard (4...5).contains(bytes.count), let destination = Self.square(bytes[2], bytes[3]) else { return nil }
        self.notation = notation
        self.destination = destination
        self.promotion = bytes.count == 5 ? bytes[4] : nil
        if bytes[1] == 64 {
            source = nil
            dropLetter = bytes[0]
        } else {
            guard let origin = Self.square(bytes[0], bytes[1]) else { return nil }
            source = origin
            dropLetter = nil
        }
    }

    static func square(_ file: UInt8, _ rank: UInt8) -> Int? {
        guard (97...104).contains(file), (49...56).contains(rank) else { return nil }
        return Int(file - 97) + 8 * Int(rank - 49)
    }

    static func name(of square: Int) -> String {
        "\(Array("abcdefgh")[square % 8])\(square / 8 + 1)"
    }
}

struct ChessTransfer: FileDocument {
    static let gameType = UTType(importedAs: "com.apple.chess.game", conformingTo: .data)
    static let pgnType = UTType(importedAs: "com.apple.chess.pgn", conformingTo: .plainText)
    static var readableContentTypes: [UTType] { [gameType, pgnType] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
final class ChessGame: ObservableObject {
    @Published private(set) var squares = Array(repeating: UInt8(0), count: 64)
    @Published private(set) var reserves = Array(repeating: UInt8(0), count: 16)
    @Published private(set) var labels = [String]()
    @Published private(set) var whiteToMove = true
    @Published private(set) var inCheck = false
    @Published private(set) var result = "*"
    @Published private(set) var lastMove: ChessMove?
    @Published private(set) var hint: ChessMove?
    @Published private(set) var selectedSquare: Int?
    @Published private(set) var selectedReserve: ChessPiece?
    @Published private(set) var promotions = [ChessMove]()
    @Published private(set) var thinking = false
    @Published private(set) var requestingHint = false
    @Published private(set) var computerPaused = false
    /// Changes whenever a new game starts or one is opened (the chess clock resets on it).
    @Published private(set) var gameID = UUID()
    /// The game ended because a flag fell.
    @Published private(set) var timeForfeit = false
    @Published private(set) var variant: ChessVariant = .standard
    @Published private(set) var players: ChessPlayers = .computerBlack
    @Published private(set) var level: ChessLevel = .matched

    private let defaults = UserDefaults.standard
    private let synthesizer = AVSpeechSynthesizer()
    private let savedGameKey = "ChessMobile.currentGame"
    private let savedLevelKey = "ChessMobile.opponent"
    private let savedPlayerKey = "ChessMobile.playerModel"
    private let savedOpeningsKey = "ChessMobile.openings"
    private let savedMemoryKey = "ChessMobile.gameMemory"
    private var legal = [ChessMove]()
    private var core = MobileChessCore(variant: ChessVariant.standard.rawValue)
    private var searchTask: Task<Void, Never>?

    // The fun opponent: what it knows about the player, and about this game.
    private var playerModel = PlayerModel()
    private var openings = OpeningBook.Record()
    private var memory = FunDirector.Memory()
    /// The player's last move, until the opponent has learned from it.
    private var unlearned: (ply: Int, seconds: Double?)?
    /// When the player's turn began; nil if they left the app meanwhile.
    private var turnStarted: ContinuousClock.Instant?
    private var hintedPly: Int?
    private var hadHelp = false
    private var learning: Task<Void, Never>?

    init() {
        if let data = defaults.data(forKey: savedGameKey), core.loadGameData(data) {
            variant = ChessVariant(rawValue: core.variant) ?? .standard
            players = Self.players(in: data)
            computerPaused = players == .twoComputers
        }
        if let value = defaults.object(forKey: savedLevelKey) as? Int {
            level = ChessLevel(rawValue: value) ?? .matched
        }
        playerModel = load(savedPlayerKey) ?? playerModel
        openings = load(savedOpeningsKey) ?? openings
        memory = load(savedMemoryKey) ?? memory
        refresh()
    }

    var gameOver: Bool { result != "*" }
    var isHumanTurn: Bool { whiteToMove ? players.whiteHuman : players.blackHuman }
    var canUndo: Bool { !labels.isEmpty }
    var canHint: Bool { !gameOver && !thinking && !requestingHint && isHumanTurn && !legal.isEmpty }
    var destinations: Set<Int> {
        if let selectedSquare {
            return Set(legal.filter { $0.source == selectedSquare }.map(\.destination))
        }
        if let selectedReserve, let letter = selectedReserve.letter.utf8.first {
            return Set(legal.filter { $0.dropLetter == letter }.map(\.destination))
        }
        return []
    }

    var status: String {
        switch result {
        case "1-0": timeForfeit ? "White wins on time" : "White wins"
        case "0-1": timeForfeit ? "Black wins on time" : "Black wins"
        case "1/2-1/2": timeForfeit ? "Draw · flag fell, no mating material" : "Draw"
        default:
            if thinking { "Computer is thinking" }
            else if computerPaused && !isHumanTurn { "Computer paused" }
            else if inCheck { whiteToMove ? "White in check" : "Black in check" }
            else { whiteToMove ? "White to move" : "Black to move" }
        }
    }

    func activate() { scheduleComputerIfNeeded() }

    func suspend() {
        cancelSearch()
        turnStarted = nil
    }

    /// Forgets everything learned about the player.
    func forgetPlayer() {
        cancelSearch()
        learning?.cancel()
        playerModel = PlayerModel()
        openings = OpeningBook.Record()
        unlearned = nil
        saveLearning()
        scheduleComputerIfNeeded()
    }

    /// The Elo the player gave for "Matches you".
    var knownRating: Int? { playerModel.knownRating }

    func newGame(variant: ChessVariant, players: ChessPlayers, level: ChessLevel, knownRating: Int?) {
        cancelSearch()
        core = MobileChessCore(variant: variant.rawValue)
        self.variant = variant
        self.players = players
        self.level = level
        computerPaused = false
        timeForfeit = false
        gameID = UUID()
        clearSelection()
        startLearningAfresh { $0.setKnownRating(knownRating) }
        refresh()
        persist()
        scheduleComputerIfNeeded()
    }

    func open(_ data: Data) throws {
        let loaded = MobileChessCore(variant: 0)
        guard loaded.loadGameData(data) else { throw CocoaError(.fileReadCorruptFile) }
        cancelSearch()
        core = loaded
        variant = ChessVariant(rawValue: core.variant) ?? .standard
        players = Self.players(in: data)
        computerPaused = players == .twoComputers
        timeForfeit = false
        gameID = UUID()
        clearSelection()
        startLearningAfresh()
        refresh()
        persist()
        scheduleComputerIfNeeded()
    }

    func data(as type: UTType) -> Data? {
        if type == ChessTransfer.pgnType {
            return core.pgnData(withWhiteHuman: players.whiteHuman, blackHuman: players.blackHuman)
        }
        return core.gameData(withWhiteHuman: players.whiteHuman, blackHuman: players.blackHuman)
    }

    func tap(_ square: Int) {
        guard canInteract else { return }
        hint = nil
        if let selectedSquare, selectedSquare == square {
            clearSelection()
        } else if chooseDestination(square) {
            return
        } else if let piece = ChessPiece(squares[square]), piece.white == whiteToMove {
            selectedSquare = square
            selectedReserve = nil
        } else {
            clearSelection()
        }
    }

    /// Legal board moves (not drops) by source square, while the player may move.
    var moveTargets: [Int: Set<Int>] {
        guard canInteract else { return [:] }
        var targets: [Int: Set<Int>] = [:]
        for move in legal {
            if let source = move.source { targets[source, default: []].insert(move.destination) }
        }
        return targets
    }

    /// Whether the player may pick up the piece on `square` right now.
    func canPickUp(_ square: Int) -> Bool {
        canInteract && ChessPiece(squares[square])?.white == whiteToMove
    }

    /// Whether the last move was played by the computer (it is carried across by hand).
    var lastMoveByComputer: Bool {
        // The side that just moved is the one not to move now.
        whiteToMove ? !players.blackHuman : !players.whiteHuman
    }

    func drag(from source: Int, to destination: Int) {
        guard canInteract, source != destination, ChessPiece(squares[source])?.white == whiteToMove else { return }
        selectedSquare = source
        selectedReserve = nil
        hint = nil
        // Dropped somewhere it can't go: the piece is back where it was, and no longer chosen.
        if !chooseDestination(destination) { clearSelection() }
    }

    func chooseReserve(_ piece: ChessPiece) {
        guard canInteract, piece.white == whiteToMove, reserves[Int(piece.code)] > 0 else { return }
        hint = nil
        selectedSquare = nil
        selectedReserve = selectedReserve == piece ? nil : piece
    }

    func promote(_ move: ChessMove) { apply(move) }

    func cancelPromotion() { promotions = [] }

    func undo() {
        guard canUndo else { return }
        cancelSearch()
        if players == .twoComputers { computerPaused = true }
        var count = 1
        if players != .twoPlayers && players != .twoComputers {
            if isHumanTurn && core.moveCount > 1 { count = 2 }
            if core.moveCount == 1 && isHumanTurn { computerPaused = true }
        }
        guard core.undo(count) else { return }
        timeForfeit = false
        playerModel.forget(from: core.moveCount)
        memory.forget(from: core.moveCount)
        unlearned = nil
        hadHelp = true
        turnStarted = .now
        clearSelection()
        refresh()
        persist()
        scheduleComputerIfNeeded()
    }

    func toggleComputer() {
        computerPaused.toggle()
        if computerPaused { cancelSearch() } else { scheduleComputerIfNeeded() }
    }

    func resign() {
        guard isHumanTurn else { return }
        finish(whiteToMove ? "0-1" : "1-0")
    }

    /// A flag fell. The side loses on time, unless the opponent has no way to checkmate,
    /// in which case the game is drawn (FIDE Laws, 6.9).
    func loseOnTime(white: Bool) {
        guard !gameOver else { return }
        timeForfeit = true
        if hasMatingMaterial(white: !white) {
            finish(white ? "0-1" : "1-0")
        } else {
            finish("1/2-1/2")
        }
    }

    /// Whether `white`'s side could still deliver mate by any series of legal moves: anything
    /// beyond a lone king or a king and one minor piece.
    private func hasMatingMaterial(white: Bool) -> Bool {
        var minors = 0
        for code in squares {
            guard let piece = ChessPiece(code), piece.white == white, piece.type != 1 else { continue }
            switch piece.type {
            case 3, 4: minors += 1
            default: return true
            }
        }
        // Crazyhouse: a piece in hand can still be dropped.
        for (code, count) in reserves.enumerated() where count > 0 {
            if let piece = ChessPiece(UInt8(code)), piece.white == white { return true }
        }
        return minors >= 2
    }

    func agreeDraw() {
        guard players == .twoPlayers else { return }
        finish("1/2-1/2")
    }

    private func finish(_ result: String) {
        guard core.finish(withResult: result) else { return }
        cancelSearch()
        clearSelection()
        refresh()
        settleIfOver()
        persist()
    }

    func requestHint() {
        guard canHint else { return }
        search(forHint: true)
    }

    private var canInteract: Bool { !gameOver && isHumanTurn && !thinking && promotions.isEmpty }

    private func chooseDestination(_ square: Int) -> Bool {
        let matches: [ChessMove]
        if let selectedSquare {
            matches = legal.filter { $0.source == selectedSquare && $0.destination == square }
        } else if let selectedReserve, let letter = selectedReserve.letter.utf8.first {
            matches = legal.filter { $0.dropLetter == letter && $0.destination == square }
        } else {
            return false
        }
        guard let move = matches.first else { return false }
        if matches.count > 1 { promotions = matches } else { apply(move) }
        return true
    }

    private func apply(_ move: ChessMove) {
        cancelSearch()
        let ply = core.moveCount, byPlayer = isHumanTurn
        guard core.play(move.notation) else { return }
        if byPlayer, learns, hintedPly != ply {
            let seconds = turnStarted.map { (ContinuousClock.now - $0) / .seconds(1) }
            unlearned = (ply, seconds)
        }
        turnStarted = .now
        clearSelection()
        refresh()
        settleIfOver()
        persist()
        if defaults.bool(forKey: "ChessMobile.speak") {
            let spoken = ChessMove.name(of: move.destination)
            let phrase = "\(whiteToMove ? "Black" : "White") to \(spoken)\(inCheck ? ", check" : "")"
            synthesizer.speak(AVSpeechUtterance(string: phrase))
        }
        scheduleComputerIfNeeded()
    }

    private func clearSelection() {
        selectedSquare = nil
        selectedReserve = nil
        promotions = []
        hint = nil
    }

    private func refresh() {
        squares = Array(core.squares)
        reserves = Array(core.reserves)
        labels = core.moveLabels
        legal = core.legalMoves.compactMap(ChessMove.init)
        whiteToMove = core.whiteToMove
        inCheck = core.inCheck
        result = core.result
        lastMove = core.lastMove.flatMap(ChessMove.init)
    }

    private func persist() {
        if let data = data(as: ChessTransfer.gameType) { defaults.set(data, forKey: savedGameKey) }
        defaults.set(level.rawValue, forKey: savedLevelKey)
        save(memory, savedMemoryKey)
    }

    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        thinking = false
        requestingHint = false
    }

    private func scheduleComputerIfNeeded() {
        guard !gameOver, !isHumanTurn, !computerPaused, searchTask == nil else { return }
        search(forHint: false)
    }

    private func search(forHint: Bool) {
        guard let snapshot = data(as: ChessTransfer.gameType) else { return }
        if forHint { requestingHint = true } else { thinking = true }
        let started = ContinuousClock.now
        let level = level, lesson = unlearned, memory = memory, openings = openings, ply = core.moveCount
        searchTask = Task { [weak self] in
            // The last game may still be sinking in.
            await self?.learning?.value
            guard let model = self?.playerModel else { return }
            let work = Task.detached(priority: .userInitiated) {
                Self.think(snapshot, forHint: forHint, level: level, model: model, lesson: lesson, memory: memory, openings: openings)
            }
            // A long search stops as soon as its move is no longer wanted.
            let thought = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            // Think like a person: never instantly, never on a metronome, never long.
            let pause = forHint ? Duration.zero : Self.humanThinkingTime(moveNumber: ply, difficulty: thought.decision?.difficulty)
            let remaining = pause - (ContinuousClock.now - started)
            if remaining > .zero { try? await Task.sleep(for: remaining) }
            guard !Task.isCancelled, let self else { return }
            self.searchTask = nil
            self.thinking = false
            self.requestingHint = false
            guard let move = thought.move.flatMap(ChessMove.init) else { return }
            if forHint {
                self.hint = move
                self.hintedPly = ply
                self.hadHelp = true
                return
            }
            if lesson != nil {
                self.playerModel = thought.model
                self.unlearned = nil
                self.saveLearning()
            }
            if let decision = thought.decision {
                if let family = decision.family { self.memory.family = family }
                if let gift = decision.gift { self.memory.gifts.append(gift) }
                if let chance = decision.playerChance { self.memory.course[ply] = chance }
                self.memory.losses[ply] = decision.loss
                self.memory.standing = decision.standing
            }
            self.apply(move)
        }
    }

    private struct Thought: Sendable {
        var move: String?
        var decision: FunDirector.Decision?
        var model: PlayerModel
    }

    /// Learns from the player's last move, then picks the opponent's. Runs off the main thread.
    nonisolated private static func think(_ snapshot: Data, forHint: Bool, level: ChessLevel, model: PlayerModel,
                                          lesson: (ply: Int, seconds: Double?)?, memory: FunDirector.Memory,
                                          openings: OpeningBook.Record) -> Thought {
        var thought = Thought(model: model)
        let worker = MobileChessCore(variant: 0)
        guard worker.loadGameData(snapshot) else { return thought }
        if forHint {
            thought.move = worker.candidateMoves(after: [], nodes: FunDirector.Tuning.nodes)?.moves.first?.move
                ?? worker.bestMove(atLevel: max(level.searchLevel, ChessLevel.club.rawValue))
            return thought
        }
        if let lesson { thought.model = learn(lesson, from: snapshot, into: model) }
        let known = thought.model
        var random = SystemRandomNumberGenerator()
        if level == .full {
            thought.decision = FunDirector(book: .shared).strongest(in: worker, memory: memory, record: openings,
                                                                    cancelled: { Task.isCancelled }, using: &random)
            thought.move = thought.decision?.move ?? worker.bestMove(atLevel: level.searchLevel)
            return thought
        }
        thought.decision = FunDirector(book: .shared).choose(in: worker, memory: memory, record: openings, levels: { phase in
            let player = level.rating ?? known.estimate(phase).rating
            let edge = level.rating == nil ? known.edge : PlayerModel.Tuning.startEdge
            return FunDirector.Levels(opponent: player + edge, player: player)
        }, using: &random)
        thought.move = thought.decision?.move ?? worker.bestMove(atLevel: level.searchLevel)
        return thought
    }

    /// The model after seeing the player's move at `lesson.ply`, the last one in the game or the
    /// one before it.
    nonisolated private static func learn(_ lesson: (ply: Int, seconds: Double?), from snapshot: Data,
                                          into model: PlayerModel) -> PlayerModel {
        var model = model
        let worker = MobileChessCore(variant: 0)
        guard worker.loadGameData(snapshot), worker.moveCount > lesson.ply else { return model }
        let move = worker.moveNotations[lesson.ply].lowercased()
        guard worker.undo(worker.moveCount - lesson.ply),
              let view = worker.candidateMoves(after: [], nodes: FunDirector.Tuning.nodes / 2) else { return model }
        model.observe(move, in: ScoredPosition(view), ply: lesson.ply, seconds: lesson.seconds)
        return model
    }

    // MARK: Learning about the player

    /// Only a person's games of standard chess against the computer say anything.
    private var learns: Bool { variant == .standard && players.whiteHuman != players.blackHuman }

    private func startLearningAfresh(_ adjust: @escaping (inout PlayerModel) -> Void = { _ in }) {
        memory = FunDirector.Memory()
        unlearned = nil
        hintedPly = nil
        hadHelp = false
        turnStarted = .now
        let last = learning
        learning = Task { [weak self] in
            await last?.value
            guard let self, !Task.isCancelled else { return }
            self.playerModel.abandon()
            adjust(&self.playerModel)
            self.saveLearning()
        }
    }

    /// Takes the finished game to heart: the player's last move, the result and the opening.
    private func settleIfOver() {
        guard gameOver, learns, !memory.settled, let snapshot = data(as: ChessTransfer.gameType) else { return }
        memory.settled = true
        let won = result == (players.whiteHuman ? "1-0" : "0-1")
        let score = result == "1/2-1/2" ? 0.5 : won ? 1 : 0
        // A win with takebacks or hints doesn't mean the game was too easy. A loss with them still
        // means it was too hard. The clock says nothing about either.
        let fair = level == .matched && !timeForfeit && !(hadHelp && won)
        let lesson = unlearned, plies = core.moveCount, played = core.moveNotations
        unlearned = nil
        if core.startsNormally, let line = OpeningBook.shared.identify(played) {
            openings.add(name: line.name, family: line.family, enjoyment: memory.enjoyment(playerScore: score, plies: plies))
        }
        let last = learning
        learning = Task { [weak self] in
            await last?.value
            guard let model = self?.playerModel else { return }
            var next = await Task.detached(priority: .utility) {
                lesson.map { Self.learn($0, from: snapshot, into: model) } ?? model
            }.value
            guard let self, !Task.isCancelled else { return }
            next.finish(score: fair ? score : nil)
            self.playerModel = next
            self.saveLearning()
        }
    }

    private func saveLearning() {
        save(playerModel, savedPlayerKey)
        save(openings, savedOpeningsKey)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private func load<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// How long the computer seems to think before moving: quick in the opening and for obvious
    /// replies, longer when the choice is hard. Kept under four seconds so the move, carried
    /// across at a human pace, is on the board within five.
    static func humanThinkingTime(moveNumber: Int, difficulty: Double?) -> Duration {
        let hard = min(max(difficulty ?? .random(in: 0...1), 0), 1)
        let seconds = moveNumber < 6 ? Double.random(in: 0.6...1.5)
            : min(0.7 + 2.3 * hard + .random(in: -0.2...0.8), 3.6)
        return .milliseconds(Int(max(seconds, 0.6) * 1000))
    }

    private static func players(in data: Data) -> ChessPlayers {
        guard let game = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return .twoPlayers }
        switch (game["WhiteType"] as? String == "program", game["BlackType"] as? String == "program") {
        case (false, false): return .twoPlayers
        case (false, true): return .computerBlack
        case (true, false): return .computerWhite
        case (true, true): return .twoComputers
        }
    }
}
