#import "AgarParityConfig.h"
#include <math.h>

static NSString * const kKeyStartMass       = @"agar_mod_playerStartMass";
static NSString * const kKeyBotStartMass    = @"agar_mod_botStartMass";
static NSString * const kKeyRandomBotMass   = @"agar_mod_randomizeBotStartMass";
static NSString * const kKeyBotSkins        = @"agar_mod_botSkinsEnabled";
static NSString * const kKeyBotCount        = @"agar_mod_botCount";
static NSString * const kKeyZoomMult        = @"agar_mod_zoomMultiplier";
static NSString * const kKeyMacroEnabled    = @"agar_mod_macroEnabled";
static NSString * const kKeyMacroBurst      = @"agar_mod_macroBurstCount";
static NSString * const kKeyMacroInterval   = @"agar_mod_macroIntervalMs";
static NSString * const kKeyUnlockSkins     = @"agar_mod_unlockAllSkins";
static NSString * const kKeyUnlockEmojis    = @"agar_mod_unlockAllEmojis";
static NSString * const kKeyFreeCoins       = @"agar_mod_freeCoins";
static NSString * const kKeyFreeDNA         = @"agar_mod_freeDNA";
static NSString * const kKeyBlockServers    = @"agar_mod_blockRealServers";
static NSString * const kKeyCustomSrvOn     = @"agar_mod_customServerEnabled";
static NSString * const kKeyCustomSrvHost   = @"agar_mod_customServerHost";
static NSString * const kKeyCustomSrvPort   = @"agar_mod_customServerPort";
static NSString * const kKeyFeedBotCount    = @"agar_mod_feedBotCount";
static NSString * const kKeyNickname        = @"agar_mod_nickname";
static NSString * const kKeyPlayerLevel     = @"agar_mod_playerLevel";
static NSString * const kKeyPlayerXP        = @"agar_mod_playerXP";
static NSString * const kKeyBurstModeActive = @"agar_mod_burstModeActive";
static NSString * const kKeyMassBoostActive = @"agar_mod_massBoostActive";
static NSString * const kKeyXpBoostActive   = @"agar_mod_xpBoostActive";
static NSString * const kKeyPartyCode       = @"agar_mod_partyCode";
static NSString * const kKeyOfflinePartyOn  = @"agar_mod_offlinePartyActive";
static NSString * const kKeyPartyBotNames   = @"agar_mod_partyBotNames";

@implementation AgarParityConfig

+ (AgarParityConfig *)shared {
    static AgarParityConfig *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AgarParityConfig alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if (![ud boolForKey:@"agar_mod_v2_defaults_migrated"]) {
            if ([ud integerForKey:kKeyMacroBurst] == 25 && [ud integerForKey:kKeyMacroInterval] == 8) {
                [ud setInteger:1 forKey:kKeyMacroBurst];
                [ud setInteger:20 forKey:kKeyMacroInterval];
            }
            [ud setBool:NO forKey:kKeyUnlockEmojis];
            [ud setBool:YES forKey:@"agar_mod_v2_defaults_migrated"];
        }
        [ud registerDefaults:@{
            kKeyStartMass: @(10.0),
            kKeyBotStartMass: @(40.0),
            kKeyRandomBotMass: @(NO),
            kKeyBotSkins: @(YES),
            kKeyBotCount: @(60),
            kKeyZoomMult: @(1.0),
            kKeyMacroEnabled: @(YES),
            kKeyMacroBurst: @(1),
            kKeyMacroInterval: @(20),
            kKeyUnlockSkins: @(YES),
            kKeyUnlockEmojis: @(NO),
            kKeyFreeCoins: @(999999),
            kKeyFreeDNA: @(999999),
            kKeyBlockServers: @(YES),
            kKeyCustomSrvOn: @(NO),
            kKeyCustomSrvHost: @"127.0.0.1",
            kKeyCustomSrvPort: @(34567),
            kKeyFeedBotCount: @(0),
            kKeyNickname: @"Player",
            kKeyPlayerLevel: @(1),
            kKeyPlayerXP: @(0),
            kKeyBurstModeActive: @(NO),
            kKeyMassBoostActive: @(YES),
            kKeyXpBoostActive: @(YES),
            kKeyPartyCode: @"",
            kKeyOfflinePartyOn: @(NO),
            kKeyPartyBotNames: @[]
        }];
        _playerStartMass = fmin(10000.0, fmax(10.0, [ud doubleForKey:kKeyStartMass]));
        _botStartMass = fmin(10000.0, fmax(10.0, [ud doubleForKey:kKeyBotStartMass]));
        _randomizeBotStartMass = [ud boolForKey:kKeyRandomBotMass];
        _botSkinsEnabled = [ud boolForKey:kKeyBotSkins];
        _botCount = [ud integerForKey:kKeyBotCount];
        _zoomMultiplier = [ud doubleForKey:kKeyZoomMult];
        _macroEnabled = [ud boolForKey:kKeyMacroEnabled];
        _macroBurstCount = MAX(1, MIN(100, [ud integerForKey:kKeyMacroBurst]));
        _macroIntervalMs = MAX(1, MIN(250, [ud integerForKey:kKeyMacroInterval]));
        _unlockAllSkins = [ud boolForKey:kKeyUnlockSkins];
        _unlockAllEmojis = [ud boolForKey:kKeyUnlockEmojis];
        _freeCoins = (NSUInteger)[ud integerForKey:kKeyFreeCoins];
        _freeDNA = (NSUInteger)[ud integerForKey:kKeyFreeDNA];
        _blockRealServers = [ud boolForKey:kKeyBlockServers];
        _customServerEnabled = [ud boolForKey:kKeyCustomSrvOn];
        _customServerHost = [[ud stringForKey:kKeyCustomSrvHost] copy] ?: @"127.0.0.1";
        _customServerPort = [ud integerForKey:kKeyCustomSrvPort];
        _feedBotCount = [ud integerForKey:kKeyFeedBotCount];
        _playerNickname = [[ud stringForKey:kKeyNickname] copy] ?: @"Player";
        _playerLevel = MAX(1, MIN(150, [ud integerForKey:kKeyPlayerLevel]));
        _playerXP = MAX(0, [ud integerForKey:kKeyPlayerXP]);
        _burstModeActive = [ud boolForKey:kKeyBurstModeActive];
        _massBoostActive = [ud boolForKey:kKeyMassBoostActive];
        _xpBoostActive = [ud boolForKey:kKeyXpBoostActive];
        _partyCode = [[ud stringForKey:kKeyPartyCode] copy] ?: @"";
        _offlinePartyActive = [ud boolForKey:kKeyOfflinePartyOn];
        NSArray *savedPartyBots = [ud arrayForKey:kKeyPartyBotNames];
        _partyBotNames = [savedPartyBots isKindOfClass:[NSArray class]] ? [savedPartyBots copy] : @[];
    }
    return self;
}

- (void)save {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setDouble:_playerStartMass forKey:kKeyStartMass];
    [ud setDouble:_botStartMass forKey:kKeyBotStartMass];
    [ud setBool:_randomizeBotStartMass forKey:kKeyRandomBotMass];
    [ud setBool:_botSkinsEnabled forKey:kKeyBotSkins];
    [ud setInteger:_botCount forKey:kKeyBotCount];
    [ud setDouble:_zoomMultiplier forKey:kKeyZoomMult];
    [ud setBool:_macroEnabled forKey:kKeyMacroEnabled];
    [ud setInteger:_macroBurstCount forKey:kKeyMacroBurst];
    [ud setInteger:_macroIntervalMs forKey:kKeyMacroInterval];
    [ud setBool:_unlockAllSkins forKey:kKeyUnlockSkins];
    [ud setBool:_unlockAllEmojis forKey:kKeyUnlockEmojis];
    [ud setInteger:(NSInteger)_freeCoins forKey:kKeyFreeCoins];
    [ud setInteger:(NSInteger)_freeDNA forKey:kKeyFreeDNA];
    [ud setBool:_blockRealServers forKey:kKeyBlockServers];
    [ud setBool:_customServerEnabled forKey:kKeyCustomSrvOn];
    [ud setObject:_customServerHost forKey:kKeyCustomSrvHost];
    [ud setInteger:_customServerPort forKey:kKeyCustomSrvPort];
    [ud setInteger:_feedBotCount forKey:kKeyFeedBotCount];
    [ud setObject:_playerNickname forKey:kKeyNickname];
    [ud setInteger:_playerLevel forKey:kKeyPlayerLevel];
    [ud setInteger:_playerXP forKey:kKeyPlayerXP];
    [ud setBool:_burstModeActive forKey:kKeyBurstModeActive];
    [ud setBool:_massBoostActive forKey:kKeyMassBoostActive];
    [ud setBool:_xpBoostActive forKey:kKeyXpBoostActive];
    [ud setObject:_partyCode ?: @"" forKey:kKeyPartyCode];
    [ud setBool:_offlinePartyActive forKey:kKeyOfflinePartyOn];
    [ud setObject:_partyBotNames ?: @[] forKey:kKeyPartyBotNames];
    [ud synchronize];
}

- (double)playerStartRadius {
    double m = fmin(10000.0, fmax(10.0, _playerStartMass));
    return sqrt(m) * 10.0;
}

- (double)botStartRadius {
    double m = fmin(10000.0, fmax(10.0, _botStartMass));
    return sqrt(m) * 10.0;
}

- (void)addPartyBot {
    static NSArray<NSString *> *kProNames = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kProNames = @[@"Jumbo", @"Wun Wun", @"Sir", @"TyT", @"Goku", @"Vegeta", @"Piccolo", @"Doge", @"Sanik", @"King"];
    });
    NSMutableArray<NSString *> *arr = [_partyBotNames mutableCopy] ?: [NSMutableArray array];
    if (arr.count >= 10) return;
    NSString *base = kProNames[arr.count % kProNames.count];
    [arr addObject:[NSString stringWithFormat:@"[PARTY] %@", base]];
    _partyBotNames = [arr copy];
    [self save];
}

- (void)removeLastPartyBot {
    if (_partyBotNames.count == 0) return;
    NSMutableArray<NSString *> *arr = [_partyBotNames mutableCopy];
    [arr removeLastObject];
    _partyBotNames = [arr copy];
    [self save];
}

- (void)clearPartyBots {
    _partyBotNames = @[];
    [self save];
}

static NSInteger AgarXPRequiredForNextLevel(NSInteger level) {
    static NSArray<NSNumber *> *xpTable = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSNumber *> *arr = [NSMutableArray arrayWithCapacity:155];
        NSString *path = [[NSBundle mainBundle] pathForResource:@"Slice_Gameplay - XP to Level" ofType:@"plist"];
        NSArray *plist = path.length ? [NSArray arrayWithContentsOfFile:path] : nil;
        if ([plist isKindOfClass:[NSArray class]]) {
            for (id item in plist) {
                if (![item isKindOfClass:[NSDictionary class]]) continue;
                id v = item[@"xpToNextLevel"];
                NSNumber *num = [v isKindOfClass:[NSDictionary class]] ? v[@"_value"] : nil;
                if ([num isKindOfClass:[NSNumber class]]) {
                    [arr addObject:num];
                }
            }
        }
        xpTable = [arr copy];
    });
    if (level >= 150) return 500000;
    NSInteger idx = level - 1;
    if (idx >= 0 && idx < (NSInteger)xpTable.count) {
        return MAX(35, xpTable[(NSUInteger)idx].integerValue);
    }
    return MAX(100, level * level * 50);
}

- (void)awardOfflineMatchXP:(NSInteger)xpGained {
    if (xpGained <= 0) return;
    NSInteger mult = _xpBoostActive ? 3 : 1;
    NSInteger total = _playerXP + xpGained * mult;
    while (_playerLevel < 150) {
        NSInteger req = AgarXPRequiredForNextLevel(_playerLevel);
        if (total < req) break;
        total -= req;
        _playerLevel += 1;
    }
    _playerXP = total;
    [self save];
}

@end
