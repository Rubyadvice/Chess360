/*
	File:		MBCBoard.mm
	Contains:	Implementation of fundamental board and move classes
	Copyright:	© 2003-2024 by Apple Inc., all rights reserved.

	IMPORTANT: This Apple software is supplied to you by Apple Computer,
	Inc.  ("Apple") in consideration of your agreement to the following
	terms, and your use, installation, modification or redistribution of
	this Apple software constitutes acceptance of these terms.  If you do
	not agree with these terms, please do not use, install, modify or
	redistribute this Apple software.
	
	In consideration of your agreement to abide by the following terms,
	and subject to these terms, Apple grants you a personal, non-exclusive
	license, under Apple's copyrights in this original Apple software (the
	"Apple Software"), to use, reproduce, modify and redistribute the
	Apple Software, with or without modifications, in source and/or binary
	forms; provided that if you redistribute the Apple Software in its
	entirety and without modifications, you must retain this notice and
	the following text and disclaimers in all such redistributions of the
	Apple Software.  Neither the name, trademarks, service marks or logos
	of Apple Inc. may be used to endorse or promote products
	derived from the Apple Software without specific prior written
	permission from Apple.  Except as expressly stated in this notice, no
	other rights or licenses, express or implied, are granted by Apple
	herein, including but not limited to any patent rights that may be
	infringed by your derivative works or by other works in which the
	Apple Software may be incorporated.
	
	The Apple Software is provided by Apple on an "AS IS" basis.  APPLE
	MAKES NO WARRANTIES, EXPRESS OR IMPLIED, INCLUDING WITHOUT LIMITATION
	THE IMPLIED WARRANTIES OF NON-INFRINGEMENT, MERCHANTABILITY AND
	FITNESS FOR A PARTICULAR PURPOSE, REGARDING THE APPLE SOFTWARE OR ITS
	USE AND OPERATION ALONE OR IN COMBINATION WITH YOUR PRODUCTS.
	
	IN NO EVENT SHALL APPLE BE LIABLE FOR ANY SPECIAL, INDIRECT,
	INCIDENTAL OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
	PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
	PROFITS; OR BUSINESS INTERRUPTION) ARISING IN ANY WAY OUT OF THE USE,
	REPRODUCTION, MODIFICATION AND/OR DISTRIBUTION OF THE APPLE SOFTWARE,
	HOWEVER CAUSED AND WHETHER UNDER THEORY OF CONTRACT, TORT (INCLUDING
	NEGLIGENCE), STRICT LIABILITY OR OTHERWISE, EVEN IF APPLE HAS BEEN
	ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
*/
#import "MBCBoard.h"
#import "MBCEngineCommands.h"
#import "MBCMoveGenerator.h"
#import "MBCPlayer.h"

#import <string.h>
#include <ctype.h>
#include <limits.h>

@protocol MBCBoardDocument
- (MBCVariant)variant;
@end

static void BoardInvariantFailure(NSString *message, id document)
{
    fprintf(stderr, "%s in game %p\n", message.UTF8String, document);
    abort();
}

NSString *  gVariantName[] = {
	@"normal", @"crazyhouse", @"suicide", @"losers", nil
};

const char  gVariantChar[]	= "nzsl";

const MBCSide gHumanSide[]  = {
    kBothSides, kWhiteSide, kBlackSide, kNeitherSide, kBothSides
};

const MBCSide gEngineSide[] = {
    kNeitherSide, kBlackSide, kWhiteSide, kBothSides, kNeitherSide
};

MBCPiece Captured(MBCPiece victim)
{
	victim = Opposite(victim & ~kPieceMoved);
	if (Promoted(victim))	// Captured promoted pieces revert to pawns
		return Matching(victim, PAWN);
	else
		return victim;
}

static const char * sPieceChar = " KQBNRP";

@implementation MBCMove

- (id) initWithCommand:(MBCMoveCode)command;
{
	fCommand	=	command;
	fFromSquare	=	kInvalidSquare;
	fToSquare	=	kInvalidSquare;
	fPiece		=	EMPTY;
	fPromotion	= 	EMPTY;
	fVictim		= 	EMPTY;
	fCastling	=	kUnknownCastle;
	fEnPassant	= 	NO;
	fAnimate	=	YES;
	
	return self;
}

+ (id) newWithCommand:(MBCMoveCode)command
{
	return [[MBCMove alloc] initWithCommand:command];
}

+ (id) moveWithCommand:(MBCMoveCode)command
{
	return [[MBCMove newWithCommand:command] autorelease];
}

- (id) initFromCompactMove:(MBCCompactMove)move
{
	[self initWithCommand:MBCMoveCode(move >> 24)];
	
	switch (fCommand) {
	case kCmdMove:	
	case kCmdPMove:
		fFromSquare	= (move >> 16) & 0xFF;
		fToSquare	= (move >> 8)  & 0xFF;
		fPromotion	= move & 0xFF;
		break;
	case kCmdDrop:
	case kCmdPDrop:
		fToSquare	= (move >> 8)  & 0xFF;
		fPiece		= move & 0xFF;
		break;
	default:
		break;
	}

	return self;
}

+ (id) newFromCompactMove:(MBCCompactMove)move
{
	return [[MBCMove alloc] initFromCompactMove:move];
}

+ (id) moveFromCompactMove:(MBCCompactMove)move
{
	return [[MBCMove newFromCompactMove:move] autorelease];
}

static MBCSquare ParseSquare(const char *coordinate)
{
    if (coordinate[0] < 'a' || coordinate[0] > 'h' ||
        coordinate[1] < '1' || coordinate[1] > '8')
        return kInvalidSquare;
    return Square(coordinate[0], coordinate[1] - '0');
}

static MBCPiece ParsePiece(char letter)
{
    const char *pieces = " KQBNRP  kqbnrp";
    const char *found = letter && letter != ' ' ? strchr(pieces, letter) : NULL;
    return found ? static_cast<MBCPiece>(found - pieces) : EMPTY;
}

- (id)initFromEngineMove:(NSString *)engineMove
{
    [self initWithCommand:kCmdNull];
    const char *move = [engineMove UTF8String];
    NSUInteger length = [engineMove lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (!move || (length != 4 && length != 5) || strlen(move) != length)
        return self;

    fToSquare = ParseSquare(move + 2);
    if (fToSquare == kInvalidSquare)
        return self;
    if (move[1] == '@') {
        fPiece = ParsePiece(move[0]);
        if (length == 4 && Piece(fPiece) >= QUEEN && Piece(fPiece) <= PAWN)
            fCommand = kCmdDrop;
    } else {
        fFromSquare = ParseSquare(move);
        if (length == 5) {
            fPromotion = ParsePiece(move[4]);
            if (Piece(fPromotion) < KING || Piece(fPromotion) > ROOK)
                return self;
        }
        if (fFromSquare != kInvalidSquare && fFromSquare != fToSquare)
            fCommand = kCmdMove;
    }
    return self;
}

+ (id) newFromEngineMove:(NSString *)engineMove
{
	return [[MBCMove alloc] initFromEngineMove:engineMove];
}

+ (id) moveFromEngineMove:(NSString *)engineMove
{
	return [[MBCMove newFromEngineMove:engineMove] autorelease];
}

+ (BOOL)compactMoveIsWin:(MBCCompactMove)move
{
    switch (move >> 24) {
    case kCmdWhiteWins:
    case kCmdBlackWins:
        return YES;
    default:
        return NO;
    }
}

NSString * sPieceLetters[] = {
	@"",
	@"king_letter",
	@"queen_letter",
	@"bishop_letter",
	@"knight_letter",
	@"rook_letter",
	@"pawn_letter"
};

- (NSString *) pieceLetter:(MBCPiece)piece forDrop:(BOOL)drop
{
	piece = Piece(piece);
	if (!drop && piece==PAWN)
		return @" ";
	else
		return NSLocalizedString(sPieceLetters[piece], 
								 "Piece Letter");
}

- (NSString *) localizedText
{
    NSString * origin       = [self origin];
    NSString * operation    = [self operation];
    NSString * destination  = [self destinationForTitle:YES];
    NSString * check        = [self check];
    NSString * text;
    if ([origin length] || [destination length])
        text = [NSString localizedStringWithFormat:NSLocalizedString(@"title_move_fmt", "%@%@%@"),
                origin, operation, destination];
    else 
        text = operation;
    if ([check length])
        text = [NSString localizedStringWithFormat:NSLocalizedString(@"title_check_fmt", @"%@%@"),
                text, check];
    
    return text;
}

- (NSString *) origin
{
	switch (fCommand) {
	case kCmdMove:
	case kCmdPMove:
		if (fCastling != kNoCastle)
			return @"";
		else 
			return [NSString localizedStringWithFormat:NSLocalizedString(@"move_origin_fmt", @"%@%c%c"),
					[self pieceLetter:fPiece forDrop:NO],
					Col(fFromSquare), Row(fFromSquare)+'0'];
	case kCmdDrop:
	case kCmdPDrop:
		return [NSString localizedStringWithFormat:NSLocalizedString(@"drop_origin_fmt", @"%@"),
				[self pieceLetter:fPiece forDrop:YES]];
	default:
		return @"";
	}
}

- (NSString *) operation
{
	UniChar op = fVictim ? 0x00D7 : '-';
	switch (fCommand) {
	case kCmdMove:
	case kCmdPMove:
		switch (fCastling) {
		case kCastleQueenside:
			return @"0 - 0 - 0";
		case kCastleKingside:
			return @"0 - 0";
		default:
			break;
		}
		break;
	case kCmdDrop:
	case kCmdPDrop:
		op = '@';
		break;
	default:
		op = ' ';
		break;
	}
	return [NSString localizedStringWithFormat:NSLocalizedString(@"operation_fmt", @"%C"), op];
}

- (NSString *) destinationForTitle:(BOOL)forTitle
{
    NSString * check = [self check];
    NSString * text;
	if (fCastling != kNoCastle && fCastling != kUnknownCastle)
		return check;
	else if (fPromotion)
		text = [NSString localizedStringWithFormat:NSLocalizedString(@"promo_dest_fmt", @"%c%c=@%"),
                    Col(fToSquare), Row(fToSquare)+'0', [self pieceLetter:fPromotion forDrop:NO]];
	else
		text = [NSString localizedStringWithFormat:NSLocalizedString(@"move_dest_fmt", @"%c%c"),
                    Col(fToSquare), Row(fToSquare)+'0']; 
    if ([check length])
        return [NSString localizedStringWithFormat:NSLocalizedString(@"dest_check_fmt", @"%@ %@"),
                text, check];
    else 
        return text;
}

- (NSString *) destination
{
    return [self destinationForTitle:NO];
}

- (NSString *) check
{
    if (fCheckMate)
        return NSLocalizedString(@"move_is_checkmate", @"­");
    else if (fCheck)
        return NSLocalizedString(@"move_is_check", @"+");
    else
        return @"";
}

- (NSString *) engineMove
{
	const char * piece	= " KQBNRP  kqbnrp ";

#define SQUARETOCOORD(sq) 	Col(sq), Row(sq)+'0'

	switch (fCommand) {
	case kCmdMove:
		if (fPromotion) 
			return [NSString stringWithFormat:@"%c%c%c%c%c\n", 
							 SQUARETOCOORD(fFromSquare),
							 SQUARETOCOORD(fToSquare),
							 piece[fPromotion&15]];
		else
			return [NSString stringWithFormat:@"%c%c%c%c\n", 
							 SQUARETOCOORD(fFromSquare),
							 SQUARETOCOORD(fToSquare)];
	case kCmdDrop:
		return [NSString stringWithFormat:@"%c@%c%c\n", 
						 piece[fPiece&15],
						 SQUARETOCOORD(fToSquare)];
		break;
	default:
		return nil;
	}	
}

@end

bool MBCPieces::NoPieces(MBCPieceCode color)
{
    color = (MBCPieceCode)Opposite(Color(color));
    
    return fInHand[color+QUEEN]  == 1
        && fInHand[color+BISHOP] == 2
        && fInHand[color+KNIGHT] == 2
        && fInHand[color+ROOK]   == 2
        && fInHand[color+PAWN]   == 8;
}

@implementation MBCBoard

- (id)init
{
    if (self = [super init])
        fObservers = [[NSMutableArray alloc] init];
    
    return self;
}

- (void)removeChessObservers
{
    NSNotificationCenter * notificationCenter = [NSNotificationCenter defaultCenter];
    [fObservers enumerateObjectsUsingBlock:^(id obj, NSUInteger idx, BOOL *stop) {
        [notificationCenter removeObserver:obj];
    }];
    [fObservers removeAllObjects];
}

- (void)dealloc
{
    [self removeChessObservers];
    [fObservers release];
    [fMoves release];
    [fInitialFen release];
    [fInitialHolding release];
    [super dealloc];
}

- (void)setDocument:(id<MBCBoardDocument>)doc
{
    fDocument   = doc;

	[self resetWithVariant:[doc variant]];
    
    [self removeChessObservers];
    [fObservers addObject:
     [[NSNotificationCenter defaultCenter]
        addObserverForName:MBCGameLoadNotification object:doc
        queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            NSDictionary * dict    = [note userInfo];
            NSString *     fen     = [dict objectForKey:@"Position"];
            NSString *     holding = [dict objectForKey:@"Holding"];
            NSString *     moves   = [dict objectForKey:@"Moves"];
            if (fen.length > 0 || moves.length > 0) {
                fVariant = [doc variant];
                [self setFen:fen holding:holding moves:moves
                  initialFen:[dict objectForKey:@"InitialPosition"]
              initialHolding:[dict objectForKey:@"InitialHolding"]];
            }
        }]];
}

- (void) resetWithVariant:(MBCVariant)variant
{
	memset(fCurPos.fBoard, EMPTY, 64);
	memset(fCurPos.fInHand, 0, 16);
    fCurPos.fEnPassant = kInvalidSquare;
    fInitialPly = 0;
    [fInitialFen release];
    fInitialFen = nil;
    [fInitialHolding release];
    fInitialHolding = nil;

	/* White pieces */
	fCurPos.fBoard[Square('a',1)] = White(ROOK);
	fCurPos.fBoard[Square('b',1)] = White(KNIGHT);
	fCurPos.fBoard[Square('c',1)] = White(BISHOP);
	fCurPos.fBoard[Square('d',1)] = White(QUEEN);
	fCurPos.fBoard[Square('e',1)] = White(KING);
	fCurPos.fBoard[Square('f',1)] = White(BISHOP);
	fCurPos.fBoard[Square('g',1)] = White(KNIGHT);
	fCurPos.fBoard[Square('h',1)] = White(ROOK);
	fCurPos.fBoard[Square('a',2)] = White(PAWN);
	fCurPos.fBoard[Square('b',2)] = White(PAWN);
	fCurPos.fBoard[Square('c',2)] = White(PAWN);
	fCurPos.fBoard[Square('d',2)] = White(PAWN);
	fCurPos.fBoard[Square('e',2)] = White(PAWN);
	fCurPos.fBoard[Square('f',2)] = White(PAWN);
	fCurPos.fBoard[Square('g',2)] = White(PAWN);
	fCurPos.fBoard[Square('h',2)] = White(PAWN);

	/* Black pieces */
	fCurPos.fBoard[Square('a',7)] = Black(PAWN);
	fCurPos.fBoard[Square('b',7)] = Black(PAWN);
	fCurPos.fBoard[Square('c',7)] = Black(PAWN);
	fCurPos.fBoard[Square('d',7)] = Black(PAWN);
	fCurPos.fBoard[Square('e',7)] = Black(PAWN);
	fCurPos.fBoard[Square('f',7)] = Black(PAWN);
	fCurPos.fBoard[Square('g',7)] = Black(PAWN);
	fCurPos.fBoard[Square('h',7)] = Black(PAWN);
	fCurPos.fBoard[Square('a',8)] = Black(ROOK);
	fCurPos.fBoard[Square('b',8)] = Black(KNIGHT);
	fCurPos.fBoard[Square('c',8)] = Black(BISHOP);
	fCurPos.fBoard[Square('d',8)] = Black(QUEEN);
	fCurPos.fBoard[Square('e',8)] = Black(KING);
	fCurPos.fBoard[Square('f',8)] = Black(BISHOP);
	fCurPos.fBoard[Square('g',8)] = Black(KNIGHT);
	fCurPos.fBoard[Square('h',8)] = Black(ROOK);

	fPrvPos		= fCurPos;
	fVariant	= variant;
	fMoveClock	= 0;

	[fMoves release];
	fMoves	= [[NSMutableArray alloc] init];

	fPromotion[0] = QUEEN;
	fPromotion[1] = QUEEN;
}

- (void) startGame:(MBCVariant)variant
{
	[self resetWithVariant:variant];
}

- (MBCPiece) curContents:(MBCSquare)square
{
	return fCurPos.fBoard[square];
}

- (MBCPiece) oldContents:(MBCSquare)square
{
	return fPrvPos.fBoard[square];
}

- (int) curInHand:(MBCPiece)piece
{
	return fCurPos.fInHand[piece];
}

- (int) oldInHand:(MBCPiece)piece
{
	return fPrvPos.fInHand[piece];
}

//
// After every move, pieces on the board and in hand have to balance out
//
- (void) consistencyCheck
{
	char	inventory[8];

	memset(inventory, 0, 8);
	
	inventory[PAWN]		= 16;
	inventory[ROOK]		=  4;
	inventory[KNIGHT]	=  4;
	inventory[BISHOP]	=  4;
	inventory[QUEEN]	=  2;
	inventory[KING]		=  2;

	for (MBCPiece * p = fCurPos.fBoard; p < fCurPos.fBoard+64; ++p) {
		MBCPiece piece = *p;
		--inventory[Promoted(piece) ? PAWN : Piece(piece)];
	}
	for (int i = 1; i < 8; ++i) {
		inventory[i] -= fCurPos.fInHand[i]+fCurPos.fInHand[i|kBlackPiece];
		if (inventory[i]) 
            BoardInvariantFailure([NSString localizedStringWithFormat:@"Board consistency check: %d %d\n", i, inventory[i]],
                     fDocument);
	}
#if 0
	MBCMoveGenerator	logMoves([MBCDebugMoveBuilder debugMoveBuilder], 
								 fVariant, 0);
	logMoves.Generate([self whiteToMove], fCurPos);
	if (logMoves.InCheck([self whiteToMove], fCurPos))
		NSLog(@"Check!");
#endif
}

- (void) makeMove:(MBCMove *)move
{	
	//
	// Ignore everything except moves & drops
	//
	if (move->fCommand != kCmdMove && move->fCommand != kCmdDrop)
		return;

	//
	// Make the move on the board
	//
	MBCSquare	toSquare	= move->fToSquare;
	MBCSquare	fromSquare	= move->fFromSquare;
	MBCPiece * 	board		= fCurPos.fBoard;
	char *		inHand		= fCurPos.fInHand;
	MBCPiece    piece       = EMPTY;
    move->fPositionBeforeMove = fCurPos;
    move->fClockBeforeMove = fMoveClock;
    move->fVictim = EMPTY;
    move->fEnPassant = NO;
    move->fCheck = NO;
    move->fCheckMate = NO;
    fCurPos.fEnPassant = kInvalidSquare;

	if (move->fCommand == kCmdMove) {
		move->fPiece = board[fromSquare];
		[self tryCastling:move];
		[self tryPromotion:move];
        piece = move->fPromotion;
		if (!piece) { 
			//
			// Not a pawn promotion, piece stays the same
			//
			piece = move->fPiece;
		} else { 
			//
			// Pawn promotion
			//
			move->fPromotion = 
				Piece(piece) | Color(move->fPiece) | kPromoted;
			piece = move->fPromotion | kPieceMoved;
		}
		if (MBCPiece victim = board[toSquare]) {
			//
			// Record captured piece
			//
			move->fVictim = victim;
			++inHand[Captured(victim)];
		} else if (Piece(move->fPiece) == PAWN && toSquare == move->fPositionBeforeMove.fEnPassant) {
			//
			// En passant capture
			//
			MBCSquare victimSquare  = Square(Col(toSquare), Row(fromSquare));
			MBCPiece  victim		= board[victimSquare];
			move->fVictim 			= victim;
			++inHand[Captured(victim)];
			board[victimSquare] 	= EMPTY;
			move->fEnPassant		= YES;
		}
		if (move->fVictim || Piece(move->fPiece) == PAWN)
			fMoveClock	= 0;
		else 
			fMoveClock += fMoveClock < INT_MAX;
		board[fromSquare] = EMPTY;
		unsigned row = Row(toSquare);
		switch (move->fCastling) {
		case kUnknownCastle:
		case kNoCastle:
			break;
		case kCastleQueenside:
			board[Square('d', row)] = board[Square('a', row)] | kPieceMoved;
			board[Square('a', row)] = EMPTY;
			break;
		case kCastleKingside:
			board[Square('f', row)] = board[Square('h', row)] | kPieceMoved;
			board[Square('h', row)] = EMPTY;
			break;
		}
		piece			   |= kPieceMoved;
		if (!move->fVictim && Piece(piece) == PAWN && 
			abs(int(Row(fromSquare)) - int(Row(toSquare))) == 2
		)
			fCurPos.fEnPassant	= Square(Col(fromSquare), 
										 (Row(fromSquare)+Row(toSquare))/2);
	} else { 
		//
		// Drop, deplete in hand pieces. A dropped piece is not considered
		// to have moved yet.
		//
		piece	= move->fPiece;
        fMoveClock = 0;
		if (--inHand[move->fPiece] < 0)
            BoardInvariantFailure([NSString localizedStringWithFormat:@"Dropping non-existent %c",
                      sPieceChar[Piece(move->fPiece)]], 
                     fDocument);
    
	}
	board[toSquare] = piece;

	//
	// Record the move made in undo buffer
	//
	[fMoves addObject:move];
    
    //
    // Is the move a check?
    //
    if (fVariant != kVarSuicide) {
        MBCMoveGenerator	checkChecker(nil, fVariant, 0);
        if ((move->fCheck = checkChecker.InCheck([self whiteToMove], fCurPos)))
            move->fCheckMate = checkChecker.InCheckMate([self whiteToMove], fCurPos);
    }
    
	if (!fInitialFen) [self consistencyCheck];
}

- (MBCCastling) tryCastling:(MBCMove *)move
{
	move->fCastling			= kNoCastle;

	MBCSquare   fromSquare 	= move->fFromSquare;
	MBCPiece * 	board		= fCurPos.fBoard;
	MBCPiece	king 		= move->fPiece;

	if (Piece(king) != KING || king & kPieceMoved) 
		return kNoCastle;
	MBCPieceCode 	kingColor = Color(king);
	unsigned 		row = Row(move->fToSquare);
	if (fVariant == kVarSuicide || fromSquare != Square('e', row))
		return kNoCastle;
		
	//
	// These comparisons will fail if the rook has kPieceMoved set, which
	// they should.
	//
	switch (Col(move->fToSquare)) {
	case 'c':	// Queenside castle
		if (board[Square('a', row)] != Matching(kingColor, ROOK)
		 || board[Square('b', row)] != EMPTY
		 || board[Square('c', row)] != EMPTY
		 || board[Square('d', row)] != EMPTY
		)
			return kNoCastle;
		else
			return move->fCastling = kCastleQueenside;
	case 'g':	// Kingside castle
		if (board[Square('h', row)] != Matching(kingColor, ROOK)
		 || board[Square('g', row)] != EMPTY
		 || board[Square('f', row)] != EMPTY
		)
			return kNoCastle;
		else
			return move->fCastling = kCastleKingside;
	default:
		return kNoCastle;
	}
}

- (void)tryPromotion:(MBCMove *)move
{
	if (move->fCommand == kCmdMove 
	  && Piece(fCurPos.fBoard[move->fFromSquare]) == PAWN
    )
		//
		// Possibly a promotion where we need to fill in the piece
		//
		switch (Row(move->fToSquare)) {
		case 1:
			//
			// Black promotion
			//
			if (!move->fPromotion)
				move->fPromotion = fPromotion[0];
			break;
		case 8:
			//
			// White promotion
			//
			if (!move->fPromotion)
				move->fPromotion = fPromotion[1]; 
			break;
		default:
			move->fPromotion = EMPTY;
			break;
		}
}

- (MBCSide)sideOfMove:(MBCMove *)move
{
    switch (move->fCommand) {
    case kCmdWhiteWins:
        return kWhiteSide;
    case kCmdBlackWins:
        return kBlackSide;
    case kCmdDraw:
        return [self whiteToMove] ? kBlackSide : kWhiteSide;
    default:
        return Color(move->fPiece)==kWhitePiece ? kWhiteSide : kBlackSide;
    }
}

- (BOOL) reachFromCol:(char)fromCol row:(unsigned)fromRow
			 deltaCol:(int)colDelta row:(int)rowDelta
				steps:(int)steps
{
	if (steps < 0)
		steps = -steps;
	while (--steps > 0) 
		if (fCurPos.fBoard[Square(fromCol += colDelta, fromRow += rowDelta)])
			return NO; // Occupied square in between

	return YES;
}

- (BOOL) reachDiagonalFromCol:(char)fromCol row:(unsigned)fromRow
						toCol:(char)toCol row:(unsigned)toRow
{
	int colDiff	= toCol - fromCol;
	int rowDiff	= (int)toRow - (int)fromRow;

	if (colDiff != rowDiff && colDiff != -rowDiff)
		return NO;	// Not on same diagonal

	return [self reachFromCol:fromCol row:fromRow 
				 deltaCol:(colDiff<0 ? -1 : 1) row:(rowDiff<0 ? -1 : 1)
				 steps:colDiff];
}

- (BOOL) reachStraightFromCol:(char)fromCol row:(unsigned)fromRow
						toCol:(char)toCol row:(unsigned)toRow
{
	if (fromRow==toRow)
		return [self reachFromCol:fromCol row:fromRow 
					 deltaCol:(toCol<fromCol ? -1 : 1) row:0 
					 steps:toCol-fromCol];
	else if (fromCol==toCol)
		return [self reachFromCol:fromCol row:fromRow 
					 deltaCol:0 row:(toRow<fromRow ? -1 : 1)
					 steps:toRow-fromRow];
	else
		return NO;
}

- (MBCUnique) disambiguateMove:(MBCMove *)move
{
	MBCSquare 	from	= move->fFromSquare;
	unsigned	fromRow	= Row(from);
	char		fromCol	= Col(from);
	MBCSquare 	to		= move->fToSquare;
	unsigned	toRow	= Row(to);
	char		toCol	= Col(to);
	MBCPiece 	piece	= fCurPos.fBoard[from];
	MBCUnique	unique	= 0;

	for (char col = 'a'; col < 'i'; ++col)
		for (unsigned row = 1; row<9; ++row) {
			if (col == fromCol && row == fromRow)
				continue;	// Same as from square
			if (col == toCol && row == toRow)
				continue;	// Same as to square
			if ((fCurPos.fBoard[Square(col, row)] ^ piece) & 15) 
				continue;	// Not a matching piece
			switch (Piece(piece)) {
			case PAWN: 
				//
				// The only column ambiguities can exist with captures
				//
				if (fromRow == row && toCol-fromCol == col-toCol)
					break;	
				continue;
			case KING: // Multiple kings? Only in suicide
				if (col>=toCol-1 && col<=toCol+1 && row>=toRow-1 && row<=toRow+1)
					break;
				continue;
			case KNIGHT: 
				if (col == toCol-1 || col == toCol+1) {
					if (row == toRow-2 || row == toRow+2)
						break;
				} else if (col == toCol-2 || col == toCol+2) {
					if (row == toRow-1 || row == toRow+1)
						break;
				}
				continue;
			case BISHOP:
				if ([self reachDiagonalFromCol:col row:row toCol:toCol row:toRow])
					break;
				continue;
			case QUEEN:
				if ([self reachDiagonalFromCol:col row:row toCol:toCol row:toRow])
					break;
				// Fall through
			case ROOK:
				if ([self reachStraightFromCol:col row:row toCol:toCol row:toRow])
					break;
				continue;
			default:
				continue;
			}
			unique	|= kMatchingPieceExists;
			if (row == fromRow)
				unique	|= kMatchingPieceOnSameRow;
			if (col == fromCol)
				unique	|= kMatchingPieceOnSameCol;
		}	
	return unique;
}

- (bool)undoMoves:(int)numMoves
{
    if (numMoves < 0 || NSUInteger(numMoves) > fMoves.count)
        return false;
    if (numMoves == 0)
        return true;

    NSUInteger firstRemoved = fMoves.count - numMoves;
    MBCMove *move = [fMoves objectAtIndex:firstRemoved];
    fCurPos = move->fPositionBeforeMove;
    fMoveClock = move->fClockBeforeMove;
    [fMoves removeObjectsInRange:NSMakeRange(firstRemoved, numMoves)];
    [self commitMove];
    return true;
}

- (BOOL)whiteToMove
{
    return (fInitialPly + fMoves.count) % 2 == 0;
}

- (NSString *)initialFen { return fInitialFen; }
- (NSString *)initialHolding { return fInitialHolding; }

static unsigned CastlingRights(const MBCPieces &position)
{
    unsigned rights = 0;
    for (int color = 0; color < 2; ++color) {
        unsigned rank = color ? 8 : 1;
        MBCPiece side = color ? kBlackPiece : kWhitePiece;
        if (position.fBoard[Square('e', rank)] != (side | KING))
            continue;
        if (position.fBoard[Square('h', rank)] == (side | ROOK))
            rights |= 1u << (2 * color);
        if (position.fBoard[Square('a', rank)] == (side | ROOK))
            rights |= 2u << (2 * color);
    }
    return rights;
}

- (void) commitMove
{
	fPrvPos = fCurPos;
}

- (NSString *) fen
{
	char 	pos[160];
	char * 	p	= pos;

	*p++ = ' ';
	for (MBCSquare rank = 64; rank; rank -= 8) {
		for (MBCSquare square = rank-8; square < rank; ++square) 
			if (MBCPiece piece = fCurPos.fBoard[square])
				*p++ = " KQBNRP  kqbnrp "[What(piece)];
			else if (isdigit(p[-1]))
				++p[-1];
			else
				*p++ = '1';
		if (rank > 8)
			*p++ = '/';
	}
	*p++ = ' ';
    *p++ = [self whiteToMove] ? 'w' : 'b';
    *p++ = ' ';
    unsigned rights = CastlingRights(fCurPos);
    for (unsigned i = 0; i < 4; ++i)
        if (rights & (1u << i))
            *p++ = "KQkq"[i];
    if (!rights)
        *p++ = '-';
    *p++ = ' ';
    if (fCurPos.fEnPassant == kInvalidSquare) {
        *p++ = '-';
    } else {
        *p++ = Col(fCurPos.fEnPassant);
        *p++ = '0' + Row(fCurPos.fEnPassant);
    }
    snprintf(p, sizeof(pos) - (p - pos), " %d %lu", fMoveClock,
             (fInitialPly + fMoves.count) / 2 + 1);

	return [NSString stringWithUTF8String:pos+1];
}

- (NSString *) holding
{
	char 	pos[128];
	char * 	p	= pos;

	*p++ = '[';
	for (MBCPiece piece = White(KING); piece <= Black(PAWN); ++piece) {
		for (int count = fCurPos.fInHand[piece]; count-- > 0; )
			*p++ = " KQBNRP "[Piece(piece)];
		if (piece == 8) {
			strcpy(p, "] [");
			p += 3;
		}
	}
	strcpy(p, "]");

	return [NSString stringWithUTF8String:pos];
}

- (NSString *)moves
{	
	NSMutableString * 	moves 		= [NSMutableString stringWithCapacity:200];
	int 				numMoves 	= [fMoves count];

	for (int m = 0; m<numMoves; ++m) {
		MBCMove *  move = [fMoves objectAtIndex:m];
		[moves appendString:[move engineMove]];
	}
	return moves;
}

static NSArray *FENFields(NSString *fen)
{
    NSArray *fields = [fen componentsSeparatedByCharactersInSet:
                       [NSCharacterSet whitespaceCharacterSet]];
    return [fields filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"length > 0"]];
}

static BOOL ReadCounter(NSString *field, int fallback, int *value)
{
    if (!field) {
        *value = fallback;
        return YES;
    }
    const char *text = [field UTF8String];
    if (!text || !*text || strspn(text, "0123456789") != field.length)
        return NO;
    char *end;
    unsigned long number = strtoul(text, &end, 10);
    if (*end || number > INT_MAX)
        return NO;
    *value = int(number);
    return YES;
}

static BOOL ReadHolding(NSString *holding, MBCPieces &position)
{
    if (!holding.length)
        return YES;

    const char *text = [holding UTF8String];
    if (!text || strlen(text) != holding.length)
        return NO;
    int count = 0;
    for (int color = 0; color < 2; ++color) {
        while (*text == ' ')
            ++text;
        if (*text != '[')
            return NO;
        for (++text; *text != ']'; ++text) {
            MBCPiece piece = Piece(ParsePiece(*text));
            if (piece == EMPTY || ++count > 32)
                return NO;
            ++position.fInHand[piece | (color ? kBlackPiece : kWhitePiece)];
        }
        ++text;
    }
    return *text == '\0';
}

static BOOL ReadPosition(NSString *fen, NSString *holding, MBCVariant variant,
                         MBCPieces &position, int &clock, NSUInteger &ply)
{
    NSArray *fields = FENFields(fen);
    if (fields.count < 4 || fields.count > 6)
        return NO;

    NSArray *ranks = [fields[0] componentsSeparatedByString:@"/"];
    if (ranks.count != 8)
        return NO;

    unsigned count[16] = {};
    unsigned total = 0;
    for (unsigned rank = 1; rank <= 8; ++rank) {
        NSString *rankText = ranks[8 - rank];
        const char *text = rankText.UTF8String;
        if (!text || strlen(text) != rankText.length)
            return NO;
        unsigned file = 0;
        for (; *text; ++text) {
            if (*text >= '1' && *text <= '8') {
                file += *text - '0';
            } else {
                MBCPiece piece = ParsePiece(*text);
                if (!piece || file >= 8 || ++total > 32)
                    return NO;
                ++count[piece];
                position.fBoard[Square('a' + file++, rank)] = piece | kPieceMoved;
            }
        }
        if (file != 8)
            return NO;
    }
    if (variant != kVarSuicide && (count[White(KING)] != 1 || count[Black(KING)] != 1))
        return NO;

    NSString *side = fields[1];
    if (![side isEqualToString:@"w"] && ![side isEqualToString:@"b"])
        return NO;
    BOOL black = [side isEqualToString:@"b"];

    NSString *rights = fields[2];
    if (![rights isEqualToString:@"-"]) {
        const char *letters = rights.UTF8String;
        if (!letters || strlen(letters) != rights.length || rights.length > 4)
            return NO;
        unsigned seen = 0;
        for (; *letters; ++letters) {
            const char *options = "KQkq";
            const char *right = strchr(options, *letters);
            if (!right || (seen & (1u << (right - options))))
                return NO;
            seen |= 1u << (right - options);
            unsigned rank = islower(*letters) ? 8 : 1;
            MBCPiece color = islower(*letters) ? kBlackPiece : kWhitePiece;
            MBCSquare king = Square('e', rank);
            MBCSquare rook = Square(tolower(*letters) == 'k' ? 'h' : 'a', rank);
            if (What(position.fBoard[king]) != (color | KING) ||
                What(position.fBoard[rook]) != (color | ROOK))
                return NO;
            position.fBoard[king] &= ~kPieceMoved;
            position.fBoard[rook] &= ~kPieceMoved;
        }
    }

    position.fEnPassant = kInvalidSquare;
    NSString *enPassant = fields[3];
    if (![enPassant isEqualToString:@"-"]) {
        const char *coordinate = enPassant.UTF8String;
        if (!coordinate || strlen(coordinate) != 2)
            return NO;
        MBCSquare target = ParseSquare(coordinate);
        if (target == kInvalidSquare || Row(target) != (black ? 3 : 6) ||
            position.fBoard[target] ||
            What(position.fBoard[target + (black ? 8 : -8)]) != (black ? White(PAWN) : Black(PAWN)))
            return NO;
        position.fEnPassant = target;
    }

    int fullMove;
    if (!ReadCounter(fields.count > 4 ? fields[4] : nil, 0, &clock) ||
        !ReadCounter(fields.count > 5 ? fields[5] : nil, 1, &fullMove) ||
        fullMove < 1 || !ReadHolding(holding, position))
        return NO;
    ply = 2 * NSUInteger(fullMove - 1) + black;
    return YES;
}

static BOOL HasLegalCapture(const MBCMoveCollection &collection, const MBCPieces &position,
                            BOOL white, MBCVariant variant)
{
    MBCBoardMask opponents = 0;
    MBCPiece color = white ? kWhitePiece : kBlackPiece;
    for (unsigned square = 0; square < kBoardSquares; ++square) {
        MBCPiece piece = position.fBoard[square];
        if (piece && Color(piece) != color && (variant == kVarSuicide || Piece(piece) != KING))
            opponents |= 1ull << square;
    }

    MBCMoveGenerator check(nil, variant, 0);
    for (MBCPiece kind = KING; kind <= PAWN; ++kind) {
        const MBCPieceMoves &moves = collection.fMoves[kind];
        MBCBoardMask targets = opponents;
        if (kind == PAWN && position.fEnPassant != kInvalidSquare)
            targets |= 1ull << position.fEnPassant;
        for (int i = 0; i < moves.fNumInstances; ++i) {
            MBCBoardMask captures = moves.fTo[i] & targets;
            if (captures && variant == kVarSuicide)
                return YES;
            while (captures) {
                MBCSquare from = moves.fFrom[i];
                MBCSquare to = __builtin_ctzll(captures);
                captures &= captures - 1;
                MBCPieces after = position;
                if (kind == PAWN && to == position.fEnPassant)
                    after.fBoard[Square(Col(to), Row(from))] = EMPTY;
                after.fBoard[to] = after.fBoard[from];
                after.fBoard[from] = EMPTY;
                if (!check.InCheck(white, after))
                    return YES;
            }
        }
    }
    return NO;
}

- (BOOL)canPlayMove:(MBCMove *)move collection:(const MBCMoveCollection &)collection
     mustCapture:(BOOL)mustCapture
{
    if (move->fCommand != kCmdMove && move->fCommand != kCmdDrop)
        return NO;

    BOOL white = [self whiteToMove];
    MBCPiece color = white ? kWhitePiece : kBlackPiece;
    MBCSquare from = move->fFromSquare;
    MBCSquare to = move->fToSquare;
    MBCPiece victim = fCurPos.fBoard[to];
    MBCPieces after = fCurPos;
    MBCMoveGenerator check(nil, fVariant, 0);

    if (move->fCommand == kCmdDrop) {
        MBCPiece piece = move->fPiece;
        if (fVariant != kVarCrazyhouse || Color(piece) != color ||
            !fCurPos.fInHand[piece] || victim ||
            (Piece(piece) == PAWN && (Row(to) == 1 || Row(to) == 8)))
            return NO;
        after.fBoard[to] = piece;
        return !check.InCheck(white, after);
    }

    MBCPiece piece = fCurPos.fBoard[from];
    if (!piece || Color(piece) != color || (victim && Color(victim) == color) ||
        (Piece(victim) == KING && fVariant != kVarSuicide))
        return NO;
    BOOL promotion = Piece(piece) == PAWN && Row(to) == (white ? 8 : 1);
    if (promotion != (move->fPromotion != EMPTY) ||
        (Piece(move->fPromotion) == KING && fVariant != kVarSuicide))
        return NO;

    BOOL enPassant = Piece(piece) == PAWN && to == fCurPos.fEnPassant;
    if (mustCapture && !victim && !enPassant)
        return NO;
    const MBCPieceMoves &moves = collection.fMoves[Piece(piece)];
    BOOL found = NO;
    for (int i = 0; i < moves.fNumInstances; ++i) {
        if (moves.fFrom[i] == from && (moves.fTo[i] & (1ull << to))) {
            found = YES;
            break;
        }
    }
    after.fBoard[from] = EMPTY;
    after.fBoard[to] = piece;
    unsigned rank = white ? 1 : 8;
    if (!found && Piece(piece) == KING && from == Square('e', rank)) {
        BOOL kingSide = to == Square('g', rank) && collection.fCastleKingside;
        BOOL queenSide = to == Square('c', rank) && collection.fCastleQueenside;
        if (kingSide || queenSide) {
            MBCSquare rookTo = Square(kingSide ? 'f' : 'd', rank);
            MBCSquare rookFrom = Square(kingSide ? 'h' : 'a', rank);
            MBCPieces transit = fCurPos;
            transit.fBoard[from] = EMPTY;
            transit.fBoard[rookTo] = piece;
            found = !check.InCheck(white, fCurPos) && !check.InCheck(white, transit);
            after.fBoard[rookTo] = after.fBoard[rookFrom];
            after.fBoard[rookFrom] = EMPTY;
        }
    }
    if (enPassant)
        after.fBoard[Square(Col(to), Row(from))] = EMPTY;
    return found && !check.InCheck(white, after);
}

- (BOOL)mustCaptureWithCollection:(const MBCMoveCollection &)collection
{
    return (fVariant == kVarLosers || fVariant == kVarSuicide) &&
        HasLegalCapture(collection, fCurPos, [self whiteToMove], fVariant);
}

- (BOOL)canReplayMove:(MBCMove *)move
{
    if (move->fCommand != kCmdMove && move->fCommand != kCmdDrop)
        return NO;
    MBCMoveCollector *collector = [[MBCMoveCollector alloc] init];
    MBCMoveGenerator generator(collector, fVariant, 0);
    generator.Generate([self whiteToMove], fCurPos);
    const MBCMoveCollection &collection = *[collector collection];
    BOOL valid = [self canPlayMove:move collection:collection
                     mustCapture:[self mustCaptureWithCollection:collection]];
    [collector release];
    return valid;
}

- (BOOL)playEngineMove:(NSString *)notation
{
    MBCMove *move = [MBCMove moveFromEngineMove:notation];
    if (![self canReplayMove:move])
        return NO;
    [self makeMove:move];
    [self commitMove];
    return YES;
}

- (NSArray<NSString *> *)legalEngineMoves
{
    BOOL white = [self whiteToMove];
    MBCMoveCollector *collector = [[MBCMoveCollector alloc] init];
    MBCMoveGenerator generator(collector, fVariant, 0);
    generator.Generate(white, fCurPos);
    const MBCMoveCollection &collection = *[collector collection];
    BOOL mustCapture = [self mustCaptureWithCollection:collection];
    NSMutableArray *result = [NSMutableArray array];
    MBCMove *move = [[MBCMove alloc] initWithCommand:kCmdMove];
    void (^append)(void) = ^{
        if ([self canPlayMove:move collection:collection mustCapture:mustCapture]) {
            NSString *line = [move engineMove];
            NSString *notation = [line substringToIndex:line.length - 1];
            [result addObject:move->fPromotion ? notation.lowercaseString : notation];
        }
    };

    for (MBCPiece kind = KING; kind <= PAWN; ++kind) {
        const MBCPieceMoves &moves = collection.fMoves[kind];
        for (int i = 0; i < moves.fNumInstances; ++i) {
            move->fFromSquare = moves.fFrom[i];
            MBCBoardMask targets = moves.fTo[i];
            while (targets) {
                move->fToSquare = __builtin_ctzll(targets);
                targets &= targets - 1;
                if (kind == PAWN && Row(move->fToSquare) == (white ? 8 : 1)) {
                    for (MBCPiece piece = fVariant == kVarSuicide ? KING : QUEEN; piece <= ROOK; ++piece) {
                        move->fPromotion = piece | (white ? kWhitePiece : kBlackPiece);
                        append();
                    }
                    move->fPromotion = EMPTY;
                } else {
                    append();
                }
            }
        }
    }
    unsigned rank = white ? 1 : 8;
    move->fFromSquare = Square('e', rank);
    if (collection.fCastleKingside) {
        move->fToSquare = Square('g', rank);
        append();
    }
    if (collection.fCastleQueenside) {
        move->fToSquare = Square('c', rank);
        append();
    }
    if (fVariant == kVarCrazyhouse) {
        move->fCommand = kCmdDrop;
        for (MBCPiece kind = QUEEN; kind <= PAWN; ++kind) {
            move->fPiece = kind | (white ? kWhitePiece : kBlackPiece);
            if (!fCurPos.fInHand[move->fPiece])
                continue;
            for (MBCSquare square = 0; square < kBoardSquares; ++square) {
                move->fToSquare = square;
                append();
            }
        }
    }
    [move release];
    [collector release];
    return result;
}

- (BOOL)setFen:(NSString *)fen holding:(NSString *)holding moves:(NSString *)moves
{
    return [self setFen:fen holding:holding moves:moves initialFen:nil initialHolding:nil];
}

- (BOOL)setFen:(NSString *)fen holding:(NSString *)holding moves:(NSString *)moves
    initialFen:(NSString *)initialFen initialHolding:(NSString *)initialHolding
{
    if ((fen && ![fen isKindOfClass:[NSString class]]) ||
        (holding && ![holding isKindOfClass:[NSString class]]) ||
        (moves && ![moves isKindOfClass:[NSString class]]) ||
        (initialFen && ![initialFen isKindOfClass:[NSString class]]) ||
        (initialHolding && ![initialHolding isKindOfClass:[NSString class]]))
        return NO;

    if ((initialHolding.length && !initialFen.length) ||
        (!fen.length && !initialFen.length && !moves.length && holding.length))
        return NO;

    MBCPieces stored = {};
    int storedClock = 0;
    NSUInteger storedPly = 0;
    if (fen.length ? !ReadPosition(fen, holding, fVariant, stored, storedClock, storedPly)
                   : !ReadHolding(holding, stored))
        return NO;

    MBCBoard *candidate = [[MBCBoard alloc] init];
    [candidate startGame:fVariant];
    BOOL valid = YES;
    if (initialFen.length || (!moves.length && fen.length)) {
        NSString *setup = initialFen.length ? initialFen : fen;
        NSString *reserves = initialFen.length ? initialHolding : holding;
        memset(&candidate->fCurPos, 0, sizeof(candidate->fCurPos));
        valid = ReadPosition(setup, reserves, fVariant, candidate->fCurPos,
                             candidate->fMoveClock, candidate->fInitialPly);
        if (valid) {
            candidate->fInitialFen = [[candidate fen] copy];
            candidate->fInitialHolding = [[candidate holding] copy];
        }
    }

    if (valid && moves.length) {
        for (NSString *line in [moves componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            if (!line.length)
                continue;
            @autoreleasepool {
                MBCMove *move = [MBCMove moveFromEngineMove:line];
                if (![candidate canReplayMove:move]) {
                    valid = NO;
                    break;
                }
                [candidate makeMove:move];
            }
        }
    }
    if (valid && fen.length) {
        // Replay reconstructs clocks and en passant for older saved games.
        valid = [candidate whiteToMove] == (storedPly % 2 == 0) &&
            CastlingRights(candidate->fCurPos) == CastlingRights(stored);
        for (unsigned square = 0; valid && square < kBoardSquares; ++square)
            valid = What(candidate->fCurPos.fBoard[square]) == What(stored.fBoard[square]);
    }

    if (valid) {
        [fMoves release];
        fMoves = [candidate->fMoves retain];
        fCurPos = candidate->fCurPos;
        fMoveClock = candidate->fMoveClock;
        fInitialPly = candidate->fInitialPly;
        [fInitialFen release];
        fInitialFen = [candidate->fInitialFen retain];
        [fInitialHolding release];
        fInitialHolding = [candidate->fInitialHolding retain];
        [self commitMove];
    }
    [candidate release];
    return valid;
}

- (BOOL)saveMovesTo:(FILE *)file
{
    if (!file)
        return NO;

    MBCBoard *notationBoard = [[MBCBoard alloc] init];
    notationBoard->fVariant = fVariant;
    fputc('\n', file);
    for (NSUInteger index = 0; index < fMoves.count; ++index) {
        NSUInteger ply = fInitialPly + index;
        MBCMove *move = [fMoves objectAtIndex:index];
        if (ply % 2 == 0)
            fprintf(file, "%lu. ", ply / 2 + 1);
        else if (index == 0)
            fprintf(file, "%lu... ", ply / 2 + 1);

        if (move->fCommand == kCmdDrop) {
            fprintf(file, "%c@%c%d", sPieceChar[Piece(move->fPiece)],
                    Col(move->fToSquare), Row(move->fToSquare));
        } else if (move->fCastling == kCastleQueenside) {
            fputs("O-O-O", file);
        } else if (move->fCastling == kCastleKingside) {
            fputs("O-O", file);
        } else {
            MBCPiece piece = Piece(move->fPiece);
            if (piece == PAWN) {
                if (move->fVictim)
                    fputc(Col(move->fFromSquare), file);
            } else {
                notationBoard->fCurPos = move->fPositionBeforeMove;
                MBCUnique ambiguity = [notationBoard disambiguateMove:move];
                fputc(sPieceChar[piece], file);
                if (ambiguity) {
                    if (ambiguity != (kMatchingPieceExists | kMatchingPieceOnSameCol))
                        fputc(Col(move->fFromSquare), file);
                    if (ambiguity & kMatchingPieceOnSameCol)
                        fputc('0' + Row(move->fFromSquare), file);
                }
            }
            if (move->fVictim)
                fputc('x', file);
            fprintf(file, "%c%d", Col(move->fToSquare), Row(move->fToSquare));
            if (move->fPromotion)
                fprintf(file, "=%c", sPieceChar[Piece(move->fPromotion)]);
        }

        if (move->fCheckMate)
            fputc('#', file);
        else if (move->fCheck)
            fputc('+', file);
        fputc((ply + 1) % 10 == 0 ? '\n' : ' ', file);
        if (ferror(file))
            break;
    }
    [notationBoard release];
    return !ferror(file);
}

- (BOOL) canPromote:(MBCSide)side
{
	MBCPiece 	piece;
	unsigned	rank;

	if ((side == kBlackSide) == [self whiteToMove])
		return NO;

	if (side == kBlackSide) {
		piece	= Black(PAWN);
		rank	= 2;
	} else {
		piece	= White(PAWN);
		rank 	= 7;
	}

	for (char file = 'a'; file < 'i'; ++file)
		if (What(fCurPos.fBoard[Square(file, rank)]) == piece)
			return YES;

	return NO;
}

- (BOOL) canUndo
{
	return [fMoves count] > 1;
}

- (MBCMove *) lastMove
{
	return [fMoves count] ? [fMoves lastObject] : nil;
}

- (int) numMoves
{
	return [fMoves count];
}

- (MBCMove *) move:(int)index
{
	return (index < (int)[fMoves count]) ? [fMoves objectAtIndex:index] : nil;
}

- (MBCPieces *) curPos
{
	return &fCurPos;
}

- (MBCPiece) defaultPromotion:(BOOL)white
{
	return fPromotion[white];
}

- (void) setDefaultPromotion:(MBCPiece)piece for:(BOOL)white
{
	fPromotion[white] = piece;
}

static MBCSquare LegalEnPassantTarget(const MBCPieces &position, bool white, MBCVariant variant)
{
    MBCSquare target = position.fEnPassant;
    if (target == kInvalidSquare)
        return target;
    MBCPiece color = white ? kWhitePiece : kBlackPiece;
    unsigned rank = white ? Row(target) - 1 : Row(target) + 1;
    MBCMoveGenerator check(nil, variant, 0);
    for (int delta = -1; delta <= 1; delta += 2) {
        char file = Col(target) + delta;
        if (file < 'a' || file > 'h')
            continue;
        MBCSquare origin = Square(file, rank);
        if (What(position.fBoard[origin]) != (color | PAWN))
            continue;
        MBCPieces captured = position;
        captured.fBoard[origin] = EMPTY;
        captured.fBoard[Square(Col(target), rank)] = EMPTY;
        captured.fBoard[target] = color | PAWN;
        if (!check.InCheck(white, captured))
            return target;
    }
    return kInvalidSquare;
}

- (BOOL)hasRepeatedPosition
{
    if (fMoves.count < 4)
        return NO;
    const BOOL white = [self whiteToMove];
    const BOOL crazyhouse = fVariant == kVarCrazyhouse;
    const unsigned rights = CastlingRights(fCurPos);
    const MBCSquare enPassant = LegalEnPassantTarget(fCurPos, white, fVariant);
    unsigned matches = 1;
    // The position before move i has the same side to move if i differs by an even number.
    for (NSInteger index = NSInteger(fMoves.count) - 2; index >= 0; index -= 2) {
        MBCMove *move = [fMoves objectAtIndex:index];
        const MBCPieces &previous = move->fPositionBeforeMove;
        if (CastlingRights(previous) != rights ||
            (crazyhouse && memcmp(previous.fInHand, fCurPos.fInHand, sizeof(previous.fInHand))))
            continue;

        const MBCPiece mask = crazyhouse ? 31 : 15;
        unsigned square = 0;
        while (square < kBoardSquares &&
               (previous.fBoard[square] & mask) == (fCurPos.fBoard[square] & mask))
            ++square;
        if (square == kBoardSquares && LegalEnPassantTarget(previous, white, fVariant) == enPassant &&
            ++matches == 3)
            return YES;
    }
    return NO;
}

- (MBCMoveCode) outcome
{
    if (![fMoves count])
        return kCmdNull;
    
    MBCMove * lastMove = (MBCMove *)[fMoves lastObject];
    if (lastMove->fCheckMate) {
        if (fVariant == kVarLosers)
            return [self whiteToMove] ? kCmdWhiteWins : kCmdBlackWins;
        else
            return [self whiteToMove] ? kCmdBlackWins : kCmdWhiteWins;
    }
    if (fVariant == kVarSuicide || fVariant == kVarLosers) {
        if (!lastMove->fVictim) 
            return kCmdNull;
        MBCPiece color = Opposite(Color(lastMove->fVictim));
        if (fVariant == kVarSuicide && !fCurPos.fInHand[color+KING])
            return kCmdNull;
        if (fCurPos.NoPieces(Color(lastMove->fVictim))) 
            return [self whiteToMove] ? kCmdWhiteWins : kCmdBlackWins;
    }
    if (fVariant != kVarSuicide) {
        MBCMoveGenerator	checkChecker(nil, fVariant, 0);
        if (checkChecker.InStaleMate([self whiteToMove], fCurPos))
            return fVariant != kVarLosers ? kCmdDraw
            : [self whiteToMove] ? kCmdWhiteWins : kCmdBlackWins;
        if (fCurPos.NoPieces(kWhitePiece) && fCurPos.NoPieces(kBlackPiece))
            return kCmdDraw;
    }
    
    if ((fVariant == kVarNormal || fVariant == kVarCrazyhouse) && [self hasRepeatedPosition])
        return kCmdDraw;
    return kCmdNull;
}

NSString * LocalizedString(NSDictionary * localization, NSString * key, NSString * fallback)
{
	NSString * value = [[localization valueForKey:@"strings"] valueForKey:key];
    
	return value ? value : fallback;
}

NSString * LocalizedStringWithFormat(NSDictionary * localization, NSString * format, ...)
{
    va_list args;
    va_start(args, format);
    NSString * s = [[NSString alloc] initWithFormat:format locale:[localization valueForKey:@"locale"]
                                          arguments:args];
    va_end(args);
    
    return [s autorelease];
}

BOOL OldSquares(NSString * fmtString)
{
	/* We used to specify squares as "%c %d", now we use "%@ %@". To avoid
     breakage during the transition, we allow both 
     */
	NSRange r = [fmtString rangeOfString:@"%c"];
	if (r.length)
		return YES;
	r = [fmtString rangeOfString:@"$c"];
	if (r.length)
		return YES;	
    
	return NO;
}

static NSString *	sPieceName[] = {
	@"", @"king", @"queen", @"bishop", @"knight", @"rook", @"pawn"
};

static NSString * 	sFileKey[] = {
	@"file_a", @"file_b", @"file_c", @"file_d", @"file_e", @"file_f", @"file_g", @"file_h"
};

static NSString * 	sFileDefault[] = {
	@"A", @"B", @"C", @"D", @"E", @"F", @"G", @"H"
};

#define LOC_FILE(f) LOC(sFileKey[(f)-'a'], sFileDefault[(f)-'a'])

static NSString * 	sRankKey[] = {
	@"rank_1", @"rank_2", @"rank_3", @"rank_4", @"rank_5", @"rank_6", @"rank_7", @"rank_8"
};

static NSString * 	sRankDefault[] = {
	@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8"
};

#define LOC_RANK(r) LOC(sRankKey[(r)-1], sRankDefault[(r)-1])

- (NSString *)stringFromMove:(MBCMove *)move withLocalization:(NSDictionary *)localization
{
    switch (move->fCommand) {
    case kCmdDrop: {
        NSString * format  	= LOC(@"drop_fmt", @"%@ %c %d.");
        NSString * pkey 	= [NSString stringWithFormat:@"%@_d", sPieceName[Piece(move->fPiece)]];
        NSString * pdef 	= [NSString stringWithFormat:@"drop @%@", sPieceName[Piece(move->fPiece)]];
        NSString * ploc 	= LOC(pkey, pdef);
        char	   col  	= Col(move->fToSquare);
        int		   row  	= Row(move->fToSquare);
        if (OldSquares(format)) 
            return LocalizedStringWithFormat(localization, format, ploc, toupper(col), row);
        else
            return LocalizedStringWithFormat(localization, format, ploc, LOC_FILE(col), LOC_RANK(row));
    }
    case kCmdPMove:
    case kCmdMove: {
        MBCPiece	piece;
        MBCPiece	victim;
        MBCPiece	promo;

        if (move->fCastling == kUnknownCastle)
            move->fCastling = [self tryCastling:move];
        switch (move->fCastling) {
        case kCastleQueenside:
            return LOC(@"qcastle_fmt", @"Castle [[emph +]]queen side.");
        case kCastleKingside:
            return LOC(@"kcastle_fmt", @"Castle [[emph +]]king side.");
        default: 
            if (move->fPiece) { // Move already executed
                piece 	= move->fPiece;
                victim	= move->fVictim;
            } else {
                piece = fCurPos.fBoard[move->fFromSquare];
                victim= fCurPos.fBoard[move->fToSquare];
            }
            promo	= move->fPromotion;
            NSString * pname = LOC(sPieceName[Piece(piece)], sPieceName[Piece(piece)]);
            char	   fcol  = Col(move->fFromSquare);
            int	   frow  = Row(move->fFromSquare);
            char	   tcol  = Col(move->fToSquare);
            int	   trow  = Row(move->fToSquare);
            if (promo) {
                NSString * format = victim
                ? LOC(@"cpromo_fmt", @"%@ %c %d takes %c %d %@.")
                : LOC(@"promo_fmt", @"%@ %c %d to %c %d %@.");
                NSString * pkey  = [NSString stringWithFormat:@"%@_p", sPieceName[Piece(promo)]];
                NSString * pdef  = [NSString stringWithFormat:@"promoting to %@", sPieceName[Piece(promo)]];
                NSString * ploc  = LOC(pkey, pdef);
                
                if (OldSquares(format))
                    return LocalizedStringWithFormat(localization, format, pname,
                            toupper(fcol), frow, toupper(tcol), trow, 
                            ploc);
                else
                    return LocalizedStringWithFormat(localization, format, pname,
                            LOC_FILE(fcol), LOC_RANK(frow), LOC_FILE(tcol), LOC_RANK(trow),
                            ploc);
            } else {
                NSString * format = victim
                ? LOC(@"cmove_fmt", @"%@ %c %d takes %c %d.")
                : LOC(@"move_fmt", @"%@ %c %d to %c %d.");
                
               if (OldSquares(format))
                    return LocalizedStringWithFormat(localization, format, pname,
                            toupper(fcol), frow, toupper(tcol), trow);
                else
                    return LocalizedStringWithFormat(localization, format, pname,
                            LOC_FILE(fcol), LOC_RANK(frow), LOC_FILE(tcol), LOC_RANK(trow));
            }
        }}
    case kCmdWhiteWins:
        switch (fVariant) {
        default:
            if ([fMoves count] && ((MBCMove *)[fMoves lastObject])->fCheckMate)
                return LOC(@"check_mate", @"[[emph +]]Check mate!");
            //
            // Fall through
            //
        case kVarSuicide:
        case kVarLosers:
            return LOC(@"white_win", @"White wins!");
        }
    case kCmdBlackWins:
        switch (fVariant) {
        default:
            if ([fMoves count] && ((MBCMove *)[fMoves lastObject])->fCheckMate)
                return LOC(@"check_mate", @"[[emph +]]Check mate!");
            //
            // Fall through
            //
        case kVarSuicide:
        case kVarLosers:
            return LOC(@"black_win", @"Black wins!");
        }
    case kCmdDraw:
        return LOC(@"draw", @"The game is a draw!");
    default:
        return @"";
	}
}

- (NSString *)extStringFromMove:(MBCMove *)move withLocalization:(NSDictionary *)localization
{
    NSString * basic = [self stringFromMove:move withLocalization:localization];
    NSString * ext;
    
    if (move->fCheck || move->fCheckMate) {
        NSString * fmt  = LOC(@"has_check_fmt", @"%@, %@");
        NSString * check= move->fCheckMate ? LOC(@"check_mate", @"check mate!") : LOC(@"check", @"check!");
        
        ext = LocalizedStringWithFormat(localization, fmt, basic, check);
    } else {
        NSString * fmt  = LOC(@"no_check_fmt", @"%@.");
        
        ext = LocalizedStringWithFormat(localization, fmt, basic);
    }
    
    static NSRegularExpression * sFilter;
    if (!sFilter)
        sFilter = [[NSRegularExpression alloc] initWithPattern:@"\\[\\[.*?\\]\\]" options:0 error:nil];
    return [sFilter stringByReplacingMatchesInString:ext options:0 
                                               range:NSMakeRange(0, [ext length]) withTemplate:@""];
}

@end

inline MBCCompactMove EncodeCompactMove(
			 MBCMoveCode cmd, MBCSquare from, MBCSquare to, MBCPiece piece)
{
	return (cmd << 24) | (from << 16) | (to << 8) | piece;
}

inline MBCCompactMove EncodeCompactCommand(MBCMoveCode cmd)
{
	return cmd << 24;
}

MBCCompactMove MBCEncodeMove(const char * mv, int ponder)
{
	const char * 	piece	= " kqbnrp ";
	const char * 	p;
	MBCPiece		promo	= EMPTY;

	if (mv[4] && (p = strchr(piece, mv[4])))
		promo	= p-piece;

	return EncodeCompactMove(ponder ? kCmdPMove : kCmdMove,
							 Square(mv+0), Square(mv+2), promo);
}

MBCCompactMove MBCEncodeDrop(const char * drop, int ponder)
{
	const char * 	piece	= " KQBNRP  kqbnrp ";
	
	return EncodeCompactMove(ponder ? kCmdPDrop : kCmdDrop,
							 0, Square(drop+2),
							 strchr(piece, drop[0])-piece);
}

MBCCompactMove MBCEncodeIllegal()
{
	return EncodeCompactCommand(kCmdUndo);
}

MBCCompactMove MBCEncodeLegal()
{
	return EncodeCompactCommand(kCmdMoveOK);
}

MBCCompactMove MBCEncodePong()
{
	return EncodeCompactCommand(kCmdPong);
}

MBCCompactMove MBCEncodeStartGame()
{
	return EncodeCompactCommand(kCmdStartGame);
}

MBCCompactMove MBCEncodeWhiteWins()
{
	return EncodeCompactCommand(kCmdWhiteWins);
}

MBCCompactMove MBCEncodeBlackWins()
{
	return EncodeCompactCommand(kCmdBlackWins);
}

MBCCompactMove MBCEncodeDraw()
{
	return EncodeCompactCommand(kCmdDraw);
}

MBCCompactMove MBCEncodeTakeback()
{
	return EncodeCompactCommand(kCmdUndo);
}

// Local Variables:
// mode:ObjC
// End:
