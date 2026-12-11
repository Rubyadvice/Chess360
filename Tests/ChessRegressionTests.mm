#import "MBCDocument.h"

#include <dlfcn.h>
#include <stdlib.h>

static void Require(BOOL condition, NSString *message)
{
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(EXIT_FAILURE);
    }
}

static void Play(MBCBoard *board, NSArray<NSString *> *moves)
{
    Class moveClass = NSClassFromString(@"MBCMove");
    for (NSString *notation in moves) {
        MBCMove *move = [moveClass moveFromEngineMove:notation];
        Require([move engineMove] != nil, notation);
        [board makeMove:move];
        [board commitMove];
    }
}

static void TestBoard(MBCBoard *board)
{
    [board startGame:kVarNormal];
    Play(board, @[@"e2e4"]);
    Require([board curPos]->fEnPassant == Square('e', 3), @"White double push sets en passant target");

    [board startGame:kVarNormal];
    Play(board, @[@"e2e4", @"a7a6", @"e4e5", @"d7d5"]);
    NSString *before = [board fen];
    Play(board, @[@"g1f3", @"g8f6"]);
    Require([board undoMoves:2], @"Two-ply takeback succeeds");
    Require([[board fen] isEqualToString:before] &&
            [board curPos]->fEnPassant == Square('d', 6), @"Takeback restores en passant");
    Play(board, @[@"e5d6"]);
    Require([board curContents:Square('d', 5)] == EMPTY && What([board curContents:Square('d', 6)]) == White(PAWN),
            @"Restored en passant captures the correct pawn");

    [board startGame:kVarNormal];
    Play(board, @[@"g1f3", @"g8f6", @"b1c3", @"b8c6"]);
    before = [board fen];
    Play(board, @[@"e2e4", @"e7e5"]);
    Require([board undoMoves:2] && [[board fen] isEqualToString:before] &&
            [before hasSuffix:@" - 4 3"], @"Takeback restores the halfmove clock");

    [board startGame:kVarNormal];
    NSArray *cycle = @[@"g1f3", @"g8f6", @"f3g1", @"f6g8"];
    Play(board, cycle);
    Require([board outcome] == kCmdNull, @"Two occurrences do not end the game");
    Play(board, cycle);
    Require([board outcome] == kCmdDraw, @"Three occurrences are recognized");
    Require([board undoMoves:2] && [board outcome] == kCmdNull, @"Takeback restores repetition history");

    NSString *setup = @"4k3/8/8/8/8/8/4p3/4K3 b - - 7 12";
    Require([board setFen:setup holding:nil moves:nil], @"Legacy FEN-only position loads");
    Require(![board whiteToMove] && [board numMoves] == 0 && [[board fen] isEqual:setup],
            @"FEN-only position preserves side and move counters");
    Require(![board setFen:@"8/8/8/8" holding:nil moves:nil] && [[board fen] isEqual:setup],
            @"Rejected FEN leaves the board intact");
}

static NSData *PropertyList(id root)
{
    return [NSPropertyListSerialization dataWithPropertyList:root
                                                       format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
}

static void TestDocument(MBCDocument *document)
{
    NSString *type = @"com.apple.chess.game";
    NSString *start = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    NSDictionary *legacy = @{@"Position": start, @"Variant": @"normal",
                             @"WhiteType": @"human", @"BlackType": @"human"};
    NSError *error = nil;
    Require([document readFromData:PropertyList(legacy) ofType:type error:&error],
            @"Legacy document without move or holding fields loads");

    NSArray *broken = @[
        @[], @{}, @{@"Position": @42}, @{@"Position": @"8/8/8/8"},
        @{@"Position": start, @"Holding": @"["}, @{@"Position": start, @"Moves": @{}},
        @{@"Moves": @"e2\n"}, @{@"Moves": @"e2e8\n"}, @{@"Moves": @"e7e5\n"},
        @{@"Position": start, @"Moves": @"e2e4\n"}, @{@"Moves": @"e1e2\n"},
        @{@"Variant": @"crazyhouse", @"Moves": @"P@e4\n"},
        @{@"Variant": @"suicide", @"Moves": @"e2e4\nd7d5\ng1f3\n"},
        @{@"Variant": @"losers", @"Moves": @"e2e4\nd7d5\ng1f3\n"},
        @{@"Position": start, @"White": @[]}, @{@"MatchID": @42},
        @{@"Position": start, @"InitialPosition": @"broken"},
    ];
    NSDictionary *before = [document.properties copy];
    for (id input in broken) {
        error = nil;
        Require(![document readFromData:PropertyList(input) ofType:type error:&error] &&
                error.code == NSFileReadCorruptFileError &&
                [document.properties isEqual:before],
                [NSString stringWithFormat:@"Malformed document rejected without changing the game: %@", input]);
    }

    NSDictionary *history = @{@"Position": @"rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1",
                              @"Moves": @"e2e4\r\n", @"Variant": @"normal"};
    Require([document readFromData:PropertyList(history) ofType:type error:nil] &&
            [document.properties[@"Moves"] isEqual:@"e2e4\n"],
            @"Legacy move history is accepted and normalized");

    NSDictionary *fromSetup = @{@"Variant": @"normal",
        @"InitialPosition": @"4k3/8/8/8/8/8/8/4K2R b - - 7 12",
        @"Position": @"8/4k3/8/8/8/8/8/4K2R w - - 8 13",
        @"Moves": @"e8e7\n"};
    Require([document readFromData:PropertyList(fromSetup) ofType:type error:nil] &&
            [document.properties[@"InitialPosition"] isEqual:fromSetup[@"InitialPosition"]],
            @"Move history from a custom setup survives document validation");
}

static void TestPGN(MBCDocument *document, MBCBoard *board, NSString *directory)
{
    [document setBoard:board];
    [board startGame:kVarNormal];
    [document.properties setObject:@"Match \"A\" \\ B\nFinal" forKey:@"Event"];
    [document.properties setObject:@"0-1" forKey:@"Result"];
    Play(board, @[@"f2f3", @"e7e5", @"g2g4", @"d8h4"]);
    NSString *position = [board fen];
    NSString *history = [board moves];

    NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"game.pgn"]];
    NSError *error = nil;
    Require([document writeToURL:url ofType:@"com.apple.chess.pgn" error:&error], @"PGN export succeeds");
    NSString *pgn = [NSString stringWithContentsOfURL:url encoding:NSISOLatin1StringEncoding error:&error];
    Require([pgn containsString:@"Qh4#"] && [pgn hasSuffix:@"\n0-1\n"] &&
            [pgn containsString:@"[Event \"Match \\\"A\\\" \\\\ B Final\"]"],
            @"PGN includes escaped tags, checkmate and the result");
    Require([[board fen] isEqual:position] && [[board moves] isEqual:history],
            @"Export leaves the live game intact");

    error = nil;
    url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"missing/game.pgn"]];
    Require(![document writeToURL:url ofType:@"com.apple.chess.pgn" error:&error] && error,
            @"An unavailable PGN destination returns an error");
    [board removeChessObservers];
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 3)
            return EXIT_FAILURE;
        if (!dlopen(argv[1], RTLD_NOW | RTLD_LOCAL)) {
            fprintf(stderr, "%s\n", dlerror());
            return EXIT_FAILURE;
        }

        // Instantiate the classes from the built app without launching AppKit's event loop.
        MBCBoard *board = [[NSClassFromString(@"MBCBoard") alloc] init];
        MBCDocument *document = [[NSClassFromString(@"MBCDocument") alloc] init];
        Require(board && document, @"Loaded the app's board and document classes");
        TestBoard(board);
        TestDocument(document);
        TestPGN(document, board, [NSString stringWithUTF8String:argv[2]]);
        puts("Chess board, saved-game and PGN regressions passed.");
    }
}
