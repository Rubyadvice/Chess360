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
@end

NS_ASSUME_NONNULL_END
