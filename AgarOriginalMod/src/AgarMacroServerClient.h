#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, AgarMacroConnState) {
    AgarMacroConnStateDisconnected = 0,
    AgarMacroConnStateConnecting   = 1,
    AgarMacroConnStateConnected    = 2,
    AgarMacroConnStateError        = 3
};

@interface AgarMacroServerClient : NSObject

@property (class, readonly, nonatomic) AgarMacroServerClient *shared;

@property (nonatomic, readonly) AgarMacroConnState state;
@property (nonatomic, readonly, copy) NSString *statusText;
@property (nonatomic, readonly) double pingMs;
@property (nonatomic, readonly) double playerMass;
@property (nonatomic, readonly) uint32_t ownerID;
@property (nonatomic, readonly) NSInteger liveCellCount;

- (void)connectToHost:(NSString *)host port:(uint16_t)port nickname:(NSString *)nickname skin:(NSString *)skin;
- (void)disconnect;

- (void)sendInputX:(float)dx y:(float)dy speed:(float)speed stop:(BOOL)stop;
- (void)sendSplit;
- (void)sendEjectTimes:(uint8_t)times;
- (void)sendRespawnWithNickname:(NSString *)nickname skin:(NSString *)skin;
- (void)sendFeedBotsCount:(uint8_t)count name:(NSString *)name skin:(NSString *)skin;

@end

NS_ASSUME_NONNULL_END
