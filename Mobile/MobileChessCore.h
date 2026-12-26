#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One legal move as the fun engine sees it.
@interface EngineCandidate : NSObject
@property (nonatomic, readonly) NSString *move;
/// Centipawns for the side to move; beyond ±29000 is a forced mate.
@property (nonatomic, readonly) NSInteger score;
/// Moves until mate: + for the side to move, - against it, 0 for none.
@property (nonatomic, readonly) NSInteger mate;
/// How the move scored at each search depth. The first is the board right after it, before any
/// reply: what someone sees who doesn't look any further.
@property (nonatomic, readonly) NSArray<NSNumber *> *byDepth;
/// The expected continuation, starting with this move.
@property (nonatomic, readonly) NSArray<NSString *> *line;
/// Material the opponent wins by capturing the moved piece where it lands, in centipawns.
@property (nonatomic, readonly) NSInteger enPrise;
@property (nonatomic, readonly) BOOL givesCheck;
@end

/// Every legal move in a position, best first, with the board they were judged on.
@interface EngineView : NSObject
@property (nonatomic, readonly) NSArray<EngineCandidate *> *moves;
@property (nonatomic, readonly) NSData *squares;
@property (nonatomic, readonly) BOOL whiteToMove;
@property (nonatomic, readonly) BOOL inCheck;
/// How often this position has now occurred.
@property (nonatomic, readonly) NSInteger occurrences;
@end

@interface MobileChessCore : NSObject
- (instancetype)initWithVariant:(NSInteger)variant;
@property (nonatomic, readonly) NSInteger variant;
@property (nonatomic, readonly) BOOL whiteToMove;
@property (nonatomic, readonly) NSData *squares;
@property (nonatomic, readonly) NSData *reserves;
@property (nonatomic, readonly) NSArray<NSString *> *legalMoves;
@property (nonatomic, readonly) NSArray<NSString *> *moveLabels;
/// Played moves in engine notation (e2e4, P@e5, e7e8q), oldest first.
@property (nonatomic, readonly) NSArray<NSString *> *moveNotations;
@property (nonatomic, readonly, nullable) NSString *lastMove;
@property (nonatomic, readonly) NSInteger moveCount;
@property (nonatomic, readonly) NSString *result;
@property (nonatomic, readonly) BOOL inCheck;
/// False for a game that was set up from a position.
@property (nonatomic, readonly) BOOL startsNormally;
- (BOOL)play:(NSString *)move;
- (BOOL)undo:(NSInteger)count;
- (BOOL)finishWithResult:(NSString *)result;
- (nullable NSData *)gameDataWithWhiteHuman:(BOOL)whiteHuman blackHuman:(BOOL)blackHuman;
- (BOOL)loadGameData:(NSData *)data;
- (nullable NSData *)pgnDataWithWhiteHuman:(BOOL)whiteHuman blackHuman:(BOOL)blackHuman;
- (nullable NSString *)bestMoveAtLevel:(NSInteger)level;
/// Scores every legal move with the fast search, `line` moves on from the current position
/// (empty for the position itself). Standard chess only; nil for other variants or a bad line.
- (nullable EngineView *)candidateMovesAfter:(NSArray<NSString *> *)line nodes:(NSInteger)nodes;
/// The strongest move the fast search finds in `seconds`. Standard chess only; nil for other
/// variants or when there is no move. `cancelled` is asked often and ends the search early.
- (nullable NSString *)strongestMoveWithin:(NSTimeInterval)seconds cancelled:(nullable BOOL (^)(void))cancelled;
/// Analysis search of the current position, for Analysis Mode. Keys:
/// "score" (NSNumber, centipawns from White's view; |score| >= 49000 is a forced mate),
/// "mate" (NSNumber, moves to mate: + White mates, - Black mates, 0 none),
/// "pv" (NSArray<NSString *>, engine notation), "depth" (NSNumber, completed depth),
/// "shallowBest" (NSString, the depth-1 choice, absent at the end of a game),
/// "volatility" (NSNumber, centipawn swing between the last two depths).
- (NSDictionary<NSString *, id> *)analyzeWithDepth:(NSInteger)depth nodes:(NSInteger)nodes;
@end

NS_ASSUME_NONNULL_END
