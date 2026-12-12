#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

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
- (BOOL)play:(NSString *)move;
- (BOOL)undo:(NSInteger)count;
- (BOOL)finishWithResult:(NSString *)result;
- (nullable NSData *)gameDataWithWhiteHuman:(BOOL)whiteHuman blackHuman:(BOOL)blackHuman;
- (BOOL)loadGameData:(NSData *)data;
- (nullable NSData *)pgnDataWithWhiteHuman:(BOOL)whiteHuman blackHuman:(BOOL)blackHuman;
- (nullable NSString *)bestMoveAtLevel:(NSInteger)level;
/// Analysis search of the current position, for Analysis Mode. Keys:
/// "score" (NSNumber, centipawns from White's view; |score| >= 49000 is a forced mate),
/// "mate" (NSNumber, moves to mate: + White mates, - Black mates, 0 none),
/// "pv" (NSArray<NSString *>, engine notation), "depth" (NSNumber, completed depth),
/// "shallowBest" (NSString, the depth-1 choice, absent at the end of a game),
/// "volatility" (NSNumber, centipawn swing between the last two depths).
- (NSDictionary<NSString *, id> *)analyzeWithDepth:(NSInteger)depth nodes:(NSInteger)nodes;
@end

NS_ASSUME_NONNULL_END
