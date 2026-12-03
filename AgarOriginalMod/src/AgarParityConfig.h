#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AgarParityConfig : NSObject

@property (class, readonly, nonatomic) AgarParityConfig *shared;

@property (nonatomic, assign) double playerStartMass;
@property (nonatomic, assign) double botStartMass;
@property (nonatomic, assign) BOOL randomizeBotStartMass;
@property (nonatomic, assign) BOOL botSkinsEnabled;
@property (nonatomic, assign) NSInteger botCount;
@property (nonatomic, assign) double zoomMultiplier;

@property (nonatomic, assign) BOOL macroEnabled;
@property (nonatomic, assign) NSInteger macroBurstCount;
@property (nonatomic, assign) NSInteger macroIntervalMs;

@property (nonatomic, assign) BOOL unlockAllSkins;
@property (nonatomic, assign) BOOL unlockAllEmojis;
@property (nonatomic, assign) NSUInteger freeCoins;
@property (nonatomic, assign) NSUInteger freeDNA;
@property (nonatomic, assign) BOOL blockRealServers;

@property (nonatomic, assign) BOOL customServerEnabled;
@property (nonatomic, copy) NSString *customServerHost;
@property (nonatomic, assign) NSInteger customServerPort;
@property (nonatomic, assign) NSInteger feedBotCount;
@property (nonatomic, copy) NSString *playerNickname;
@property (nonatomic, assign) NSInteger playerLevel;
@property (nonatomic, assign) NSInteger playerXP;
@property (nonatomic, assign) BOOL burstModeActive;
@property (nonatomic, assign) BOOL massBoostActive;
@property (nonatomic, assign) BOOL xpBoostActive;
@property (nonatomic, copy) NSString *partyCode;
@property (nonatomic, assign) BOOL offlinePartyActive;
@property (nonatomic, copy) NSArray<NSString *> *partyBotNames;

- (void)save;
- (void)awardOfflineMatchXP:(NSInteger)xpGained;
- (double)playerStartRadius;
- (double)botStartRadius;
- (void)addPartyBot;
- (void)removeLastPartyBot;
- (void)clearPartyBots;

@end

NS_ASSUME_NONNULL_END
