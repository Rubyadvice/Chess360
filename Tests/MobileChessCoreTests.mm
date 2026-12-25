#import "MobileChessCore.h"
#include "FunSearch.h"
#include <random>

static void Require(BOOL condition, NSString *message)
{
    if (!condition) {
        fprintf(stderr, "%s\n", message.UTF8String);
        exit(EXIT_FAILURE);
    }
}

static void Play(MobileChessCore *game, NSArray<NSString *> *moves)
{
    for (NSString *move in moves)
        Require([game play:move], [NSString stringWithFormat:@"Expected a legal move: %@", move]);
}

static NSData *Setup(NSString *variant, NSString *fen, NSString *holding)
{
    NSDictionary *game = @{@"Variant": variant, @"Position": fen, @"Holding": holding, @"Moves": @""};
    return [NSPropertyListSerialization dataWithPropertyList:game format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
}

/// The fast search's rules: published move counts, then agreement with the app's own board.
static void TestFastSearch(void)
{
    struct { const char *fen; int depth; uint64_t count; } counts[] = {
        {"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", 5, 4865609},
        {"r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 4, 4085603},
        {"8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 5, 674624},
        {"r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 4, 422333},
        {"rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 4, 2103487},
        {"r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", 4, 3894594},
    };
    for (auto &test : counts) {
        fun::Position position;
        Require(position.setFEN(test.fen) && position.perft(test.depth) == test.count,
                [NSString stringWithFormat:@"Published move count: %s", test.fen]);
    }
    std::mt19937 random(7);
    int positions = 0;
    for (int round = 0; round < 60; ++round) {
        MobileChessCore *game = [[MobileChessCore alloc] initWithVariant:0];
        fun::Position position;
        for (int ply = 0; ply < 160 && [game.result isEqualToString:@"*"]; ++ply, ++positions) {
            NSMutableSet *mine = [NSMutableSet set];
            for (auto &move : position.legalMoves())
                [mine addObject:@(move.text().c_str())];
            Require([mine isEqualToSet:[NSSet setWithArray:game.legalMoves]] && position.inCheck() == game.inCheck,
                    [NSString stringWithFormat:@"Same legal moves as the board: %s", position.fen().c_str()]);
            NSString *move = game.legalMoves[random() % game.legalMoves.count];
            Require([game play:move] && position.play(move.UTF8String), @"Random game continues");
        }
    }
    MobileChessCore *mate = [[MobileChessCore alloc] initWithVariant:0];
    Play(mate, @[@"f2f3", @"e7e5", @"g2g4"]);
    EngineView *view = [mate candidateMovesAfter:@[] nodes:50000];
    Require([view.moves.firstObject.move isEqualToString:@"d8h4"] && view.moves.firstObject.mate == 1 &&
                view.moves[1].mate == 0 && view.moves.count == mate.legalMoves.count,
            @"Every move is scored, and only the mate counts as mate");
    for (int i = 0; i < 64; ++i)    // the app's bytes also carry moved and promoted flags
        Require(((const uint8_t *)view.squares.bytes)[i] == (((const uint8_t *)mate.squares.bytes)[i] & 15), @"Same pieces");
    Play(mate, @[@"a7a6"]);
    view = [mate candidateMovesAfter:@[@"a2a3"] nodes:50000];
    Require(!view.whiteToMove && [view.moves.firstObject.move isEqualToString:@"d8h4"], @"Looks at replies");
    Require(![mate candidateMovesAfter:@[@"a2a5"] nodes:50000], @"A bad line has no view");
    MobileChessCore *promotion = [[MobileChessCore alloc] initWithVariant:0];
    Play(promotion, @[@"a2a4", @"b7b5", @"a4b5", @"a7a6", @"b5a6", @"c8b7", @"a6b7", @"h7h6", @"b7a8q"]);
    view = [promotion candidateMovesAfter:@[] nodes:20000];
    Require(view.moves.count == promotion.legalMoves.count && !view.whiteToMove, @"Play goes on after White promotes");
    fun::Position hanging;
    hanging.setFEN("4k3/8/3p4/4n3/8/5N2/8/4K3 w - - 0 1");
    Require(hanging.exchange(36, 0) == 0, @"A defended knight is an even trade");
    hanging.setFEN("4k3/8/8/4n3/8/5N2/8/4K3 w - - 0 1");
    Require(hanging.exchange(36, 0) == 320, @"An undefended knight is a gain");

    fun::Searcher searcher;
    int depths = 0, total = 0;
    CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    for (auto &test : counts) {
        fun::Position position;
        position.setFEN(test.fen);
        fun::Analysis analysis = searcher.analyse(position, fun::Limits());
        depths += analysis.depth;
        total += analysis.nodes;
    }
    double seconds = CFAbsoluteTimeGetCurrent() - started;
    printf("Fast search: %d positions agree; average depth %.1f in %.0f ms (%.1f M nodes/s)\n", positions,
           depths / 6.0, seconds / 6 * 1000, total / seconds / 1e6);
}

int main(void)
{
    @autoreleasepool {
        TestFastSearch();
        MobileChessCore *game = [[MobileChessCore alloc] initWithVariant:0];
        Require(game.legalMoves.count == 20 && game.whiteToMove, @"Starting move count and turn");
        Require(![game play:@"e2e5"] && game.moveCount == 0, @"Illegal moves leave the board intact");

        Play(game, @[@"e2e4", @"a7a6", @"e4e5", @"d7d5"]);
        Require([game.legalMoves containsObject:@"e5d6"], @"En passant was offered");
        Play(game, @[@"e5d6"]);
        Require([game.moveNotations isEqual:(@[@"e2e4", @"a7a6", @"e4e5", @"d7d5", @"e5d6"])],
                @"Move notations replay the game in engine format");
        Require([game undo:1] && [game.legalMoves containsObject:@"e5d6"], @"En passant is restored after undo");

        NSData *saved = [game gameDataWithWhiteHuman:YES blackHuman:NO];
        MobileChessCore *reopened = [[MobileChessCore alloc] initWithVariant:3];
        Require([reopened loadGameData:saved] && reopened.variant == 0 &&
                [reopened.squares isEqual:game.squares] && [reopened.legalMoves isEqual:game.legalMoves],
                @"Native saves restore the same pieces, variant, and legal moves");
        Require(![reopened loadGameData:[@"bad game" dataUsingEncoding:NSUTF8StringEncoding]] &&
                [reopened.squares isEqual:game.squares], @"A malformed save leaves the game intact");

        Require([game finishWithResult:@"1/2-1/2"], @"Agreed draw ends an active game");
        Require([reopened loadGameData:[game gameDataWithWhiteHuman:YES blackHuman:NO]] &&
                [reopened.result isEqualToString:@"1/2-1/2"] && ![reopened play:@"g1f3"],
                @"A saved non-position result survives reopening");

        game = [[MobileChessCore alloc] initWithVariant:0];
        Require([game loadGameData:Setup(@"normal", @"4k3/8/8/8/8/8/8/R3K2R w KQ - 0 1", @"[] []")],
                @"Loads a legal castling position");
        Require([game.legalMoves containsObject:@"e1g1"] && [game.legalMoves containsObject:@"e1c1"],
                @"Both castling moves are offered");
        Play(game, @[@"e1g1"]);
        NSData *castledBoard = game.squares;
        const uint8_t *squares = static_cast<const uint8_t *>(castledBoard.bytes);
        Require((squares[6] & 7) == 1 && (squares[5] & 7) == 5, @"Castling moves the king and rook");

        Require([game loadGameData:Setup(@"normal", @"4k3/P7/8/8/8/8/8/4K3 w - - 0 1", @"[] []")],
                @"Loads a promotion position");
        Require([game.legalMoves containsObject:@"a7a8n"] && ![game.legalMoves containsObject:@"a7a8"],
                @"Promotion requires choosing a valid piece");
        Play(game, @[@"a7a8n"]);
        Require((((const uint8_t *)game.squares.bytes)[56] & 7) == 4, @"Underpromotion creates a knight");

        game = [[MobileChessCore alloc] initWithVariant:1];
        Play(game, @[@"e2e4", @"d7d5", @"e4d5", @"g8f6", @"P@e4"]);
        Require([game undo:1] && [game.legalMoves containsObject:@"P@e4"], @"Crazyhouse drops and takebacks");

        for (NSInteger variant = 2; variant <= 3; ++variant) {
            game = [[MobileChessCore alloc] initWithVariant:variant];
            Play(game, @[@"e2e4", @"d7d5"]);
            Require([game.legalMoves isEqual:@[@"e4d5"]], @"Captures are mandatory in antichess");
        }

        game = [[MobileChessCore alloc] initWithVariant:0];
        Play(game, @[@"f2f3", @"e7e5", @"g2g4"]);
        NSString *best = [game bestMoveAtLevel:1];
        Require([best isEqualToString:@"d8h4"] && game.moveCount == 3, @"Computer finds mate without changing the board");
        Play(game, @[best]);
        NSData *pgn = [game pgnDataWithWhiteHuman:YES blackHuman:NO];
        NSString *exportedPGN = [[NSString alloc] initWithData:pgn encoding:NSUTF8StringEncoding];
        Require([game.result isEqualToString:@"0-1"] && [exportedPGN containsString:@"Qh4#"], @"Mobile PGN records checkmate");
        game = [[MobileChessCore alloc] initWithVariant:0];
        Play(game, @[@"f2f3", @"e7e5", @"g2g4"]);
        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        NSDictionary *analysis = [game analyzeWithDepth:3 nodes:30000];
        Require([analysis[@"mate"] integerValue] == -1 && [[analysis[@"pv"] firstObject] isEqualToString:@"d8h4"] &&
                    [analysis[@"score"] integerValue] <= -49000 && game.moveCount == 3,
                @"Analysis reports Black's mate in one with its line");
        game = [[MobileChessCore alloc] initWithVariant:0];
        Play(game, @[@"e2e4", @"d7d5", @"e4d5", @"d8d5"]);
        analysis = [game analyzeWithDepth:3 nodes:30000];
        Require([analysis[@"pv"] count] >= 2 && [analysis[@"mate"] integerValue] == 0 &&
                    labs([analysis[@"score"] integerValue]) < 400 && game.moveCount == 4,
                @"Analysis of a quiet position gives a line and a modest score");
        printf("Analysis depth %ld in %.0f ms\n", (long)[analysis[@"depth"] integerValue],
               (CFAbsoluteTimeGetCurrent() - started) * 1000);
        game = [[MobileChessCore alloc] initWithVariant:0];
        Play(game, @[@"e2e4", @"e7e5", @"d1h5", @"b8c6", @"f1c4", @"g8f6", @"h5f7"]);
        analysis = [game analyzeWithDepth:3 nodes:30000];
        Require([analysis[@"score"] integerValue] >= 49000 && [analysis[@"pv"] count] == 0,
                @"Analysis of a finished game reports the result");
        puts("Mobile chess core tests passed.");
    }
}
