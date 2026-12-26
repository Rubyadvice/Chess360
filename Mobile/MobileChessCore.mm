#import "MobileChessCore.h"

#import "MBCBoard.h"
#import "MBCMoveGenerator.h"
#include "Engine/FunSearch.h"
#include <memory>

static NSString *ReadGameString(NSDictionary *game, NSString *key)
{
    id value = game[key];
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static MBCVariant GameVariant(NSInteger variant)
{
    return variant >= kVarNormal && variant <= kVarLosers ? MBCVariant(variant) : kVarNormal;
}

static NSString *MoveLine(MBCMove *move)
{
    return [[move engineMove] stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
}

static BOOL IsAntichess(MBCVariant variant)
{
    return variant == kVarSuicide || variant == kVarLosers;
}

static NSString *GameResult(MBCBoard *board, MBCVariant variant, NSArray *legalMoves)
{
    switch ([board outcome]) {
    case kCmdWhiteWins: return @"1-0";
    case kCmdBlackWins: return @"0-1";
    case kCmdDraw: return @"1/2-1/2";
    default: break;
    }
    if (legalMoves.count)
        return @"*";
    if (IsAntichess(variant))
        return [board whiteToMove] ? @"1-0" : @"0-1";
    MBCMoveGenerator check(nil, variant, 0);
    if (check.InCheck([board whiteToMove], *[board curPos]))
        return [board whiteToMove] ? @"0-1" : @"1-0";
    return @"1/2-1/2";
}

static int Evaluate(MBCBoard *board, MBCVariant variant)
{
    static const int values[] = {0, 200, 900, 330, 320, 500, 100};
    const MBCPieces &position = *[board curPos];
    int score = 0;
    for (int i = 0; i < kBoardSquares; ++i) {
        MBCPiece piece = position.fBoard[i];
        if (!Piece(piece))
            continue;
        int centrality = 14 - abs(2 * (i % 8) - 7) - abs(2 * (i / 8) - 7);
        int value = values[Piece(piece)];
        if (Piece(piece) != KING)
            value += centrality * 3;
        if (Piece(piece) == PAWN)
            value += (Color(piece) == kWhitePiece ? i / 8 : 7 - i / 8) * 4;
        score += Color(piece) == kWhitePiece ? value : -value;
    }
    if (variant == kVarCrazyhouse) {
        for (int i = QUEEN; i <= PAWN; ++i)
            score += values[i] * (position.fInHand[White(MBCPieceCode(i))] -
                                  position.fInHand[Black(MBCPieceCode(i))]) * 3 / 4;
    }
    if (IsAntichess(variant))
        score = -score;
    return [board whiteToMove] ? score : -score;
}

static int MovePriority(MBCBoard *board, NSString *line, MBCVariant variant)
{
    const char *text = line.UTF8String;
    if (text[1] == '@')
        return 2;
    MBCSquare square = Square(text[2], text[3] - '0');
    int priority = [board curContents:square] ? 10 : 0;
    if (line.length == 5)
        priority += 8;
    return IsAntichess(variant) ? -priority : priority;
}

static NSArray<NSString *> *OrderedMoves(MBCBoard *board, MBCVariant variant, NSArray<NSString *> *moves)
{
    return [moves sortedArrayUsingComparator:^NSComparisonResult(NSString *first, NSString *second) {
        int difference = MovePriority(board, first, variant) - MovePriority(board, second, variant);
        return difference > 0 ? NSOrderedAscending : difference < 0 ? NSOrderedDescending : NSOrderedSame;
    }];
}

static int Search(MBCBoard *board, MBCVariant variant, int depth, int alpha, int beta, int &nodes)
{
    if (--nodes <= 0)
        return Evaluate(board, variant);
    NSArray *legal = [board legalEngineMoves];
    NSString *result = GameResult(board, variant, legal);
    if (![result isEqualToString:@"*"]) {
        if ([result isEqualToString:@"1/2-1/2"])
            return 0;
        BOOL whiteWins = [result isEqualToString:@"1-0"];
        return whiteWins == [board whiteToMove] ? 50000 + depth : -50000 - depth;
    }
    if (!depth)
        return Evaluate(board, variant);

    for (NSString *line in OrderedMoves(board, variant, legal)) {
        int score;
        @autoreleasepool {
            [board makeMove:[MBCMove moveFromEngineMove:line]];
            score = -Search(board, variant, depth - 1, -beta, -alpha, nodes);
            [board undoMoves:1];
        }
        if (score > alpha)
            alpha = score;
        if (alpha >= beta || nodes <= 0)
            break;
    }
    return alpha;
}

static BOOL IsCaptureOrPromotion(MBCBoard *board, NSString *line)
{
    const char *text = line.UTF8String;
    if (text[1] == '@')
        return NO;
    return [board curContents:Square(text[2], text[3] - '0')] || line.length == 5;
}

/// Captures-only search at the leaves of the analysis search, so the score does not swing
/// on a hanging recapture just past the horizon.
static int Quiesce(MBCBoard *board, MBCVariant variant, int alpha, int beta, int &nodes, int ply)
{
    int stand = Evaluate(board, variant);
    if (--nodes <= 0 || ply >= 4 || IsAntichess(variant))
        return stand;
    if (stand >= beta)
        return stand;
    if (stand > alpha)
        alpha = stand;
    for (NSString *line in OrderedMoves(board, variant, [board legalEngineMoves])) {
        if (!IsCaptureOrPromotion(board, line))
            continue;
        int score;
        @autoreleasepool {
            [board makeMove:[MBCMove moveFromEngineMove:line]];
            score = -Quiesce(board, variant, -beta, -alpha, nodes, ply + 1);
            [board undoMoves:1];
        }
        if (score > alpha)
            alpha = score;
        if (alpha >= beta || nodes <= 0)
            break;
    }
    return alpha;
}

/// Alpha-beta that also returns its principal variation.
static int SearchPV(MBCBoard *board, MBCVariant variant, int depth, int alpha, int beta, int &nodes,
                    NSMutableArray<NSString *> *pv, NSArray<NSString *> *hint, NSUInteger ply)
{
    [pv removeAllObjects];
    if (--nodes <= 0)
        return Evaluate(board, variant);
    NSArray *legal = [board legalEngineMoves];
    NSString *result = GameResult(board, variant, legal);
    if (![result isEqualToString:@"*"]) {
        if ([result isEqualToString:@"1/2-1/2"])
            return 0;
        BOOL whiteWins = [result isEqualToString:@"1-0"];
        return whiteWins == [board whiteToMove] ? 50000 + depth : -50000 - depth;
    }
    if (!depth)
        return Quiesce(board, variant, alpha, beta, nodes, 0);

    NSMutableArray<NSString *> *child = [NSMutableArray array];
    NSMutableArray<NSString *> *ordered = [OrderedMoves(board, variant, legal) mutableCopy];
    // Search the previous iteration's line first: it makes the cutoffs that let depth 3 finish.
    NSString *expected = hint && ply < hint.count ? hint[ply] : nil;
    if (expected && [ordered containsObject:expected]) {
        [ordered removeObject:expected];
        [ordered insertObject:expected atIndex:0];
    } else {
        hint = nil;
    }
    for (NSString *line in ordered) {
        int score;
        @autoreleasepool {
            [board makeMove:[MBCMove moveFromEngineMove:line]];
            NSArray *childHint = hint && [line isEqualToString:expected] ? hint : nil;
            score = -SearchPV(board, variant, depth - 1, -beta, -alpha, nodes, child, childHint, ply + 1);
            [board undoMoves:1];
        }
        if (score > alpha) {
            alpha = score;
            [pv setArray:@[line]];
            [pv addObjectsFromArray:child];
        }
        if (alpha >= beta || nodes <= 0)
            break;
    }
    return alpha;
}

static NSString *Text(const fun::Move &move) { return @(move.text().c_str()); }

@implementation EngineCandidate

- (instancetype)initWithCandidate:(const fun::Candidate &)candidate position:(fun::Position &)position
{
    if ((self = [super init])) {
        _move = Text(candidate.move);
        _score = candidate.score;
        if (candidate.score > fun::kMateBound)
            _mate = (fun::kMate - candidate.score + 1) / 2;
        else if (candidate.score < -fun::kMateBound)
            _mate = -(fun::kMate + candidate.score) / 2;
        NSMutableArray *depths = [NSMutableArray array], *line = [NSMutableArray array];
        for (int score : candidate.byDepth)
            [depths addObject:@(score)];
        for (const fun::Move &move : candidate.line)
            [line addObject:Text(move)];
        _byDepth = depths;
        _line = line;
        fun::Undo undo;
        if (position.make(candidate.move, undo)) {
            _enPrise = position.exchange(candidate.move.to, position.side);
            _givesCheck = position.inCheck();
            position.unmake(candidate.move, undo);
        }
    }
    return self;
}

@end

@implementation EngineView

- (instancetype)initWithAnalysis:(const fun::Analysis &)analysis position:(fun::Position &)position
{
    if ((self = [super init])) {
        NSMutableArray *moves = [NSMutableArray array];
        for (const fun::Candidate &candidate : analysis.moves)
            [moves addObject:[[EngineCandidate alloc] initWithCandidate:candidate position:position]];
        _moves = moves;
        static const MBCPieceCode codes[] = {EMPTY, PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING};
        NSMutableData *squares = [NSMutableData dataWithLength:64];
        uint8_t *bytes = (uint8_t *)squares.mutableBytes;
        for (int i = 0; i < 64; ++i)
            if (int piece = position.board[i])
                bytes[i] = uint8_t(piece > 0 ? White(codes[piece]) : Black(codes[-piece]));
        _squares = squares;
        _whiteToMove = position.side == 0;
        _inCheck = position.inCheck();
        _occurrences = position.repetitions();
    }
    return self;
}

@end

@implementation MobileChessCore {
    std::unique_ptr<fun::Searcher> _searcher;
    MBCBoard *_board;
    MBCVariant _variant;
    NSArray<NSString *> *_legalMoves;
    NSString *_savedResult;
}

- (instancetype)initWithVariant:(NSInteger)variant
{
    if ((self = [super init])) {
        _variant = GameVariant(variant);
        _board = [[MBCBoard alloc] init];
        [_board startGame:_variant];
    }
    return self;
}

- (NSInteger)variant { return _variant; }
- (BOOL)whiteToMove { return [_board whiteToMove]; }
- (NSInteger)moveCount { return [_board numMoves]; }
- (BOOL)startsNormally { return !_board.initialFen.length; }
- (NSString *)lastMove { return MoveLine([_board lastMove]); }
- (NSString *)result { return _savedResult ?: GameResult(_board, _variant, self.legalMoves); }

- (BOOL)inCheck
{
    MBCMoveGenerator check(nil, _variant, 0);
    return check.InCheck(self.whiteToMove, *[_board curPos]);
}

- (NSData *)squares
{
    return [NSData dataWithBytes:[_board curPos]->fBoard length:kBoardSquares];
}

- (NSData *)reserves
{
    return [NSData dataWithBytes:[_board curPos]->fInHand length:16];
}

- (NSArray<NSString *> *)legalMoves
{
    if (!_legalMoves)
        _legalMoves = [_board legalEngineMoves];
    return _legalMoves;
}

- (NSArray<NSString *> *)moveLabels
{
    NSMutableArray *labels = [NSMutableArray arrayWithCapacity:self.moveCount];
    for (int index = 0; index < self.moveCount; ++index) {
        MBCMove *move = [_board move:index];
        NSString *label = MoveLine(move);
        if (move->fCastling == kCastleKingside)
            label = @"O-O";
        else if (move->fCastling == kCastleQueenside)
            label = @"O-O-O";
        if (move->fCheckMate)
            label = [label stringByAppendingString:@"#"];
        else if (move->fCheck)
            label = [label stringByAppendingString:@"+"];
        [labels addObject:label ?: @""];
    }
    return labels;
}

- (NSArray<NSString *> *)moveNotations
{
    NSMutableArray *notations = [NSMutableArray arrayWithCapacity:self.moveCount];
    for (int index = 0; index < self.moveCount; ++index)
        [notations addObject:MoveLine([_board move:index]) ?: @""];
    return notations;
}

- (BOOL)play:(NSString *)move
{
    if (![self.result isEqualToString:@"*"] || ![_board playEngineMove:move])
        return NO;
    _legalMoves = nil;
    return YES;
}

static BOOL IsFinishedResult(NSString *result)
{
    return [@[@"1-0", @"0-1", @"1/2-1/2"] containsObject:result ?: @""];
}

- (BOOL)undo:(NSInteger)count
{
    if (count < 1 || count > self.moveCount || ![_board undoMoves:int(count)])
        return NO;
    _savedResult = nil;
    _legalMoves = nil;
    return YES;
}

- (BOOL)finishWithResult:(NSString *)result
{
    if (![self.result isEqualToString:@"*"] || !IsFinishedResult(result))
        return NO;
    _savedResult = [result copy];
    return YES;
}

- (NSData *)gameDataWithWhiteHuman:(BOOL)whiteHuman blackHuman:(BOOL)blackHuman
{
    NSMutableDictionary *game = [@{
        @"Variant": gVariantName[_variant],
        @"Position": _board.fen,
        @"Holding": _board.holding,
        @"Moves": _board.moves,
        @"White": whiteHuman ? @"White" : @"Computer",
        @"Black": blackHuman ? @"Black" : @"Computer",
        @"WhiteType": whiteHuman ? @"human" : @"program",
        @"BlackType": blackHuman ? @"human" : @"program",
        @"Result": self.result
    } mutableCopy];
    if (_board.initialFen) {
        game[@"InitialPosition"] = _board.initialFen;
        game[@"InitialHolding"] = _board.initialHolding;
    }
    return [NSPropertyListSerialization dataWithPropertyList:game
                                                       format:NSPropertyListXMLFormat_v1_0
                                                      options:0 error:nil];
}

- (BOOL)loadGameData:(NSData *)data
{
    id value = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    if (![value isKindOfClass:[NSDictionary class]])
        return NO;
    NSDictionary *game = value;
    for (NSString *key in @[@"Variant", @"Position", @"Holding", @"Moves", @"InitialPosition", @"InitialHolding"])
        if (game[key] && !ReadGameString(game, key))
            return NO;

    NSString *position = ReadGameString(game, @"Position");
    NSString *moves = ReadGameString(game, @"Moves");
    NSString *setup = ReadGameString(game, @"InitialPosition");
    if (!position.length && !moves.length && !setup.length)
        return NO;

    MBCVariant variant = kVarNormal;
    for (NSInteger index = kVarNormal; index <= kVarLosers; ++index)
        if ([ReadGameString(game, @"Variant") isEqualToString:gVariantName[index]])
            variant = MBCVariant(index);
    MBCBoard *candidate = [[MBCBoard alloc] init];
    [candidate startGame:variant];
    if (![candidate setFen:position holding:ReadGameString(game, @"Holding") moves:moves
                initialFen:setup initialHolding:ReadGameString(game, @"InitialHolding")])
        return NO;
    _board = candidate;
    _variant = variant;
    NSString *result = ReadGameString(game, @"Result");
    _savedResult = IsFinishedResult(result) ? result : nil;
    _legalMoves = nil;
    return YES;
}

- (NSData *)pgnDataWithWhiteHuman:(BOOL)whiteHuman blackHuman:(BOOL)blackHuman
{
    FILE *file = tmpfile();
    if (!file)
        return nil;
    fprintf(file, "[Event \"Casual Game\"]\n[Site \"?\"]\n[Date \"????.??.??\"]\n"
                  "[Round \"-\"]\n[White \"%s\"]\n[Black \"%s\"]\n[Result \"%s\"]\n",
            whiteHuman ? "White" : "Computer", blackHuman ? "Black" : "Computer",
            self.result.UTF8String);
    if (_variant != kVarNormal) {
        const char *variants[] = {"Standard", "Crazyhouse", "Suicide", "Losers"};
        fprintf(file, "[Variant \"%s\"]\n", variants[_variant]);
    }
    if (_board.initialFen)
        fprintf(file, "[SetUp \"1\"]\n[FEN \"%s\"]\n", _board.initialFen.UTF8String);
    BOOL written = [_board saveMovesTo:file];
    fprintf(file, "\n%s\n", self.result.UTF8String);
    NSMutableData *data = nil;
    if (written && fflush(file) == 0 && fseek(file, 0, SEEK_SET) == 0) {
        data = [NSMutableData data];
        unsigned char buffer[4096];
        size_t count;
        while ((count = fread(buffer, 1, sizeof(buffer), file)) > 0)
            [data appendBytes:buffer length:count];
        if (ferror(file))
            data = nil;
    }
    int status = fclose(file);
    return status == 0 ? data : nil;
}

- (NSString *)bestMoveAtLevel:(NSInteger)level
{
    NSArray *moves = OrderedMoves(_board, _variant, self.legalMoves);
    if (!moves.count || ![self.result isEqualToString:@"*"])
        return nil;

    int depths[] = {1, 2, 3};
    int budgets[] = {2000, 6500, 10000};
    int difficulty = int(MAX(0, MIN(2, level)));
    // Iterative deepening keeps the best completed search when a position has many drops.
    NSString *best = moves.firstObject;
    int nodes = budgets[difficulty];
    for (int depth = 1; depth <= depths[difficulty]; ++depth) {
        NSString *candidate = best;
        int high = -100000;
        for (NSString *line in moves) {
            int score;
            @autoreleasepool {
                [_board makeMove:[MBCMove moveFromEngineMove:line]];
                score = -Search(_board, _variant, depth - 1, -100000, -high, nodes);
                [_board undoMoves:1];
            }
            if (score > high) {
                high = score;
                candidate = line;
            }
            if (nodes <= 0)
                break;
        }
        if (nodes <= 0)
            break;
        best = candidate;
    }
    return best;
}

/// The current position and `line` moves on, for the fast search. False if it can't be played there.
- (BOOL)setUp:(fun::Position &)position after:(NSArray<NSString *> *)line
{
    if (_variant != kVarNormal)
        return NO;
    if (_board.initialFen && !position.setFEN(_board.initialFen.UTF8String))
        return NO;
    // Replayed from the start, so repetitions are known.
    for (NSString *move in [self.moveNotations arrayByAddingObjectsFromArray:line])
        if (!position.play(move.UTF8String))
            return NO;
    return YES;
}

- (NSString *)strongestMoveWithin:(NSTimeInterval)seconds cancelled:(BOOL (^)(void))cancelled
{
    fun::Position position;
    if (![self.result isEqualToString:@"*"] || ![self setUp:position after:@[]])
        return nil;
    // Searching deep needs a far bigger table than sizing up moves does (16 MB).
    fun::Searcher searcher(20);
    std::function<bool()> stop;
    if (cancelled)
        stop = [cancelled] { return bool(cancelled()); };
    fun::Choice choice = searcher.best(position, seconds, stop);
    return choice.move.valid() ? @(choice.move.text().c_str()) : nil;
}

- (EngineView *)candidateMovesAfter:(NSArray<NSString *> *)line nodes:(NSInteger)nodes
{
    fun::Position position;
    if (![self setUp:position after:line])
        return nil;
    if (!_searcher)
        _searcher = std::make_unique<fun::Searcher>();
    fun::Limits limits;
    limits.nodes = int(MAX(nodes, 1000));
    return [[EngineView alloc] initWithAnalysis:_searcher->analyse(position, limits) position:position];
}

- (NSDictionary<NSString *, id> *)analyzeWithDepth:(NSInteger)maxDepth nodes:(NSInteger)budget
{
    BOOL white = [_board whiteToMove];
    NSArray *legal = [_board legalEngineMoves];
    NSString *result = GameResult(_board, _variant, legal);
    if (![result isEqualToString:@"*"]) {
        int score = [result isEqualToString:@"1-0"] ? 50000 : [result isEqualToString:@"0-1"] ? -50000 : 0;
        return @{@"score": @(score), @"mate": @0, @"pv": @[], @"depth": @0, @"volatility": @0};
    }
    int nodes = int(MAX(budget, 100));
    NSArray<NSString *> *bestLine = @[];
    NSString *shallowBest = nil;
    int bestScore = Evaluate(_board, _variant);
    int previousScore = bestScore;
    int completed = 0;
    for (int depth = 1; depth <= MAX(1, maxDepth); ++depth) {
        NSMutableArray<NSString *> *line = [NSMutableArray array];
        int score = SearchPV(_board, _variant, depth, -100000, 100000, nodes, line, bestLine, 0);
        if (nodes <= 0 && depth > 1)
            break;
        previousScore = completed ? bestScore : score;
        bestScore = score;
        if (line.count)
            bestLine = [line copy];
        if (depth == 1)
            shallowBest = line.firstObject;
        completed = depth;
        if (abs(score) >= 49000 || nodes <= 0)
            break;
    }
    int mate = 0;
    if (abs(bestScore) >= 49000) {
        int plies = completed - (abs(bestScore) - 50000);
        int moves = MAX(1, (plies + 1) / 2);
        mate = (bestScore > 0) == white ? moves : -moves;
    }
    NSMutableDictionary *analysis = [@{
        @"score": @(white ? bestScore : -bestScore),
        @"mate": @(mate),
        @"pv": bestLine,
        @"depth": @(completed),
        @"volatility": @(abs(bestScore - previousScore)),
    } mutableCopy];
    if (shallowBest)
        analysis[@"shallowBest"] = shallowBest;
    return analysis;
}

@end
