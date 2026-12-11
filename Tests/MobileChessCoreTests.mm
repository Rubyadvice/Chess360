#import "MobileChessCore.h"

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

int main(void)
{
    @autoreleasepool {
        MobileChessCore *game = [[MobileChessCore alloc] initWithVariant:0];
        Require(game.legalMoves.count == 20 && game.whiteToMove, @"Starting move count and turn");
        Require(![game play:@"e2e5"] && game.moveCount == 0, @"Illegal moves leave the board intact");

        Play(game, @[@"e2e4", @"a7a6", @"e4e5", @"d7d5"]);
        Require([game.legalMoves containsObject:@"e5d6"], @"En passant was offered");
        Play(game, @[@"e5d6"]);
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
        puts("Mobile chess core tests passed.");
    }
}
