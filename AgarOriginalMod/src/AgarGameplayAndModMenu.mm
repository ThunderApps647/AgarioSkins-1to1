#import "AgarSwizzle.h"
#import "AgarParityConfig.h"
#import "AgarMacroServerClient.h"
#import "AgarAudioEngine.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <memory>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

extern "C" void AgarEnsurePostLoginServices(void);
extern "C" void AgarKickMenuMainVisibleObj(id mm);
extern "C" void AgarSetNativePartyCode(NSString *code);
extern "C" void AgarRefreshActiveMyPartyView(void);

namespace {

static IMP sOrigCalculateZoom = NULL;
static IMP sOrigOnInputAxisChanged = NULL;
static IMP sOrigPlaySoundsOnAbsorption = NULL;
static IMP sOrigControlsSetupControls = NULL;
static IMP sOrigControlsShootMass = NULL;
static IMP sOrigControlsMaybeShootMass = NULL;
static IMP sOrigControlsSplitPlayer = NULL;
static IMP sOrigArrayWithContentsOfFile = NULL;
static IMP sOrigDictWithContentsOfFile = NULL;
static IMP sOrigDataWithContentsOfFile = NULL;
static IMP sOrigDataWithContentsOfFileOpts = NULL;
static IMP sOrigJSONObjectWithData = NULL;
static IMP sOrigBundlePathForRes = NULL;
static IMP sOrigBundlePathForResDir = NULL;
static IMP sOrigOfflineArenaUpdate = NULL;
static IMP sOrigOfflineArenaSetupView = NULL;
static IMP sOrigSoftBodyCellInit = NULL;
static IMP sOrigSoftBodySetupSkin = NULL;
static IMP sOrigSoftBodySetupColor = NULL;
static IMP sOrigSoftBodyDrawOutline = NULL;
static IMP sOrigSoftBodyDrawSkinTexture = NULL;
static IMP sOrigBaseArenaOnCellAbsorption = NULL;
static IMP sOrigMaybeSetupSeasonToken = NULL;
static IMP sOrigMaybeSetupAdventureToken = NULL;
static IMP sOrigSetupArenaTokenWithSkinId = NULL;
static IMP sOrigMaybeAddSeasonMultiplier = NULL;
static IMP sOrigMaybeAddAdvMultiplier = NULL;
static IMP sOrigMaybeSetupPowerUpSkin = NULL;
static IMP sOrigCollectibleGetMultiplier = NULL;
static IMP sOrigCollectibleUpdateSeason = NULL;
static IMP sOrigCollectibleUpdateAdventure = NULL;
static IMP sOrigSetOfflineModeSettings = NULL;
static IMP sOrigMCScrollSetFriction = NULL;
static IMP sOrigMCScrollSetDragForce = NULL;
static IMP sOrigMCScrollSetTapTolerance = NULL;
static IMP sOrigMCScrollTouchEnded = NULL;
static IMP sOrigMCScrollTouchMoved = NULL;
static IMP sOrigMCScrollDidLoad = NULL;
static IMP sOrigMCScrollOnEnter = NULL;
static IMP sOrigMCScrollRebuild = NULL;

static void AgarTriggerLvl3MorphForId(uint32_t killerCellOrOwnerId);
static void AgarTickTrackedLvl3Skins(void);
static IMP sOrigControlsEnableBurst = NULL;
static IMP sOrigScoreUpdateScore = NULL;
static IMP sOrigScoreShowAndSet = NULL;
static IMP sOrigScoreSetForGameType = NULL;
static IMP sOrigFriendDidLoad = NULL;
static IMP sOrigFriendTrackClosest = NULL;
static IMP sOrigFriendUpdate = NULL;
static IMP sOrigLbSetup = NULL;
static IMP sOrigLbSetPlayerFull = NULL;
static IMP sOrigLbSetPlayerShort = NULL;
static IMP sOrigHlpSetupDisplay = NULL;
static IMP sOrigHlpSetAvatar = NULL;
static IMP sOrigHlpSetFull = NULL;
static __weak id sActiveControlsWidget = nil;
static __weak id sActiveArenaView = nil;
static uint64_t sOfflineMatchEpoch = 1;
static uint64_t sPartyOwnerEpoch = 0;
static std::unordered_map<uint32_t, NSUInteger> sPartyOwnerToSlot;
static std::unordered_set<uint32_t> sNonPartyOwners;
static std::unordered_map<uint32_t, std::string> sOwnerSkinMap;
static std::unordered_map<uint32_t, std::string> sCellIdSkinMap;
static std::unordered_set<uint32_t> sPlayerCellIds;
static std::unordered_map<std::string, std::string> sOrigBotNameToCustom;
static std::unordered_map<std::string, NSUInteger> sLbNameToPartySlot;
static uint64_t sLbPartyEpoch = 0;
static uint32_t sPlayerOwnerId = 0;
static NSString *sLastPlayerSkinId = nil;
static float sLastOutwardAimX = 1.0f;
static float sLastOutwardAimY = 0.0f;
static BOOL sHasOutwardAim = NO;
static BOOL sPauseNoCenterFeedActive = NO;
static CFTimeInterval sPauseNoCenterFeedUntil = 0.0;
static int sPrevPlayerAliveCount = 0;
static float sPrevPlayerCX = 0.0f;
static float sPrevPlayerCY = 0.0f;
static float sPrevPlayerMaxR = 0.0f;
static int32_t sPeakMatchScore = 0;
static uint64_t sPeakScoreEpoch = 0;
static CFTimeInterval sLastVirusPopSfxTime = 0.0;
static std::vector<std::pair<float, float>> sPrevVirusPositions;
struct AgarPartyTrackPoint {
    uint32_t ownerId;
    float x;
    float y;
    std::string name;
};
static float sLivePlayerTrackX = 0.0f;
static float sLivePlayerTrackY = 0.0f;
static BOOL sLivePlayerTrackAlive = NO;
static std::vector<AgarPartyTrackPoint> sLivePartyTrackPoints;

static inline BOOL AgarIsSafePtr(const void *p) {
    uintptr_t v = (uintptr_t)p;
    return p != nullptr && v > 0x100000000ULL && ((v & 0x3ULL) == 0);
}

extern "C" void AgarArmPauseNoCenterFeed(void) {
    sPauseNoCenterFeedActive = YES;
    sPauseNoCenterFeedUntil = CACurrentMediaTime() + 12.0;
}

struct AgarConfigValue {
    union {
        int64_t i64;
        double f64;
    };
    uint8_t type; // 0 = null sentinel, 1 = int64, 2 = double, 3 = int64
};

extern "C" void AgarApplyLiveCppConfig(void) {
    @try {
        intptr_t slide = _dyld_get_image_vmaddr_slide(0);
        auto getSingleton = (void *(*)(void))(uintptr_t)(0x100004620ULL + slide);
        auto getConfigData = (void *(*)(void *))(uintptr_t)(0x10032DE40ULL + slide);
        auto getGameplaySetting = (AgarConfigValue *(*)(void *, const std::string *, const std::string *))(uintptr_t)(0x1001C3A54ULL + slide);
        auto getOfflineSetting = (AgarConfigValue *(*)(void *, const std::string *, const std::string *, const std::string *))(uintptr_t)(0x1001C32A8ULL + slide);
        uintptr_t sentinelAddr = (uintptr_t)(0x1037DF9B8ULL + slide);

        void *singleton = getSingleton();
        if (!singleton) return;
        void *cfgData = getConfigData(singleton);
        if (!cfgData) return;

        AgarParityConfig *cfg = AgarParityConfig.shared;
        double startRad = fmin(1000.0, fmax(31.6227766, cfg.playerStartRadius));
        double botRad = fmin(1000.0, fmax(31.6227766, cfg.botStartRadius));
        int64_t maxBots = (int64_t)MAX(5, MIN(cfg.botCount, 120));
        int64_t startPop = (int64_t)MAX(5, MIN(maxBots, maxBots / 2));
        if (cfg.burstModeActive) {
            maxBots = MAX(maxBots, 70);
            startPop = MAX(startPop, 30);
        }

        auto isMutableScalar = [sentinelAddr](AgarConfigValue *v) -> BOOL {
            if (!v || (uintptr_t)v == sentinelAddr) return NO;
            return (v->type == 1 || v->type == 2 || v->type == 3);
        };

        std::string keyBaseRad("baseRadius");
        const char *modes[] = {"free_for_all", "free_for_all_burst", "battle_royale", "offline", "experimental"};
        for (const char *m : modes) {
            std::string modeStr(m);
            AgarConfigValue *v = getGameplaySetting(cfgData, &keyBaseRad, &modeStr);
            if (isMutableScalar(v)) {
                v->f64 = startRad;
                v->type = 2;
            }
        }

        const char *tables[] = {
            "Offline Mode - Settings",
            "Off. Solo Lev. Easy - Settings",
            "Off. Solo Levelling - Settings",
            "Offline Quest TLE - Settings",
            "Offline Zen Mode - Settings",
        };
        std::string colVal("value");
        std::string kMaxBots("maxBotsInArena");
        std::string kStartPop("startingPopulationSize");
        std::string kBotAdv("botRelativeSizeAdvantage");
        std::string kBotDecay("maxDecayRateForBots");
        std::string kPlayerDecay("maxDecayRateForPlayer");
        std::string kAdaptedRad("baseRadiusForAdaptedDecay");
        std::string kMaxCellRad("maxCellRadius");
        std::string kBotMaxSplit("botMaxSplit");
        std::string kMinViewBots("minSizeViewportForBots");
        std::string kMaxViewBots("maxSizeViewportForBots");
        std::string kBotUpdateMs("botUpdateRateInMillis");
        std::string kBotSkipRate("botUpdateSkipRate");
        std::string kBlinderDeploy("timeToDeployBlinderBots");
        std::string kTimeSpawnBots("timeToSpawnBots");

        for (const char *t : tables) {
            std::string tbl(t);
            AgarConfigValue *vMax = getOfflineSetting(cfgData, &kMaxBots, &tbl, &colVal);
            if (isMutableScalar(vMax)) {
                vMax->i64 = maxBots;
                vMax->type = 1;
            }
            AgarConfigValue *vPop = getOfflineSetting(cfgData, &kStartPop, &tbl, &colVal);
            if (isMutableScalar(vPop)) {
                vPop->i64 = startPop;
                vPop->type = 1;
            }
            AgarConfigValue *vAdv = getOfflineSetting(cfgData, &kBotAdv, &tbl, &colVal);
            if (isMutableScalar(vAdv)) {
                vAdv->f64 = 1.0;
                vAdv->type = 2;
            }
            AgarConfigValue *vDec = getOfflineSetting(cfgData, &kBotDecay, &tbl, &colVal);
            if (isMutableScalar(vDec)) {
                vDec->f64 = 0.99998;
                vDec->type = 2;
            }
            AgarConfigValue *vPDec = getOfflineSetting(cfgData, &kPlayerDecay, &tbl, &colVal);
            if (isMutableScalar(vPDec)) {
                vPDec->f64 = 0.99998;
                vPDec->type = 2;
            }
            AgarConfigValue *vARad = getOfflineSetting(cfgData, &kAdaptedRad, &tbl, &colVal);
            if (isMutableScalar(vARad)) {
                vARad->f64 = 10000.0;
                vARad->type = 2;
            }
            AgarConfigValue *vMCR = getOfflineSetting(cfgData, &kMaxCellRad, &tbl, &colVal);
            if (isMutableScalar(vMCR)) {
                vMCR->f64 = 3000.0;
                vMCR->type = 2;
            }
            AgarConfigValue *vBMS = getOfflineSetting(cfgData, &kBotMaxSplit, &tbl, &colVal);
            if (isMutableScalar(vBMS)) {
                vBMS->i64 = 16;
                vBMS->type = 1;
            }
            AgarConfigValue *vMinV = getOfflineSetting(cfgData, &kMinViewBots, &tbl, &colVal);
            if (isMutableScalar(vMinV)) {
                vMinV->i64 = 1200;
                vMinV->type = 1;
            }
            AgarConfigValue *vMaxV = getOfflineSetting(cfgData, &kMaxViewBots, &tbl, &colVal);
            if (isMutableScalar(vMaxV)) {
                vMaxV->i64 = 3500;
                vMaxV->type = 1;
            }
            AgarConfigValue *vUpdMs = getOfflineSetting(cfgData, &kBotUpdateMs, &tbl, &colVal);
            if (isMutableScalar(vUpdMs)) {
                vUpdMs->i64 = 25;
                vUpdMs->type = 1;
            }
            AgarConfigValue *vSkip = getOfflineSetting(cfgData, &kBotSkipRate, &tbl, &colVal);
            if (isMutableScalar(vSkip)) {
                vSkip->i64 = 1;
                vSkip->type = 1;
            }
            AgarConfigValue *vBlind = getOfflineSetting(cfgData, &kBlinderDeploy, &tbl, &colVal);
            if (isMutableScalar(vBlind)) {
                vBlind->i64 = 15;
                vBlind->type = 1;
            }
            AgarConfigValue *vSpawn = getOfflineSetting(cfgData, &kTimeSpawnBots, &tbl, &colVal);
            if (isMutableScalar(vSpawn)) {
                vSpawn->i64 = 15;
                vSpawn->type = 1;
            }
        }

        // Mutate live Offline Mode - Bots rows (bot start mass + randomizeBotStartMass + pro weights)
        using GetTableRowsFn = void *(*)(void *, const std::string *);
        using GetRowFieldFn = AgarConfigValue *(*)(void *, const std::string *, const void *);
        auto getTableRows = (GetTableRowsFn)(uintptr_t)(0x1001C3290ULL + slide);
        auto getRowField = (GetRowFieldFn)(uintptr_t)(0x1001C35F4ULL + slide);
        struct RowVec {
            uint8_t *begin;
            uint8_t *end;
        };
        const char *botTables[] = {
            "Offline Mode - Bots",
            "Off. Solo Levelling - Bots",
            "Off. Solo Lev. Easy - Bots",
        };
        std::string kInitRad("initialRadius");
        std::string kAdvantage("advantage");
        double upperRandomMass = fmax(2500.0, fmin(10000.0, cfg.botStartMass));

        for (const char *bt : botTables) {
            std::string bTbl(bt);
            RowVec *vec = (RowVec *)getTableRows(cfgData, &bTbl);
            if (!vec || !vec->begin || vec->end <= vec->begin) continue;
            ptrdiff_t byteLen = vec->end - vec->begin;
            if ((byteLen % 0x28) != 0 || (byteLen / 0x28) > 64) continue;
            for (uint8_t *row = vec->begin; row < vec->end; row += 0x28) {
                double targetRad = botRad;
                if (cfg.randomizeBotStartMass) {
                    double m = 40.0 + ((double)arc4random_uniform(10000) / 10000.0) * (upperRandomMass - 40.0);
                    targetRad = sqrt(m) * 10.0;
                }
                AgarConfigValue *vRad = getRowField(cfgData, &kInitRad, row);
                if (isMutableScalar(vRad)) {
                    vRad->f64 = targetRad;
                    vRad->type = 2;
                }
                AgarConfigValue *vBotAdv = getRowField(cfgData, &kAdvantage, row);
                if (isMutableScalar(vBotAdv)) {
                    vBotAdv->i64 = 1;
                    vBotAdv->type = 1;
                }
            }
        }
    } @catch (...) {
    }
}

static void HookedSetOfflineModeSettings(id self, SEL _cmd, unsigned int mode) {
    AgarApplyLiveCppConfig();
    if (sOrigSetOfflineModeSettings) {
        ((void (*)(id, SEL, unsigned int))sOrigSetOfflineModeSettings)(self, _cmd, mode);
    }
}

static void PatchOfflineSettingsArrayInPlace(NSMutableArray *arr, AgarParityConfig *cfg) {
    NSInteger maxBots = cfg.botCount;
    NSInteger startPop = MAX(5, MIN(maxBots, maxBots / 2));
    if (cfg.burstModeActive) {
        maxBots = MAX(maxBots, 70);
        startPop = MAX(startPop, 30);
    }
    for (id item in arr) {
        if (![item isKindOfClass:[NSMutableDictionary class]]) continue;
        NSMutableDictionary *entry = (NSMutableDictionary *)item;
        NSDictionary *keyDict = [entry[@"key"] isKindOfClass:[NSDictionary class]] ? entry[@"key"] : nil;
        NSString *keyName = [keyDict[@"_value"] isKindOfClass:[NSString class]] ? keyDict[@"_value"] : nil;
        NSMutableDictionary *valDict = [entry[@"value"] isKindOfClass:[NSMutableDictionary class]] ? entry[@"value"] : nil;
        if (!keyName || !valDict) continue;

        if ([keyName isEqualToString:@"maxBotsInArena"]) {
            valDict[@"_value"] = @(maxBots);
        } else if ([keyName isEqualToString:@"startingPopulationSize"]) {
            valDict[@"_value"] = @(startPop);
        } else if ([keyName isEqualToString:@"botRelativeSizeAdvantage"]) {
            valDict[@"_value"] = @(1.0);
        } else if ([keyName isEqualToString:@"maxDecayRateForPlayer"] || [keyName isEqualToString:@"maxDecayRateForBots"]) {
            valDict[@"_value"] = @(cfg.burstModeActive ? 0.99992 : 0.99998);
        } else if ([keyName isEqualToString:@"baseRadiusForAdaptedDecay"]) {
            valDict[@"_value"] = @(cfg.burstModeActive ? 6000 : 10000);
        } else if ([keyName isEqualToString:@"maxCellRadius"]) {
            valDict[@"_value"] = @(3000);
        } else if ([keyName isEqualToString:@"botMaxSplit"]) {
            valDict[@"_value"] = @(16);
        } else if ([keyName isEqualToString:@"minSizeViewportForBots"]) {
            valDict[@"_value"] = @(1200);
        } else if ([keyName isEqualToString:@"maxSizeViewportForBots"]) {
            valDict[@"_value"] = @(3500);
        } else if ([keyName isEqualToString:@"botUpdateRateInMillis"]) {
            valDict[@"_value"] = @(cfg.burstModeActive ? 18 : 25);
        } else if ([keyName isEqualToString:@"botUpdateSkipRate"]) {
            valDict[@"_value"] = @(1);
        } else if ([keyName isEqualToString:@"timeToDeployBlinderBots"] || [keyName isEqualToString:@"timeToSpawnBots"]) {
            valDict[@"_value"] = @(cfg.burstModeActive ? 8 : 15);
        } else if ([keyName isEqualToString:@"startingPopulationType"]) {
            valDict[@"_value"] = @"predator";
        } else if ([keyName isEqualToString:@"maxAllowedMatches"]) {
            valDict[@"_value"] = @(999999);
        } else if ([keyName isEqualToString:@"maxRewardedMatchesPerDay"]) {
            valDict[@"_value"] = @(999999);
        } else if ([keyName isEqualToString:@"churnThresholdInSecs"]) {
            valDict[@"_value"] = @(999999);
        } else if ([keyName isEqualToString:@"isOfflineAvailable"]) {
            valDict[@"_value"] = @"YES";
        } else if ([keyName isEqualToString:@"spawnFeatureTokens"]) {
            id inner = valDict[@"_value"];
            if ([inner isKindOfClass:[NSMutableDictionary class]]) {
                NSMutableDictionary *ab = (NSMutableDictionary *)inner;
                for (NSString *sk in @[@"A", @"B", @"Control", @"default"]) {
                    if (ab[sk]) ab[sk] = @"YES";
                }
            } else {
                valDict[@"_value"] = @"YES";
            }
        }
    }
}

static void PatchTokenPeriodsArrayInPlace(NSMutableArray *arr) {
    if (![arr isKindOfClass:[NSMutableArray class]] || arr.count == 0) return;
    for (NSUInteger i = 0; i < arr.count; ++i) {
        id item = arr[i];
        if (![item isKindOfClass:[NSMutableDictionary class]]) continue;
        NSMutableDictionary *row = (NSMutableDictionary *)item;
        NSDictionary *idDict = [row[@"id"] isKindOfClass:[NSDictionary class]] ? row[@"id"] : nil;
        NSString *rid = [idDict[@"_value"] isKindOfClass:[NSString class]] ? idDict[@"_value"] : @"";
        if ([rid isEqualToString:@"default"] || i == arr.count - 1) {
            NSMutableDictionary *sd = [row[@"startsAt"] isKindOfClass:[NSMutableDictionary class]] ? row[@"startsAt"] : nil;
            NSMutableDictionary *ed = [row[@"endsAt"] isKindOfClass:[NSMutableDictionary class]] ? row[@"endsAt"] : nil;
            if (sd) sd[@"_value"] = @"2020-01-01T00:00:00Z";
            if (ed) ed[@"_value"] = @"2099-12-31T23:59:59Z";
        }
    }
}

static void PatchOfflineBotsArrayInPlace(NSMutableArray *arr, AgarParityConfig *cfg) {
    double botRadius = cfg.botStartRadius;
    NSDictionary<NSString *, NSNumber *> *proWeights = @{
        @"predator": @7,
        @"blinder": @3,
        @"gardener": @2,
        @"normal": @1
    };
    for (id item in arr) {
        if (![item isKindOfClass:[NSMutableDictionary class]]) continue;
        NSMutableDictionary *entry = (NSMutableDictionary *)item;
        NSMutableDictionary *adv = [entry[@"advantage"] isKindOfClass:[NSMutableDictionary class]] ? entry[@"advantage"] : nil;
        if (adv && adv[@"_value"] != nil) {
            adv[@"_value"] = @(1);
        }
        NSDictionary *btDict = [entry[@"botType"] isKindOfClass:[NSDictionary class]] ? entry[@"botType"] : nil;
        NSString *botType = [btDict[@"_value"] isKindOfClass:[NSString class]] ? btDict[@"_value"] : @"";
        NSNumber *wNum = proWeights[botType];
        NSMutableDictionary *dw = [entry[@"distWeight"] isKindOfClass:[NSMutableDictionary class]] ? entry[@"distWeight"] : nil;
        if (dw && dw[@"_value"] != nil) {
            dw[@"_value"] = wNum ?: @0;
        }
        NSMutableDictionary *ra = [entry[@"respawnAs"] isKindOfClass:[NSMutableDictionary class]] ? entry[@"respawnAs"] : nil;
        if (ra && ra[@"_value"] != nil && wNum != nil) {
            ra[@"_value"] = @"predator";
        }
        if (cfg.randomizeBotStartMass) {
            double upperMass = fmax(2500.0, fmin(10000.0, cfg.botStartMass));
            botRadius = sqrt(40.0 + ((double)arc4random_uniform(10000) / 10000.0) * (upperMass - 40.0)) * 10.0;
        }
        NSMutableDictionary *initRad = [entry[@"initialRadius"] isKindOfClass:[NSMutableDictionary class]] ? entry[@"initialRadius"] : nil;
        if (!initRad) continue;
        id inner = initRad[@"_value"];
        if ([inner isKindOfClass:[NSNumber class]]) {
            initRad[@"_value"] = @(botRadius);
        } else if ([inner isKindOfClass:[NSMutableDictionary class]]) {
            NSMutableDictionary *ab = (NSMutableDictionary *)inner;
            if ([ab[@"A"] isKindOfClass:[NSNumber class]]) ab[@"A"] = @(botRadius);
            if ([ab[@"B"] isKindOfClass:[NSNumber class]]) ab[@"B"] = @(botRadius);
            if ([ab[@"Control"] isKindOfClass:[NSNumber class]]) ab[@"Control"] = @(botRadius);
            if ([ab[@"default"] isKindOfClass:[NSNumber class]]) ab[@"default"] = @(botRadius);
        }
    }
}

static void PatchValueMapDictInPlace(NSMutableDictionary *valueMap, AgarParityConfig *cfg) {
    double startRad = cfg.playerStartRadius;
    NSArray<NSString *> *keys = @[@"k13_0_1", @"k13_0_2", @"k13_0_3", @"k13_0_4", @"k13_0_12"];
    for (NSString *k in keys) {
        if (valueMap[k] != nil) {
            valueMap[k] = @(startRad);
        }
    }
    NSArray<NSString *> *shootCdKeys = @[@"k13_52_1", @"k13_52_2", @"k13_52_3", @"k13_52_4", @"k13_52_12"];
    for (NSString *ck in shootCdKeys) {
        if (valueMap[ck] != nil) {
            valueMap[ck] = @(1);
        }
    }
    valueMap[@"k10_12_1"] = @"YES";
}

static id DeepMutableCopyIfNeeded(id obj) {
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *m = [NSMutableDictionary dictionaryWithCapacity:[obj count]];
        [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
            (void)stop;
            m[key] = DeepMutableCopyIfNeeded(val);
        }];
        return m;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:[obj count]];
        for (id item in (NSArray *)obj) {
            [a addObject:DeepMutableCopyIfNeeded(item)];
        }
        return a;
    }
    return obj;
}

static void PatchFTUEArrayInPlace(NSMutableArray *arr) {
    for (id item in arr) {
        if (![item isKindOfClass:[NSMutableDictionary class]]) continue;
        NSMutableDictionary *entry = (NSMutableDictionary *)item;
        NSDictionary *keyDict = [entry[@"key"] isKindOfClass:[NSDictionary class]] ? entry[@"key"] : nil;
        NSString *keyName = [keyDict[@"_value"] isKindOfClass:[NSString class]] ? keyDict[@"_value"] : nil;
        NSMutableDictionary *valDict = [entry[@"value"] isKindOfClass:[NSMutableDictionary class]] ? entry[@"value"] : nil;
        if (!keyName || !valDict) continue;

        id inner = valDict[@"_value"];
        if ([keyName isEqualToString:@"isNewUserFlowEnabled"] || [keyName isEqualToString:@"isEasyModeAllowedOnSoloLevelling"]) {
            if ([inner isKindOfClass:[NSMutableDictionary class]]) {
                NSMutableDictionary *ab = (NSMutableDictionary *)inner;
                for (NSString *sk in @[@"A", @"B", @"Control", @"default"]) {
                    if (ab[sk]) ab[sk] = @"NO";
                }
            } else {
                valDict[@"_value"] = @"NO";
            }
        } else if ([keyName isEqualToString:@"classicMoreGamesUnlockLevel"] ||
                   [keyName isEqualToString:@"amountOfFTUEEasyModeGames"] ||
                   [keyName isEqualToString:@"minGamesBeforeSpawningAllTokens"] ||
                   [keyName isEqualToString:@"numberOfFTUEPotions"]) {
            if ([inner isKindOfClass:[NSMutableDictionary class]]) {
                NSMutableDictionary *ab = (NSMutableDictionary *)inner;
                for (NSString *sk in @[@"A", @"B", @"Control", @"default"]) {
                    if (ab[sk]) ab[sk] = @(0);
                }
            } else {
                valDict[@"_value"] = @(0);
            }
        }
    }
}

static id HookedArrayWithContentsOfFile(Class self, SEL _cmd, NSString *path) {
    id result = ((id (*)(Class, SEL, NSString *))sOrigArrayWithContentsOfFile)(self, _cmd, path);
    if (![result isKindOfClass:[NSArray class]] || !path) return result;

    if ([path containsString:@"Slice_Offline Mode - Settings"] ||
        [path containsString:@"Slice_Offline Mode - Bots"] ||
        [path containsString:@"Slice_Default Settings - FTUE"] ||
        [path containsString:@"Token Periods"]) {
        NSMutableArray *m = DeepMutableCopyIfNeeded(result);
        AgarParityConfig *cfg = AgarParityConfig.shared;
        if ([path containsString:@"Offline Mode - Settings"]) {
            PatchOfflineSettingsArrayInPlace(m, cfg);
        } else if ([path containsString:@"Offline Mode - Bots"]) {
            PatchOfflineBotsArrayInPlace(m, cfg);
        } else if ([path containsString:@"Token Periods"]) {
            PatchTokenPeriodsArrayInPlace(m);
        } else {
            PatchFTUEArrayInPlace(m);
        }
        return m;
    }
    return result;
}

static id HookedDictionaryWithContentsOfFile(Class self, SEL _cmd, NSString *path) {
    id result = ((id (*)(Class, SEL, NSString *))sOrigDictWithContentsOfFile)(self, _cmd, path);
    if (![result isKindOfClass:[NSDictionary class]] || !path) return result;

    if ([path containsString:@"ValueMap"] && [result[@"valueMap"] isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *m = DeepMutableCopyIfNeeded(result);
        if ([m[@"valueMap"] isKindOfClass:[NSMutableDictionary class]]) {
            PatchValueMapDictInPlace(m[@"valueMap"], AgarParityConfig.shared);
        }
        return m;
    }
    return result;
}

static NSData *AgarMaybePatchConfigDataForPath(NSData *data, NSString *path) {
    if (![data isKindOfClass:[NSData class]] || data.length == 0 || !path) return data;
    NSString *last = path.lastPathComponent;
    BOOL isGameCfg = [last isEqualToString:@"GameConfiguration.json"];
    BOOL isValMap = [last isEqualToString:@"ValueMap.json"];
    BOOL isOffSet = [last isEqualToString:@"Slice_Offline Mode - Settings.plist"];
    BOOL isOffBots = [last isEqualToString:@"Slice_Offline Mode - Bots.plist"] ||
                     [last isEqualToString:@"Slice_Off. Solo Levelling - Bots.plist"] ||
                     [last isEqualToString:@"Slice_Off. Solo Lev. Easy - Bots.plist"];
    BOOL isFtue = [last isEqualToString:@"Slice_Default Settings - FTUE.plist"];
    if (!isGameCfg && !isValMap && !isOffSet && !isOffBots && !isFtue) return data;

    @try {
        AgarParityConfig *cfg = AgarParityConfig.shared;
        if (isGameCfg || isValMap) {
            id (*origJSON)(Class, SEL, NSData *, NSJSONReadingOptions, NSError **) =
                (id (*)(Class, SEL, NSData *, NSJSONReadingOptions, NSError **))sOrigJSONObjectWithData;
            id parsed = origJSON
                ? origJSON([NSJSONSerialization class], @selector(JSONObjectWithData:options:error:), data, NSJSONReadingMutableContainers, nil)
                : [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
            if (![parsed isKindOfClass:[NSMutableDictionary class]]) return data;
            NSMutableDictionary *root = (NSMutableDictionary *)parsed;
            if (isValMap && [root[@"valueMap"] isKindOfClass:[NSMutableDictionary class]]) {
                PatchValueMapDictInPlace(root[@"valueMap"], cfg);
            } else if (isGameCfg && [root[@"gameConfig"] isKindOfClass:[NSMutableDictionary class]]) {
                NSMutableDictionary *gc = root[@"gameConfig"];
                if ([gc[@"Offline Mode - Settings"] isKindOfClass:[NSMutableArray class]]) {
                    PatchOfflineSettingsArrayInPlace(gc[@"Offline Mode - Settings"], cfg);
                }
                for (NSString *bk in @[@"Offline Mode - Bots", @"Off. Solo Levelling - Bots", @"Off. Solo Lev. Easy - Bots"]) {
                    if ([gc[bk] isKindOfClass:[NSMutableArray class]]) {
                        PatchOfflineBotsArrayInPlace(gc[bk], cfg);
                    }
                }
                if ([gc[@"Default Settings - FTUE"] isKindOfClass:[NSMutableArray class]]) {
                    PatchFTUEArrayInPlace(gc[@"Default Settings - FTUE"]);
                }
            }
            NSData *outData = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
            return outData ?: data;
        } else {
            NSPropertyListFormat fmt = NSPropertyListXMLFormat_v1_0;
            id parsed = [NSPropertyListSerialization propertyListWithData:data
                                                                  options:NSPropertyListMutableContainersAndLeaves
                                                                   format:&fmt
                                                                    error:nil];
            if (![parsed isKindOfClass:[NSMutableArray class]]) return data;
            NSMutableArray *arr = (NSMutableArray *)parsed;
            if (isOffSet) PatchOfflineSettingsArrayInPlace(arr, cfg);
            else if (isOffBots) PatchOfflineBotsArrayInPlace(arr, cfg);
            else if (isFtue) PatchFTUEArrayInPlace(arr);
            NSData *outData = [NSPropertyListSerialization dataWithPropertyList:arr format:fmt options:0 error:nil];
            return outData ?: data;
        }
    } @catch (...) {
        return data;
    }
}

static __thread BOOL tInDataFileHook = NO;

static id HookedDataWithContentsOfFile(Class self, SEL _cmd, NSString *path) {
    id result = ((id (*)(Class, SEL, NSString *))sOrigDataWithContentsOfFile)(self, _cmd, path);
    if (tInDataFileHook || !result) return result;
    tInDataFileHook = YES;
    id patched = AgarMaybePatchConfigDataForPath(result, path);
    tInDataFileHook = NO;
    return patched;
}

static id HookedDataWithContentsOfFileOpts(Class self, SEL _cmd, NSString *path, NSDataReadingOptions opts, NSError **err) {
    id result = ((id (*)(Class, SEL, NSString *, NSDataReadingOptions, NSError **))sOrigDataWithContentsOfFileOpts)(self, _cmd, path, opts, err);
    if (tInDataFileHook || !result) return result;
    tInDataFileHook = YES;
    id patched = AgarMaybePatchConfigDataForPath(result, path);
    tInDataFileHook = NO;
    return patched;
}

static __thread BOOL tInBundlePathHook = NO;

static NSString *AgarRewriteBundledConfigPlistPath(NSString *origPath, NSString *resName) {
    if (!origPath.length || !resName.length) return origPath;
    BOOL isGc = [resName isEqualToString:@"GameConfiguration"];
    BOOL isVm = [resName isEqualToString:@"ValueMap"];
    if (!isGc && !isVm) return origPath;

    @try {
        NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
        NSString *cacheDir = caches.firstObject ?: NSTemporaryDirectory();
        NSString *outPath = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"AgarParity_%@.plist", resName]];

        NSData *srcData = [NSData dataWithContentsOfFile:origPath];
        if (!srcData.length) return origPath;

        NSPropertyListFormat fmt = NSPropertyListBinaryFormat_v1_0;
        id parsed = [NSPropertyListSerialization propertyListWithData:srcData
                                                              options:NSPropertyListMutableContainersAndLeaves
                                                               format:&fmt
                                                                error:nil];
        if (![parsed isKindOfClass:[NSMutableDictionary class]]) return origPath;

        NSMutableDictionary *root = (NSMutableDictionary *)parsed;
        AgarParityConfig *cfg = AgarParityConfig.shared;
        if (isVm && [root[@"valueMap"] isKindOfClass:[NSMutableDictionary class]]) {
            PatchValueMapDictInPlace(root[@"valueMap"], cfg);
        } else if (isGc && [root[@"gameConfig"] isKindOfClass:[NSMutableDictionary class]]) {
            NSMutableDictionary *gc = root[@"gameConfig"];
            if ([gc[@"Offline Mode - Settings"] isKindOfClass:[NSMutableArray class]]) {
                PatchOfflineSettingsArrayInPlace(gc[@"Offline Mode - Settings"], cfg);
            }
            for (NSString *bk in @[@"Offline Mode - Bots", @"Off. Solo Levelling - Bots", @"Off. Solo Lev. Easy - Bots"]) {
                if ([gc[bk] isKindOfClass:[NSMutableArray class]]) {
                    PatchOfflineBotsArrayInPlace(gc[bk], cfg);
                }
            }
            if ([gc[@"Default Settings - FTUE"] isKindOfClass:[NSMutableArray class]]) {
                PatchFTUEArrayInPlace(gc[@"Default Settings - FTUE"]);
            }
        }

        NSData *outData = [NSPropertyListSerialization dataWithPropertyList:root
                                                                    format:NSPropertyListBinaryFormat_v1_0
                                                                   options:0
                                                                     error:nil];
        if (outData.length && [outData writeToFile:outPath atomically:YES]) {
            return outPath;
        }
    } @catch (...) {
        return origPath;
    }
    return origPath;
}

static NSString *HookedBundlePathForResource(id self, SEL _cmd, NSString *name, NSString *ext) {
    NSString *orig = ((NSString * (*)(id, SEL, NSString *, NSString *))sOrigBundlePathForRes)(self, _cmd, name, ext);
    if (tInBundlePathHook || !orig || ![ext isEqualToString:@"plist"]) return orig;
    if (![name isEqualToString:@"GameConfiguration"] && ![name isEqualToString:@"ValueMap"]) return orig;
    tInBundlePathHook = YES;
    NSString *rewritten = AgarRewriteBundledConfigPlistPath(orig, name);
    tInBundlePathHook = NO;
    return rewritten;
}

static NSString *HookedBundlePathForResourceInDir(id self, SEL _cmd, NSString *name, NSString *ext, NSString *subpath) {
    NSString *orig = ((NSString * (*)(id, SEL, NSString *, NSString *, NSString *))sOrigBundlePathForResDir)(self, _cmd, name, ext, subpath);
    if (tInBundlePathHook || !orig || ![ext isEqualToString:@"plist"]) return orig;
    if (![name isEqualToString:@"GameConfiguration"] && ![name isEqualToString:@"ValueMap"]) return orig;
    tInBundlePathHook = YES;
    NSString *rewritten = AgarRewriteBundledConfigPlistPath(orig, name);
    tInBundlePathHook = NO;
    return rewritten;
}

static void AgarWriteLiveConfigPlistsToSearchDirs(void) {
    @try {
        NSBundle *mainB = [NSBundle mainBundle];
        NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
        NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSMutableArray<NSString *> *dirs = [NSMutableArray array];
        if (caches.firstObject) [dirs addObject:caches.firstObject];
        if (docs.firstObject) [dirs addObject:docs.firstObject];
        for (NSString *resName in @[@"GameConfiguration", @"ValueMap"]) {
            NSString *origPath = ((NSString * (*)(id, SEL, NSString *, NSString *))sOrigBundlePathForRes)(
                mainB, @selector(pathForResource:ofType:), resName, @"plist");
            if (!origPath.length) continue;
            NSString *cached = AgarRewriteBundledConfigPlistPath(origPath, resName);
            NSData *data = cached.length ? [NSData dataWithContentsOfFile:cached] : nil;
            if (!data.length) continue;
            NSString *fname = [NSString stringWithFormat:@"%@.plist", resName];
            for (NSString *dir in dirs) {
                [data writeToFile:[dir stringByAppendingPathComponent:fname] atomically:YES];
            }
        }
    } @catch (...) {
    }
}

static id HookedJSONObjectWithData(Class self, SEL _cmd, NSData *data, NSJSONReadingOptions opt, NSError **error) {
    id result = ((id (*)(Class, SEL, NSData *, NSJSONReadingOptions, NSError **))sOrigJSONObjectWithData)(self, _cmd, data, opt, error);
    if (![result isKindOfClass:[NSDictionary class]]) return result;

    NSDictionary *dict = (NSDictionary *)result;
    BOOL hasValueMap = [dict[@"valueMap"] isKindOfClass:[NSDictionary class]];
    BOOL hasGameConfig = [dict[@"gameConfig"] isKindOfClass:[NSDictionary class]];
    if (!hasValueMap && !hasGameConfig) return result;

    NSMutableDictionary *root = DeepMutableCopyIfNeeded(dict);
    AgarParityConfig *cfg = AgarParityConfig.shared;

    if ([root[@"valueMap"] isKindOfClass:[NSMutableDictionary class]]) {
        PatchValueMapDictInPlace(root[@"valueMap"], cfg);
    }
    if ([root[@"gameConfig"] isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *gc = root[@"gameConfig"];
        if ([gc[@"Offline Mode - Settings"] isKindOfClass:[NSMutableArray class]]) {
            PatchOfflineSettingsArrayInPlace(gc[@"Offline Mode - Settings"], cfg);
        }
        if ([gc[@"Offline Mode - Bots"] isKindOfClass:[NSMutableArray class]]) {
            PatchOfflineBotsArrayInPlace(gc[@"Offline Mode - Bots"], cfg);
        }
        if ([gc[@"Default Settings - FTUE"] isKindOfClass:[NSMutableArray class]]) {
            PatchFTUEArrayInPlace(gc[@"Default Settings - FTUE"]);
        }
    }
    return root;
}

static float HookedCalculateZoom(id self, SEL _cmd, float totalRadius, int cellAmount) {
    sActiveArenaView = self;
    float baseZoom = ((float (*)(id, SEL, float, int))sOrigCalculateZoom)(self, _cmd, totalRadius, cellAmount);
    float mult = (float)AgarParityConfig.shared.zoomMultiplier;
    if (mult < 0.25f) mult = 0.25f;
    if (mult > 3.0f) mult = 3.0f;
    return baseZoom * mult;
}

static float AgarRandomSfxPitch(void) {
    return 0.94f + ((float)arc4random_uniform(120) / 1000.0f);
}

static void HookedPlaySoundsOnCellAbsorption(id self, SEL _cmd, id victimCell, id victimId, id killerId) {
    if (victimCell && self) {
        int cellType = 0;
        BOOL victimIsVirus = NO;
        SEL ctSel = NSSelectorFromString(@"cellType");
        SEL ivSel = NSSelectorFromString(@"isVirus");
        if ([victimCell respondsToSelector:ctSel]) {
            cellType = ((int (*)(id, SEL))objc_msgSend)(victimCell, ctSel);
        }
        if ([victimCell respondsToSelector:ivSel]) {
            victimIsVirus = ((BOOL (*)(id, SEL))objc_msgSend)(victimCell, ivSel);
        } else {
            victimIsVirus = (cellType == 1 || cellType == 3 || cellType == 4);
        }

        Ivar idsIvar = class_getInstanceVariable([self class], "_myCellIds");
        id myIds = idsIvar ? object_getIvar(self, idsIvar) : nil;
        BOOL hasMyIds = [myIds isKindOfClass:[NSArray class]];
        NSUInteger myCount = hasMyIds ? [(NSArray *)myIds count] : 0;
        BOOL killerMine = (hasMyIds && killerId && [(NSArray *)myIds containsObject:killerId]);
        BOOL victimMine = (hasMyIds && victimId && [(NSArray *)myIds containsObject:victimId]);

        if (killerId && [killerId isKindOfClass:[NSNumber class]]) {
            AgarTriggerLvl3MorphForId([killerId unsignedIntValue]);
        }
        if (victimMine && killerMine) {
            AgarPlaySoundFile("AGAR.IO_sfx_INGAME_eatOwnCell.mp3", 0.90f, AgarRandomSfxPitch());
            return;
        }
        if (victimIsVirus && killerMine) {
            if (myCount < 16) {
                CFTimeInterval now = CACurrentMediaTime();
                if (now - sLastVirusPopSfxTime > 0.15) {
                    sLastVirusPopSfxTime = now;
                    AgarPlaySoundFile("AGAR.IO_sfx_INGAME_splitBecauseVirus.mp3", 1.0f, AgarRandomSfxPitch());
                }
            }
            return;
        }
        if (killerMine && !victimIsVirus && cellType == 0) {
            AgarPlaySoundFile("AGAR.IO_sfx_INGAME_eatCell.mp3", 0.90f, AgarRandomSfxPitch());
            return;
        }
        if (victimMine && !killerMine && cellType == 0) {
            if (myCount > 1) {
                AgarPlaySoundFile("AGAR.IO_sfx_INGAME_eatCell.mp3", 0.85f, AgarRandomSfxPitch());
            }
            return;
        }
        if (cellType != 0) {
            // Pellets and ejected mass do not emit virus/eatCell chimes in Agar.io
            return;
        }
    }
    if (sOrigPlaySoundsOnAbsorption) {
        ((void (*)(id, SEL, id, id, id))sOrigPlaySoundsOnAbsorption)(self, _cmd, victimCell, victimId, killerId);
    }
}

static void HookedOnInputAxisChanged(id self, SEL _cmd, CGPoint axis, BOOL stopped) {
    sActiveArenaView = self;
    double mag = hypot(axis.x, axis.y);
    BOOL centered = (stopped || mag < 0.22);
    if (!centered && mag > 1e-4) {
        sLastOutwardAimX = (float)(axis.x / mag);
        sLastOutwardAimY = (float)(axis.y / mag);
        sHasOutwardAim = YES;
        if (mag >= 0.25) {
            sPauseNoCenterFeedActive = NO;
        }
    }
    CGPoint forwardedAxis = centered ? CGPointZero : axis;
    ((void (*)(id, SEL, CGPoint, BOOL))sOrigOnInputAxisChanged)(self, _cmd, forwardedAxis, centered);

    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        float dx = (!centered && mag > 1e-4) ? (float)(axis.x / mag) : 0.0f;
        float dy = (!centered && mag > 1e-4) ? (float)(axis.y / mag) : 0.0f;
        float speed = centered ? 0.0f : (float)fmin(1.0, mag);
        [client sendInputX:dx y:dy speed:speed stop:centered];
    }
}

static void HookedControlsEnableBurstMode(id self, SEL _cmd, BOOL enable) {
    sActiveControlsWidget = self;
    BOOL finalEnable = enable || AgarParityConfig.shared.burstModeActive;
    if (sOrigControlsEnableBurst) {
        ((void (*)(id, SEL, BOOL))sOrigControlsEnableBurst)(self, _cmd, finalEnable);
    }
}

static void AgarClearShootCooldowns(id controlsWidget) {
    if (!controlsWidget) return;
    Class cls = [controlsWidget class];
    Ivar fIvar = class_getInstanceVariable(cls, "_cooldownForShootButton");
    if (fIvar) {
        *((float *)((uint8_t *)(__bridge void *)controlsWidget + ivar_getOffset(fIvar))) = 0.0f;
    }
    Ivar cdIvar = class_getInstanceVariable(cls, "_shootCooldown");
    if (cdIvar) {
        // Cooldown layout: +0 uint8_t _value, +4 int32_t _cooldown (ms), +8 int64_t start (ns)
        uint8_t *base = (uint8_t *)(__bridge void *)controlsWidget + ivar_getOffset(cdIvar);
        *((uint8_t *)(base + 0)) = 0;
        *((uint32_t *)(base + 4)) = 0;
        *((int64_t *)(base + 8)) = 0;
    }
}

static void HookedControlsSetupControls(id self, SEL _cmd) {
    sActiveControlsWidget = self;
    if (sOrigControlsSetupControls) {
        ((void (*)(id, SEL))sOrigControlsSetupControls)(self, _cmd);
    }
    if (AgarParityConfig.shared.burstModeActive) {
        SEL burstSel = NSSelectorFromString(@"enableBurstMode:");
        if ([self respondsToSelector:burstSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, burstSel, YES);
        }
    }
    AgarClearShootCooldowns(self);
}

static void AgarFireMacroEjectOnce(id stateMachine) {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    NSInteger pulses = MAX(1, MIN(cfg.macroBurstCount, 3));
    id cw = sActiveControlsWidget;
    id arenaState = nil;
    if (stateMachine) {
        SEL topSel = NSSelectorFromString(@"currentStateInstance");
        if ([stateMachine respondsToSelector:topSel]) {
            arenaState = ((id (*)(id, SEL))objc_msgSend)(stateMachine, topSel);
        }
    }
    SEL onShootSel = NSSelectorFromString(@"onShoot");
    BOOL hasArenaOnShoot = (arenaState && [arenaState respondsToSelector:onShootSel]);

    if (hasArenaOnShoot) {
        for (NSInteger i = 0; i < pulses; i++) {
            ((void (*)(id, SEL))objc_msgSend)(arenaState, onShootSel);
        }
    } else if (cw && sOrigControlsShootMass) {
        for (NSInteger i = 0; i < pulses; i++) {
            AgarClearShootCooldowns(cw);
            ((void (*)(id, SEL))sOrigControlsShootMass)(cw, NSSelectorFromString(@"shootMass"));
        }
    }

    // Play shoot SFX strictly through AgarAudioEngine's 0.180s natural limiter (only when alive with ejectable cells)
    if (sActiveArenaView) {
        Ivar idsIvar = class_getInstanceVariable([sActiveArenaView class], "_myCellIds");
        id myIds = idsIvar ? object_getIvar(sActiveArenaView, idsIvar) : nil;
        if ([myIds isKindOfClass:[NSArray class]] && [(NSArray *)myIds count] > 0) {
            AgarPlaySoundFile("AGAR.IO_sfx_INGAME_shoot.mp3", 0.85f, 1.0f);
        }
    }

    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        [client sendEjectTimes:(uint8_t)MIN(pulses, 100)];
    }
}

static void HookedControlsMaybeShootMass(id self, SEL _cmd) {
    sActiveControlsWidget = self;
    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (!cfg.macroEnabled || !sOrigControlsShootMass) {
        if (sOrigControlsMaybeShootMass) ((void (*)(id, SEL))sOrigControlsMaybeShootMass)(self, _cmd);
        return;
    }
    static CFTimeInterval sLastMacroFire = 0.0;
    CFTimeInterval now = CACurrentMediaTime();
    double intervalSec = MAX(12, MIN(cfg.macroIntervalMs, 250)) / 1000.0;
    if (now - sLastMacroFire < intervalSec) return;
    sLastMacroFire = now;

    AgarClearShootCooldowns(self);
    ((void (*)(id, SEL))sOrigControlsShootMass)(self, NSSelectorFromString(@"shootMass"));
    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        [client sendEjectTimes:1];
    }
}

static void HookedControlsShootMass(id self, SEL _cmd) {
    sActiveControlsWidget = self;
    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (cfg.macroEnabled) AgarClearShootCooldowns(self);
    ((void (*)(id, SEL))sOrigControlsShootMass)(self, _cmd);

    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        [client sendEjectTimes:1];
    }
}

static void HookedControlsSplitPlayer(id self, SEL _cmd) {
    sActiveControlsWidget = self;
    NSUInteger prevCount = 0;
    if (sActiveArenaView) {
        Ivar idsIvar = class_getInstanceVariable([sActiveArenaView class], "_myCellIds");
        id myIds = idsIvar ? object_getIvar(sActiveArenaView, idsIvar) : nil;
        if ([myIds isKindOfClass:[NSArray class]]) prevCount = [(NSArray *)myIds count];
    }
    ((void (*)(id, SEL))sOrigControlsSplitPlayer)(self, _cmd);
    if (prevCount > 0 && prevCount < 16) {
        CFTimeInterval now = CACurrentMediaTime();
        double lastPlayed = AgarLastTimeSoundPlayed("AGAR.IO_sfx_INGAME_split.mp3");
        if ((now - lastPlayed) > 0.06) {
            AgarPlaySoundFile("AGAR.IO_sfx_INGAME_split.mp3", 0.90f, AgarRandomSfxPitch());
        }
    }
    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        [client sendSplit];
    }
}

struct AgarOfflineSharedPtr {
    uint8_t *ptr;
    void *ctrl;
};

static uint8_t *AgarAcquireOfflineMgr(void) {
    // [app + 0x48] is OfflineModeWrapper*; [wrapper + 0x0] directly holds OfflineModeManagerPImpl*.
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    auto getSingleton = (void *(*)(void))(uintptr_t)(0x100004620ULL + slide);
    void *app = getSingleton();
    if (!app) return nullptr;
    void *wrapper = *(void **)((uint8_t *)app + 0x48);
    if (!wrapper || (uintptr_t)wrapper < 0x100000000ULL) return nullptr;
    uint8_t *mgr = *(uint8_t **)wrapper;
    if (!mgr || (uintptr_t)mgr < 0x100000000ULL) return nullptr;
    if (*(uint8_t *)(mgr + 0x282) != 0) return nullptr;
    uint32_t mapSz = *(uint32_t *)(mgr + 0x13c);
    if (mapSz < 500 || mapSz > 100000) return nullptr;
    if (!*(void **)(mgr + 0x370)) return nullptr;
    return mgr;
}

static uint64_t sLiveWorldEpoch = 0;
static std::unordered_set<uint32_t> sSpawnFixedOwners;
static std::unordered_map<uint32_t, CFTimeInterval> sBotLastSplitTime;
static std::unordered_map<uint32_t, CFTimeInterval> sBotLastShootTime;

static void AgarSyncAndDriveOfflineWorld(void) {
    if (!AgarParityConfig.shared.blockRealServers) return;
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    auto mtxLock = (void (*)(void *))(uintptr_t)(0x10214ffa0ULL + slide);
    auto mtxUnlock = (void (*)(void *))(uintptr_t)(0x10214ffacULL + slide);
    auto clampPos = (void (*)(void *, float *, float))(uintptr_t)(0x10004c888ULL + slide);
    auto qtUpdate = (void (*)(void *, void *, float *))(uintptr_t)(0x10004c8f0ULL + slide);

    uint8_t *mgr = AgarAcquireOfflineMgr();
    if (!AgarIsSafePtr(mgr)) return;

    void *mtx = (void *)(mgr + 0x458);
    mtxLock(mtx);
    @try {
        if (sLiveWorldEpoch != sOfflineMatchEpoch) {
            sLiveWorldEpoch = sOfflineMatchEpoch;
            sSpawnFixedOwners.clear();
            sBotLastSplitTime.clear();
            sBotLastShootTime.clear();
            sOwnerSkinMap.clear();
            sCellIdSkinMap.clear();
            sPlayerCellIds.clear();
            sOrigBotNameToCustom.clear();
            sLbNameToPartySlot.clear();
            sPrevVirusPositions.clear();
            sLivePartyTrackPoints.clear();
            sLivePlayerTrackAlive = NO;
            sPrevPlayerAliveCount = 0;
            sPrevPlayerMaxR = 0.0f;
            sPeakMatchScore = 0;
            sPeakScoreEpoch = sOfflineMatchEpoch;
            sPlayerOwnerId = 0;
        }

        // Enable native Arena Token budget in OfflineModeManager
        if (*(float *)(mgr + 0x1b4) < 6.4e-7f) {
            *(float *)(mgr + 0x1b4) = 6.4e-7f;
        }
        if (*(uint32_t *)(mgr + 0x1c8) < 24U) {
            *(uint32_t *)(mgr + 0x1c8) = 24U;
        }

        AgarParityConfig *cfg = AgarParityConfig.shared;
        float desiredBotR = (float)fmin(1000.0, fmax(31.6227766, cfg.botStartRadius));
        double massFactor = *(double *)(mgr + 0x150);
        if (massFactor <= 0.0 || isnan(massFactor)) massFactor = 0.01;
        uint32_t mapSize = *(uint32_t *)(mgr + 0x13c);
        if (mapSize < 1000) mapSize = 14142;
        uint32_t playerOwnerId = *(uint32_t *)(mgr + 0x24);
        if (playerOwnerId != 0) sPlayerOwnerId = playerOwnerId;

        // 1. Live-sync BotsConfig std::map RB-tree nodes at [mgr + 0x518]
        uint8_t *botsCfg = *(uint8_t **)(mgr + 0x518);
        if (AgarIsSafePtr(botsCfg)) {
            uint8_t *endNode = botsCfg + 0x10;
            uint8_t *node = *(uint8_t **)(botsCfg + 0x08);
            int guard = 0;
            while (AgarIsSafePtr(node) && node != endNode && guard++ < 64) {
                float r = desiredBotR;
                if (cfg.randomizeBotStartMass) {
                    double upperMass = fmax(2500.0, fmin(10000.0, cfg.botStartMass));
                    uint32_t k = (uint32_t)(uintptr_t)node;
                    uint32_t h = (uint32_t)((sLiveWorldEpoch * 1315423911ULL) ^ (k * 2654435761U));
                    double u = (double)(h % 10000) / 10000.0;
                    r = (float)(sqrt(40.0 + u * (upperMass - 40.0)) * 10.0);
                }
                *(float *)(node + 0x2c) = r;
                uint8_t *right = *(uint8_t **)(node + 0x08);
                if (AgarIsSafePtr(right)) {
                    node = right;
                    uint8_t *l = *(uint8_t **)node;
                    while (AgarIsSafePtr(l) && guard++ < 128) { node = l; l = *(uint8_t **)node; }
                } else {
                    uint8_t *p = *(uint8_t **)(node + 0x10);
                    while (AgarIsSafePtr(p) && *(uint8_t **)p != node && guard++ < 128) { node = p; p = *(uint8_t **)(p + 0x10); }
                    node = p;
                }
            }
        }

        // 2. Gather snapshot of cells from std::map at [mgr + 0x370] (sentinel = mgr + 0x378)
        struct CellRef {
            uint8_t *cell;
            AgarOfflineSharedPtr *sp;
            uint8_t *record;
            uint32_t owner;
            int32_t type;
            float r, x, y;
        };
        std::vector<CellRef> allCells;
        std::vector<CellRef> viruses;
        std::vector<CellRef> pellets;
        struct OwnerSummary {
            uint32_t owner = 0;
            uint8_t *record = nullptr;
            float maxR = 0.0f;
            float cx = 0.0f, cy = 0.0f;
            float totalArea = 0.0f;
            int count = 0;
            std::vector<size_t> cellIndices;
        };
        std::unordered_map<uint32_t, OwnerSummary> ownerMap;

        uint8_t *mapSentinel = mgr + 0x378;
        uint8_t *mapNode = *(uint8_t **)(mgr + 0x370);
        int nodeGuard = 0;
        while (AgarIsSafePtr(mapNode) && mapNode != mapSentinel && nodeGuard++ < 256) {
            uint32_t ownerId = *(uint32_t *)(mapNode + 0x20);
            uint8_t *rec = mapNode + 0x28;
            AgarOfflineSharedPtr *vecBegin = *(AgarOfflineSharedPtr **)(rec + 0x00);
            AgarOfflineSharedPtr *vecEnd = *(AgarOfflineSharedPtr **)(rec + 0x08);

            if (AgarIsSafePtr(vecBegin) && AgarIsSafePtr(vecEnd) && vecEnd > vecBegin && (uintptr_t)(vecEnd - vecBegin) <= 64) {
                OwnerSummary &os = ownerMap[ownerId];
                os.owner = ownerId;
                os.record = rec;

                for (AgarOfflineSharedPtr *sp = vecBegin; sp < vecEnd; ++sp) {
                    uint8_t *c = sp->ptr;
                    if (!AgarIsSafePtr(c)) continue;
                    int32_t ctype = *(int32_t *)(c + 0x00);
                    float r = *(float *)(c + 0x0c);
                    float x = *(float *)(c + 0x10);
                    float y = *(float *)(c + 0x14);
                    if (isnan(r) || isnan(x) || isnan(y) || r <= 0.0f) continue;
                    CellRef cr{c, sp, rec, ownerId, ctype, r, x, y};
                    size_t idx = allCells.size();
                    allCells.push_back(cr);

                    if (ctype == 1 || ctype == 3 || ctype == 4) {
                        viruses.push_back(cr);
                    } else if (ctype == 0 && ownerId != 0) {
                        os.count++;
                        float area = r * r;
                        os.totalArea += area;
                        os.cx += x * area;
                        os.cy += y * area;
                        if (r > os.maxR) os.maxR = r;
                        os.cellIndices.push_back(idx);
                    } else {
                        pellets.push_back(cr);
                    }
                }
                if (os.totalArea > 0.0f) {
                    os.cx /= os.totalArea;
                    os.cy /= os.totalArea;
                }
            }

            uint8_t *right = *(uint8_t **)(mapNode + 0x08);
            if (AgarIsSafePtr(right)) {
                mapNode = right;
                uint8_t *l = *(uint8_t **)mapNode;
                while (AgarIsSafePtr(l) && nodeGuard++ < 512) { mapNode = l; l = *(uint8_t **)mapNode; }
            } else {
                uint8_t *p = *(uint8_t **)(mapNode + 0x10);
                while (AgarIsSafePtr(p) && *(uint8_t **)p != mapNode && nodeGuard++ < 512) { mapNode = p; p = *(uint8_t **)(p + 0x10); }
                mapNode = p;
            }
        }

        // 3. Enforce deterministic bot start mass on fresh first-tick bot spawns (when !randomizeBotStartMass)
        for (auto &kv : ownerMap) {
            OwnerSummary &os = kv.second;
            if (os.owner == 0 || os.owner == playerOwnerId) continue;
            if (sSpawnFixedOwners.find(os.owner) == sSpawnFixedOwners.end()) {
                sSpawnFixedOwners.insert(os.owner);
                if (os.count == 1 && !os.cellIndices.empty()) {
                    uint8_t *c = allCells[os.cellIndices[0]].cell;
                    float targetR = desiredBotR;
                    if (cfg.randomizeBotStartMass) {
                        double upperMass = fmax(2500.0, fmin(10000.0, cfg.botStartMass));
                        targetR = (float)(sqrt(40.0 + ((double)arc4random_uniform(10000) / 10000.0) * (upperMass - 40.0)) * 10.0);
                    }
                    if (fabsf(*(float *)(c + 0x0c) - targetR) > 1.0f) {
                        *(float *)(c + 0x0c) = targetR;
                        *(uint32_t *)(c + 0x70) = (uint32_t)(targetR * targetR * massFactor);
                        *(uint8_t *)(c + 0x40) = 1;
                        allCells[os.cellIndices[0]].r = targetR;
                        os.maxR = targetR;
                    }
                }
            }
        }

        // 4. Worker thread sub_10004bef8 exclusively handles cell separation & QuadTree updates.
        // Avoid cross-thread position writes / qtUpdate from the main thread to prevent bouncing and QuadTree desyncs.
        (void)clampPos;
        (void)qtUpdate;

        // 5. Pro-tier Bot AI + Arena Tokens + Party Mate / Virus-Pop Audio / Peak Score sync
        CFTimeInterval wallNow = CACurrentMediaTime();
        AgarTickTrackedLvl3Skins();
        auto playerIt = ownerMap.find(playerOwnerId);
        const OwnerSummary *playerOwner = (playerIt != ownerMap.end()) ? &playerIt->second : nullptr;

        int liveArenaTokens = 0;
        for (const CellRef &cr : allCells) {
            if (cr.type == 5 || cr.type == 7) liveArenaTokens++;
        }
        BOOL needSpawnToken = (!allCells.empty() && liveArenaTokens < 24);
        int pendingTokenBudget = needSpawnToken ? MIN(3, 24 - liveArenaTokens) : 0;

        if (playerOwner && playerOwner->count > 0) {
            sLivePlayerTrackX = playerOwner->cx;
            sLivePlayerTrackY = playerOwner->cy;
            sLivePlayerTrackAlive = YES;
            int32_t liveScore = (int32_t)(playerOwner->totalArea * massFactor);
            if (liveScore > sPeakMatchScore) sPeakMatchScore = liveScore;

            // Detect virus eaten by player when < 16 cells (checking both new split pieces AND previous frame centroid)
            if (sPrevPlayerAliveCount > 0 && sPrevPlayerAliveCount < 16 && !sPrevVirusPositions.empty()) {
                for (const auto &pv : sPrevVirusPositions) {
                    BOOL stillHere = NO;
                    for (const CellRef &cv : viruses) {
                        float dvx = cv.x - pv.first, dvy = cv.y - pv.second;
                        if (dvx * dvx + dvy * dvy < 45.0f * 45.0f) {
                            stillHere = YES;
                            break;
                        }
                    }
                    if (!stillHere && (wallNow - sLastVirusPopSfxTime) > 0.15 && playerOwner->count > sPrevPlayerAliveCount) {
                        BOOL hitByPlayer = NO;
                        float pdx = sPrevPlayerCX - pv.first, pdy = sPrevPlayerCY - pv.second;
                        float prevTouchR = sPrevPlayerMaxR + 120.0f;
                        if (pdx * pdx + pdy * pdy <= prevTouchR * prevTouchR) {
                            hitByPlayer = YES;
                        } else {
                            for (size_t idx : playerOwner->cellIndices) {
                                const CellRef &pc = allCells[idx];
                                float dx = pc.x - pv.first, dy = pc.y - pv.second;
                                float touchR = pc.r + 120.0f;
                                if (dx * dx + dy * dy <= touchR * touchR) {
                                    hitByPlayer = YES;
                                    break;
                                }
                            }
                        }
                        if (hitByPlayer) {
                            sLastVirusPopSfxTime = wallNow;
                            AgarPlaySoundFile("AGAR.IO_sfx_INGAME_splitBecauseVirus.mp3", 1.0f, AgarRandomSfxPitch());
                            break;
                        }
                    }
                }
            }
            sPrevPlayerAliveCount = playerOwner->count;
            sPrevPlayerCX = playerOwner->cx;
            sPrevPlayerCY = playerOwner->cy;
            sPrevPlayerMaxR = playerOwner->maxR;
        } else {
            sLivePlayerTrackAlive = NO;
            sPrevPlayerAliveCount = 0;
            sPrevPlayerMaxR = 0.0f;
        }
        sPrevVirusPositions.clear();
        sPrevVirusPositions.reserve(viruses.size());
        for (const CellRef &cv : viruses) {
            sPrevVirusPositions.emplace_back(cv.x, cv.y);
        }

        sLivePartyTrackPoints.clear();
        if (cfg.offlinePartyActive && cfg.partyBotNames.count > 0) {
            for (const auto &pkv : sPartyOwnerToSlot) {
                auto oit = ownerMap.find(pkv.first);
                if (oit != ownerMap.end() && oit->second.count > 0 && pkv.second < cfg.partyBotNames.count) {
                    NSString *pname = cfg.partyBotNames[pkv.second];
                    sLivePartyTrackPoints.push_back({pkv.first, oit->second.cx, oit->second.cy, std::string(pname.UTF8String ?: "Party")});
                }
            }
        }

        // 5a. Stopped aim routing: Pause->No arms inward center-feeding; centered joystick preserves outward aim
        if (playerOwner && playerOwner->record && playerOwner->count > 0) {
            uint8_t stopped = *(uint8_t *)(playerOwner->record + 0x50);
            if (stopped != 0) {
                if (sPauseNoCenterFeedActive && wallNow <= sPauseNoCenterFeedUntil && playerOwner->count >= 2) {
                    for (size_t idx : playerOwner->cellIndices) {
                        uint8_t *c = allCells[idx].cell;
                        float dx = playerOwner->cx - allCells[idx].x;
                        float dy = playerOwner->cy - allCells[idx].y;
                        float d = sqrtf(dx * dx + dy * dy);
                        if (d > 1.0f) {
                            *(float *)(c + 0x1c) = dx / d;
                            *(float *)(c + 0x20) = dy / d;
                        }
                    }
                } else {
                    float aimX = *(float *)(playerOwner->record + 0x54);
                    float aimY = *(float *)(playerOwner->record + 0x58);
                    float amag = sqrtf(aimX * aimX + aimY * aimY);
                    if (amag > 0.05f) {
                        aimX /= amag;
                        aimY /= amag;
                        sLastOutwardAimX = aimX;
                        sLastOutwardAimY = aimY;
                        sHasOutwardAim = YES;
                    } else if (sHasOutwardAim) {
                        aimX = sLastOutwardAimX;
                        aimY = sLastOutwardAimY;
                    } else {
                        aimX = 1.0f;
                        aimY = 0.0f;
                    }
                    for (size_t idx : playerOwner->cellIndices) {
                        uint8_t *c = allCells[idx].cell;
                        *(float *)(c + 0x1c) = aimX;
                        *(float *)(c + 0x20) = aimY;
                    }
                }
            }
        }

        for (auto &kv : ownerMap) {
            OwnerSummary &bot = kv.second;
            if (bot.owner == 0 || bot.owner == playerOwnerId || bot.count == 0) continue;

            BOOL isPartyMate = (cfg.offlinePartyActive && sPartyOwnerToSlot.find(bot.owner) != sPartyOwnerToSlot.end());
            float fx = 0.0f, fy = 0.0f;
            float bestTargetDist = 1e9f;
            float bestTargetX = bot.cx, bestTargetY = bot.cy;
            float bestTargetR = 0.0f;
            BOOL wantSplit = NO;
            BOOL wantShoot = NO;
            float shootDirX = 0.0f, shootDirY = 0.0f;
            float splitDirX = 0.0f, splitDirY = 0.0f;
            float maxThreatScore = 0.0f;

            // Threat evasion & prey hunting
            for (const CellRef &other : allCells) {
                if (other.owner == bot.owner || other.type != 0 || other.owner == 0) continue;
                BOOL otherIsPartyMate = (other.owner == playerOwnerId) ||
                    (cfg.offlinePartyActive && sPartyOwnerToSlot.find(other.owner) != sPartyOwnerToSlot.end());
                if (isPartyMate && otherIsPartyMate) continue; // Party teammates cooperate instead of cannibalizing

                float dx = other.x - bot.cx;
                float dy = other.y - bot.cy;
                float dist = sqrtf(dx * dx + dy * dy);
                if (dist < 1.0f || dist > 2600.0f) continue;

                // Danger from larger predators (including split-kill range!)
                if (other.r > bot.maxR * 1.12f) {
                    float dangerRange = (other.r > bot.maxR * 2.15f) ? (other.r * 4.4f + 220.0f) : (other.r * 2.2f + 160.0f);
                    if (dist < dangerRange) {
                        float w = (dangerRange - dist) / dangerRange;
                        float rep = w * w * 4.5f;
                        fx -= (dx / dist) * rep;
                        fy -= (dy / dist) * rep;
                        if (rep > maxThreatScore) maxThreatScore = rep;
                    }
                    // Opportunistic virus shot at nearby big predator
                    if (bot.totalArea > 320.0f * 100.0f && (wallNow - sBotLastShootTime[bot.owner]) > 0.22) {
                        for (const CellRef &v : viruses) {
                            float vdx = v.x - bot.cx;
                            float vdy = v.y - bot.cy;
                            float vdist = sqrtf(vdx * vdx + vdy * vdy);
                            float vedx = other.x - v.x;
                            float vedy = other.y - v.y;
                            float vedist = sqrtf(vedx * vedx + vedy * vedy);
                            if (vdist < 420.0f && vedist < 340.0f && (vdx * vedx + vdy * vedy) > 0.0f) {
                                wantShoot = YES;
                                shootDirX = vdx / fmaxf(1.0f, vdist);
                                shootDirY = vdy / fmaxf(1.0f, vdist);
                            }
                        }
                    }
                } else if (other.r < bot.maxR * 0.78f && dist < 1800.0f) {
                    // Chase edible prey (prioritize largest safe cell)
                    float score = (other.r * other.r) / fmaxf(60.0f, dist);
                    if (score > (bestTargetR * bestTargetR) / fmaxf(60.0f, bestTargetDist)) {
                        bestTargetDist = dist;
                        bestTargetX = other.x;
                        bestTargetY = other.y;
                        bestTargetR = other.r;
                    }
                    // Pro split-kill: sweet spot 2.2x..4.6x radius, within dash reach, safe from bigger predators
                    if (bot.count <= 6 &&
                        bot.maxR >= 56.0f &&
                        other.r > bot.maxR * 0.16f &&
                        other.r < bot.maxR * 0.45f &&
                        dist < bot.maxR * 4.1f + 110.0f &&
                        maxThreatScore < 1.2f &&
                        (wallNow - sBotLastSplitTime[bot.owner]) > 1.15) {
                        wantSplit = YES;
                        splitDirX = dx / dist;
                        splitDirY = dy / dist;
                    }
                }
            }

            // Virus avoidance when large and < 16 cells
            if (bot.count < 16) {
                for (const CellRef &v : viruses) {
                    if (bot.maxR > v.r * 1.10f) {
                        float dx = v.x - bot.cx;
                        float dy = v.y - bot.cy;
                        float dist = sqrtf(dx * dx + dy * dy);
                        float safeR = bot.maxR + v.r + 120.0f;
                        if (dist > 0.5f && dist < safeR) {
                            float rep = ((safeR - dist) / safeR) * 3.8f;
                            fx -= (dx / dist) * rep;
                            fy -= (dy / dist) * rep;
                        }
                    }
                }
            }

            // Wall / corner repulsion so bots don't pin themselves against map edges
            float margin = bot.maxR + 360.0f;
            if (bot.cx < margin) fx += ((margin - bot.cx) / margin) * 2.5f;
            if (bot.cx > (float)mapSize - margin) fx -= ((bot.cx - ((float)mapSize - margin)) / margin) * 2.5f;
            if (bot.cy < margin) fy += ((margin - bot.cy) / margin) * 2.5f;
            if (bot.cy > (float)mapSize - margin) fy -= ((bot.cy - ((float)mapSize - margin)) / margin) * 2.5f;

            // Party bot teammate feeding & proximity escort
            if (isPartyMate && playerOwner && playerOwner->count > 0 && !wantSplit && maxThreatScore < 1.5f) {
                float pdx = playerOwner->cx - bot.cx;
                float pdy = playerOwner->cy - bot.cy;
                float pdist = sqrtf(pdx * pdx + pdy * pdy);
                if (pdist > 280.0f && pdist < 2200.0f && bestTargetR == 0.0f) {
                    fx += (pdx / pdist) * 1.1f;
                    fy += (pdy / pdist) * 1.1f;
                } else if (pdist > 20.0f && pdist < 520.0f &&
                           bot.totalArea > playerOwner->totalArea * 1.6f &&
                           bot.maxR > 62.0f &&
                           (wallNow - sBotLastShootTime[bot.owner]) > 0.25) {
                    wantShoot = YES;
                    shootDirX = pdx / pdist;
                    shootDirY = pdy / pdist;
                }
            }

            // Add pursuit drive if threat isn't overwhelming
            if (bestTargetR > 0.0f && maxThreatScore < 1.8f) {
                float pdx = bestTargetX - bot.cx;
                float pdy = bestTargetY - bot.cy;
                float pdist = sqrtf(pdx * pdx + pdy * pdy);
                if (pdist > 1.0f) {
                    fx += (pdx / pdist) * 2.0f;
                    fy += (pdy / pdist) * 2.0f;
                }
            } else if (maxThreatScore < 0.4f && !pellets.empty()) {
                // Forage nearest pellet cluster
                float bestPD = 1e9f, px = bot.cx, py = bot.cy;
                for (size_t pi = 0; pi < pellets.size(); pi += (pellets.size() > 160 ? 3 : 1)) {
                    float dx = pellets[pi].x - bot.cx;
                    float dy = pellets[pi].y - bot.cy;
                    float d2 = dx * dx + dy * dy;
                    if (d2 < bestPD) { bestPD = d2; px = pellets[pi].x; py = pellets[pi].y; }
                }
                float pdist = sqrtf(bestPD);
                if (pdist > 1.0f) {
                    fx += (px - bot.cx) / pdist;
                    fy += (py - bot.cy) / pdist;
                }
            }

            if (wantSplit) {
                fx = splitDirX;
                fy = splitDirY;
                *(uint8_t *)(bot.record + 0x51) = 1;
                sBotLastSplitTime[bot.owner] = wallNow;
            } else if (wantShoot) {
                fx = shootDirX;
                fy = shootDirY;
                *(uint8_t *)(bot.record + 0x52) = 1;
                sBotLastShootTime[bot.owner] = wallNow;
            }

            float mag = sqrtf(fx * fx + fy * fy);
            if (mag > 0.05f) {
                float ux = fx / mag;
                float uy = fy / mag;
                for (size_t idx : bot.cellIndices) {
                    uint8_t *c = allCells[idx].cell;
                    *(float *)(c + 0x24) = ux;
                    *(float *)(c + 0x28) = uy;
                    *(float *)(c + 0x18) = 1.0f;
                }
            }
        }
        mtxUnlock(mtx);

        // Schedule token spawns onto OfflineModeManager's own simulation queue (mgr+0x520 via sub_1000552f0)
        // so spawnTokenFn executes exclusively on the simulation thread with zero cross-thread vector/QuadTree race.
        static CFTimeInterval sLastTokenSpawnTime = 0.0;
        if (pendingTokenBudget > 0 && (wallNow - sLastTokenSpawnTime) > 1.0) {
            sLastTokenSpawnTime = wallNow;
            struct AgarOfflineFn {
                const void *const *vptr;
                void *mgrPtr;
                int32_t tokType;
                int32_t count;
                AgarOfflineFn *selfPtr;
            };
            static_assert(sizeof(AgarOfflineFn) == 32, "std::function ABI size");
            static auto fnClone = +[](const AgarOfflineFn *src) -> AgarOfflineFn * {
                AgarOfflineFn *c = (AgarOfflineFn *)malloc(sizeof(AgarOfflineFn));
                if (c && src) memcpy(c, src, sizeof(AgarOfflineFn));
                return c;
            };
            static auto fnCloneInto = +[](const AgarOfflineFn *src, AgarOfflineFn *dst) -> void {
                if (dst && src) {
                    memcpy(dst, src, sizeof(AgarOfflineFn));
                    dst->selfPtr = dst;
                }
            };
            static auto fnDestroy = +[](AgarOfflineFn *) -> void {};
            static auto fnDestroyDealloc = +[](AgarOfflineFn *selfFn) -> void {
                if (selfFn) free(selfFn);
            };
            static auto fnInvoke = +[](AgarOfflineFn *selfFn) -> void {
                if (!selfFn || !selfFn->mgrPtr || !AgarParityConfig.shared.blockRealServers) return;
                uintptr_t simSlide = (uintptr_t)_dyld_get_image_vmaddr_slide(0);
                uint32_t liveCount = *(uint32_t *)(uintptr_t)(0x1033b24e8ULL + simSlide);
                if (liveCount >= 24) return;
                auto spawnTokenFn = (std::shared_ptr<void> (*)(void *, int32_t))(uintptr_t)(0x10004a8b0ULL + simSlide);
                int n = MIN(selfFn->count, 6);
                for (int ti = 0; ti < n && (liveCount + (uint32_t)ti) < 24; ++ti) {
                    int32_t tok = ((selfFn->tokType + ti) % 2 == 0) ? 7 : 5;
                    std::shared_ptr<void> spawned = spawnTokenFn(selfFn->mgrPtr, tok);
                    (void)spawned;
                }
            };
            static const void *const kFnVtable[7] = {
                NULL,
                NULL,
                (const void *)fnClone,
                (const void *)fnCloneInto,
                (const void *)fnDestroy,
                (const void *)fnDestroyDealloc,
                (const void *)fnInvoke,
            };
            AgarOfflineFn *heapFn = (AgarOfflineFn *)calloc(1, sizeof(AgarOfflineFn));
            if (heapFn) {
                heapFn->vptr = kFnVtable;
                heapFn->mgrPtr = mgr;
                heapFn->tokType = liveArenaTokens;
                heapFn->count = pendingTokenBudget;
                heapFn->selfPtr = NULL;
                AgarOfflineFn wrapper = {};
                wrapper.vptr = kFnVtable;
                wrapper.mgrPtr = mgr;
                wrapper.tokType = liveArenaTokens;
                wrapper.count = pendingTokenBudget;
                wrapper.selfPtr = heapFn;
                auto scheduleSimFn = (void (*)(void *, uint32_t, const void *))(uintptr_t)(0x1000552f0ULL + slide);
                scheduleSimFn(mgr, 0, &wrapper);
                free(heapFn);
            }
        }
        return;
    } @catch (...) {
    }
    mtxUnlock(mtx);
}

static void HookedOfflineArenaSetupView(id self, SEL _cmd) {
    sOfflineMatchEpoch++;
    AgarApplyLiveCppConfig();
    if (sOrigOfflineArenaSetupView) {
        ((void (*)(id, SEL))sOrigOfflineArenaSetupView)(self, _cmd);
    }
}

static void HookedOfflineArenaUpdate(id self, SEL _cmd, double dt) {
    ((void (*)(id, SEL, double))sOrigOfflineArenaUpdate)(self, _cmd, dt);
    AgarSyncAndDriveOfflineWorld();
}

static NSString *AgarCustomBotNameForOwner(uint32_t ownerId, NSString *origName) {
    static NSArray<NSString *> *names = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[
            // Realistic casual/pro player handles + special Unicode styling
            @"꧁༒DarkSoul༒꧂", @"ƒlαmє ツ", @"乡Ghost乡", @"๖ۣۜVortex", @"⚡𝓝𝓮𝓸𝓷⚡",
            @"𝕶𝖎𝖓𝖌𝖉𝖔𝖒", @"☆ƤƦƠ•ϻαx☆", @"ᴀʟᴘʜᴀ ツ", @"★彡[Sniper]彡★", @"MιѕтєяX",
            @"🜲 𝐓𝐢𝐭𝐚𝐧 🜲", @"Sʜᴀᴅᴏᴡツ", @"『VN』Khoa", @"Kɪɴɢ • Oɢ", @"๖ۣۜAres★",
            @"Rᴇᴀᴘᴇʀ 乡", @"Łøяđ ツ", @"꧁Phantom꧂", @"ƒяσѕт★", @"Nɪɢʜᴛᴍᴀʀᴇ",
            @"jumb0_", @"lucas.99", @"santi_gg", @"kaizo", @"noah x", @"elenaaa",
            @"solo_only", @"w = spin", @"team ??", @"split me pls", @"dont_eat_me",
            @"eat = noob", @"pop u", @"tricksplit!", @"40ms_ping", @"fastsplit",
            @"kratos", @"ez clap", @"bro chill", @"tiny cell", @"im blind",
            @"lagging lol", @"wunwun_fan", @"sirius", @"sir_agar", @"diego77",
            @"xX_Viper_Xx", @"milo", @"yuki ツ", @"sora", @"kenji_jp", @"mateo",
            @"sofia<3", @"omar", @"aziz", @"karim", @"hana", @"leo_br",
            @"br_mito", @"pedro.io", @"zack", @"tomas", @"nico", @"ivan_ru",
            @"SΛVΛGΞ", @"ØMEGAツ", @"ZΞUS", @"₦ØV₳", @"ǤĦØŞŦ", @"₣ɄⱤɎ",
            @"V€NØM", @"BL∆ZE", @"H¥DRA", @"CЯAZYツ", @"ƤƦƟ ƤLΛYΞƦ", @"ɪᴄʏ ツ"
        ];
    });
    uint32_t h = (ownerId != 0) ? (ownerId * 2654435761U) : (uint32_t)[origName hash];
    return names[h % names.count];
}

static NSDictionary<NSString *, NSString *> *AgarBundledSkinMap(void) {
    static NSDictionary<NSString *, NSString *> *map = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *p = [[NSBundle mainBundle] pathForResource:@"AgarBundledSkins" ofType:@"plist"];
        if (p.length) {
            NSDictionary *loaded = [NSDictionary dictionaryWithContentsOfFile:p];
            if ([loaded isKindOfClass:[NSDictionary class]]) {
                map = loaded;
            }
        }
        if (!map) map = @{};
    });
    return map;
}

static NSDictionary<NSString *, NSNumber *> *AgarSkinColorMap(void) {
    static NSDictionary<NSString *, NSNumber *> *cmap = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *p = [[NSBundle mainBundle] pathForResource:@"AgarSkinColors" ofType:@"plist"];
        if (p.length) {
            NSDictionary *loaded = [NSDictionary dictionaryWithContentsOfFile:p];
            if ([loaded isKindOfClass:[NSDictionary class]]) {
                cmap = loaded;
            }
        }
        if (!cmap) cmap = @{};
    });
    return cmap;
}

static NSString *AgarResolveSkinIdForLookup(NSString *rawSid) {
    if (!rawSid.length) return nil;
    NSDictionary<NSString *, NSString *> *bmap = AgarBundledSkinMap();
    if (bmap[rawSid]) return rawSid;
    NSString *lower = rawSid.lowercaseString;
    if (bmap[lower]) return lower;
    if (![lower hasPrefix:@"skin_"]) {
        NSString *pref = [@"skin_" stringByAppendingString:lower];
        if (bmap[pref]) return pref;
    } else {
        NSString *stripped = [lower substringFromIndex:5];
        if (bmap[stripped]) return stripped;
    }
    return rawSid;
}

static NSDictionary<NSString *, NSDictionary *> *AgarLevel3SkinMap(void) {
    static NSDictionary<NSString *, NSDictionary *> *lmap = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *p = [[NSBundle mainBundle] pathForResource:@"AgarLevel3SkinMap" ofType:@"plist"];
        if (p.length) {
            NSDictionary *loaded = [NSDictionary dictionaryWithContentsOfFile:p];
            if ([loaded isKindOfClass:[NSDictionary class]]) {
                lmap = loaded;
            }
        }
        if (!lmap) lmap = @{};
    });
    return lmap;
}

static void AgarForEachLiveArenaCell(void (^block)(id cell)) {
    if (!block || !sActiveArenaView || ![NSThread isMainThread]) return;
    @try {
        Ivar cvIv = class_getInstanceVariable([sActiveArenaView class], "_cellViews");
        id cellDict = cvIv ? object_getIvar(sActiveArenaView, cvIv) : nil;
        if ([cellDict isKindOfClass:[NSDictionary class]]) {
            NSArray *vals = [(NSDictionary *)cellDict allValues];
            for (id cell in vals) {
                if (cell) block(cell);
            }
        }
    } @catch (...) {
    }
}

static id AgarTextureForFilename(NSString *imgName) {
    if (!imgName.length) return nil;
    Class tcCls = NSClassFromString(@"CCTextureCache");
    SEL sharedSel = NSSelectorFromString(@"sharedTextureCache");
    SEL addImgSel = NSSelectorFromString(@"addImage:");
    if (!tcCls || ![tcCls respondsToSelector:sharedSel]) return nil;
    id tc = ((id (*)(Class, SEL))objc_msgSend)(tcCls, sharedSel);
    if (!tc || ![tc respondsToSelector:addImgSel]) return nil;
    id tex = ((id (*)(id, SEL, id))objc_msgSend)(tc, addImgSel, imgName);
    if (!tex) {
        NSString *base = [imgName stringByDeletingPathExtension];
        NSString *ext = [imgName pathExtension];
        NSString *full = [[NSBundle mainBundle] pathForResource:base ofType:(ext.length ? ext : @"png")];
        if (full.length) {
            tex = ((id (*)(id, SEL, id))objc_msgSend)(tc, addImgSel, full);
        }
    }
    return tex;
}

static void AgarSetCellTextureClean(id cell, id tex) {
    if (!cell || !tex) return;
    Class cls = [cell class];
    uint8_t *base = (uint8_t *)(__bridge void *)cell;
    Ivar skIv = class_getInstanceVariable(cls, "_skin");
    void *skinPtr = skIv ? *((void **)(base + ivar_getOffset(skIv))) : NULL;
    if (!AgarIsSafePtr(skinPtr)) {
        // Never bind _skinTexture when native _skin shared_ptr is null (0x1003a5594 dereferences _skin+0x30)
        return;
    }

    SEL tempSel = NSSelectorFromString(@"setHasTemporarySkin:");
    if ([cell respondsToSelector:tempSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(cell, tempSel, NO);
    }
    Ivar mystIvar = class_getInstanceVariable(cls, "_hasMysterySkin");
    if (mystIvar) *(base + ivar_getOffset(mystIvar)) = 0;
    Ivar spineIvar = class_getInstanceVariable(cls, "_spineNode");
    if (spineIvar) *((void **)(base + ivar_getOffset(spineIvar))) = NULL;
    Ivar opIv = class_getInstanceVariable(cls, "_opacity");
    if (opIv) *(base + ivar_getOffset(opIv)) = 255;

    uint8_t savedParty = 0;
    Ivar pcIvar = class_getInstanceVariable(cls, "_isPartyCell");
    if (pcIvar) savedParty = *(base + ivar_getOffset(pcIvar));

    // Update native Skin::_texture at _skin+0x30 so drawSkinTextureWithVertices draws the swapped texture
    uintptr_t slide = (uintptr_t)_dyld_get_image_vmaddr_slide(0);
    auto nativeSkinSetTex = (void (*)(void *, id))(uintptr_t)(0x10036f69cULL + slide);
    nativeSkinSetTex(skinPtr, tex);

    SEL setTexSel = NSSelectorFromString(@"setSkinTexture:");
    if ([cell respondsToSelector:setTexSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(cell, setTexSel, tex);
    }
    Ivar emptyIv = class_getInstanceVariable(cls, "_drawObjectIsEmpty");
    if (emptyIv) *(base + ivar_getOffset(emptyIv)) = 1;
    Ivar dirtyIv = class_getInstanceVariable(cls, "_radiusIsDirty");
    if (dirtyIv) *(base + ivar_getOffset(dirtyIv)) = 1;
    if (pcIvar && (savedParty || [objc_getAssociatedObject(cell, "agar_cell_is_party") boolValue])) {
        *(base + ivar_getOffset(pcIvar)) = 1;
    }
}

static void AgarTriggerLvl3MorphForId(uint32_t killerCellOrOwnerId) {
    if (killerCellOrOwnerId == 0 || ![NSThread isMainThread]) return;
    CFTimeInterval until = CACurrentMediaTime() + 2.4;
    AgarForEachLiveArenaCell(^(id cell) {
        NSNumber *cid = objc_getAssociatedObject(cell, "agar_cell_id");
        NSNumber *oid = objc_getAssociatedObject(cell, "agar_cell_owner_id");
        BOOL mineKill = (sPlayerOwnerId != 0 &&
                         (killerCellOrOwnerId == sPlayerOwnerId ||
                          sPlayerCellIds.find(killerCellOrOwnerId) != sPlayerCellIds.end()));
        BOOL matchCell = (cid && cid.unsignedIntValue == killerCellOrOwnerId) ||
                         (oid && oid.unsignedIntValue == killerCellOrOwnerId) ||
                         (mineKill && oid && oid.unsignedIntValue == sPlayerOwnerId);
        if (!matchCell) return;
        NSDictionary *info = objc_getAssociatedObject(cell, "agar_cell_lvl3_info");
        if (![info isKindOfClass:[NSDictionary class]]) return;
        objc_setAssociatedObject(cell, "agar_lvl3_morph_until", @(until), OBJC_ASSOCIATION_COPY_NONATOMIC);
        NSString *lvl3Img = info[@"lvl3"];
        if (lvl3Img.length) {
            id tex = AgarTextureForFilename(lvl3Img);
            if (tex) {
                AgarSetCellTextureClean(cell, tex);
                objc_setAssociatedObject(cell, "agar_lvl3_state", @"lvl3", OBJC_ASSOCIATION_COPY_NONATOMIC);
            }
        }
    });
}

static void AgarTickTrackedLvl3Skins(void) {
    if (![NSThread isMainThread]) return;
    CFTimeInterval now = CACurrentMediaTime();
    AgarForEachLiveArenaCell(^(id cell) {
        NSDictionary *info = objc_getAssociatedObject(cell, "agar_cell_lvl3_info");
        if (![info isKindOfClass:[NSDictionary class]]) return;
        NSNumber *untilNum = objc_getAssociatedObject(cell, "agar_lvl3_morph_until");
        BOOL wantLvl3 = (untilNum && now < untilNum.doubleValue);
        NSString *wantState = wantLvl3 ? @"lvl3" : @"idle";
        NSString *curState = objc_getAssociatedObject(cell, "agar_lvl3_state");
        if ([curState isEqualToString:wantState]) return;
        NSString *img = info[wantState];
        if (img.length) {
            id tex = AgarTextureForFilename(img);
            if (tex) {
                AgarSetCellTextureClean(cell, tex);
                objc_setAssociatedObject(cell, "agar_lvl3_state", wantState, OBJC_ASSOCIATION_COPY_NONATOMIC);
            }
        }
    });
}

static void AgarApplySkinOutlineColorToCell(id cell, NSString *skinId) {
    if (!cell || !skinId.length) return;
    NSString *resolved = AgarResolveSkinIdForLookup(skinId);
    NSNumber *rgbNum = AgarSkinColorMap()[resolved] ?: AgarSkinColorMap()[skinId];
    if (!rgbNum) return;

    uint32_t rgb = rgbNum.unsignedIntValue & 0xFFFFFF;
    uint8_t r = (uint8_t)((rgb >> 16) & 0xFF);
    uint8_t g = (uint8_t)((rgb >> 8) & 0xFF);
    uint8_t b = (uint8_t)(rgb & 0xFF);

    SEL ctSel = NSSelectorFromString(@"cellType");
    int ct = [cell respondsToSelector:ctSel] ? ((int (*)(id, SEL))objc_msgSend)(cell, ctSel) : 0;
    if (ct != 0 && ct != 2) return;

    Class cls = [cell class];
    uint8_t *base = (uint8_t *)(__bridge void *)cell;
    Ivar texIv = class_getInstanceVariable(cls, "_skinTexture");
    id skinTex = texIv ? object_getIvar(cell, texIv) : nil;

    // Lift near-black skin pixels uniformly for BOTH parent cell (ct=0) and ejected mass (ct=2)
    // so borders & ejected pellets never desync or vanish into the dark background.
    int maxCh = MAX(r, MAX(g, b));
    if (maxCh < 75) {
        int lift = 68 - (maxCh / 3);
        r = (uint8_t)MIN(255, (int)r + lift);
        g = (uint8_t)MIN(255, (int)g + lift);
        b = (uint8_t)MIN(255, (int)b + lift);
    }

    Ivar iv4 = class_getInstanceVariable(cls, "_color4b");
    if (iv4) {
        uint8_t *p = base + ivar_getOffset(iv4);
        p[0] = r; p[1] = g; p[2] = b; p[3] = 255;
    }
    Ivar ivInit = class_getInstanceVariable(cls, "_initialColor3b");
    if (ivInit) {
        uint8_t *p = base + ivar_getOffset(ivInit);
        p[0] = r; p[1] = g; p[2] = b; p[3] = b;
    }
    Ivar ivParent = class_getInstanceVariable(cls, "_parentColor3b");
    if (ivParent) {
        uint8_t *p = base + ivar_getOffset(ivParent);
        p[0] = r; p[1] = g; p[2] = b; p[3] = b;
    }

    if (ct == 2 || skinTex != nil) {
        Ivar ivReal = class_getInstanceVariable(cls, "_realColor");
        if (ivReal) {
            uint8_t *p = base + ivar_getOffset(ivReal);
            p[0] = r; p[1] = g; p[2] = b;
        }
        Ivar ivDisp = class_getInstanceVariable(cls, "_displayedColor");
        if (ivDisp) {
            uint8_t *p = base + ivar_getOffset(ivDisp);
            p[0] = r; p[1] = g; p[2] = b;
        }
    } else if (ct == 0) {
        Ivar simIv = class_getInstanceVariable(cls, "_isSimpleDraw");
        if (simIv) *(base + ivar_getOffset(simIv)) = 0;
        uint8_t fr = (uint8_t)MIN(255, (int)r + 42);
        uint8_t fg = (uint8_t)MIN(255, (int)g + 42);
        uint8_t fb = (uint8_t)MIN(255, (int)b + 42);
        Ivar ivReal = class_getInstanceVariable(cls, "_realColor");
        if (ivReal) {
            uint8_t *p = base + ivar_getOffset(ivReal);
            p[0] = fr; p[1] = fg; p[2] = fb;
        }
        Ivar ivDisp = class_getInstanceVariable(cls, "_displayedColor");
        if (ivDisp) {
            uint8_t *p = base + ivar_getOffset(ivDisp);
            p[0] = fr; p[1] = fg; p[2] = fb;
        }
    }
}

static NSString *AgarBotSkinIdForOwner(uint32_t ownerId) {
    static NSArray<NSString *> *botSkins = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSString *> *arr = [NSMutableArray array];
        NSDictionary<NSString *, NSString *> *bmap = AgarBundledSkinMap();
        for (NSString *pid in bmap) {
            if ([pid isEqualToString:@"skin_empty"]) continue;
            if (![pid hasPrefix:@"skin_"]) continue;
            NSString *imgName = bmap[pid];
            if (![imgName isKindOfClass:[NSString class]] || !imgName.length) continue;
            NSString *lowImg = imgName.lowercaseString;
            if (![lowImg hasSuffix:@".png"] || [lowImg hasSuffix:@"_preview.png"]) continue;
            NSString *base = [imgName stringByDeletingPathExtension];
            if ([[NSBundle mainBundle] pathForResource:base ofType:@"png"].length > 0) {
                [arr addObject:pid];
            }
        }
        [arr sortUsingSelector:@selector(compare:)];
        botSkins = [arr copy];
    });
    if (botSkins.count == 0) return nil;
    uint32_t h = ownerId * 2654435761U;
    return botSkins[h % botSkins.count];
}

static int32_t AgarVisibleLevelForCell(uint32_t ownerId, BOOL isBotCell) {
    if (!isBotCell) {
        return (int32_t)MAX(1, MIN(150, AgarParityConfig.shared.playerLevel));
    }
    uint32_t h = ownerId * 2654435761U;
    if ((h % 100U) >= 52U) return 0;
    return (int32_t)(8U + ((h >> 8) % 118U));
}

static BOOL AgarUserWantsPlayerLevels(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:@"agar_us_showPlayerLevel"] != nil) {
        return [ud boolForKey:@"agar_us_showPlayerLevel"];
    }
    Class usCls = NSClassFromString(@"UserSettings");
    SEL sharedSel = NSSelectorFromString(@"userSettings");
    if (usCls && [usCls respondsToSelector:sharedSel]) {
        id us = ((id (*)(Class, SEL))objc_msgSend)(usCls, sharedSel);
        SEL splSel = NSSelectorFromString(@"showPlayerLevel");
        if (us && [us respondsToSelector:splSel]) {
            return ((BOOL (*)(id, SEL))objc_msgSend)(us, splSel);
        }
    }
    return YES;
}

static void AgarAttachLevelBadgeToCell(id cell, int32_t level, BOOL hasNameLabel) {
    if (!cell || level <= 0) return;
    @try {
        Class cls = [cell class];
        Ivar canShowIvar = class_getInstanceVariable(cls, "_canShowLevel");
        if (canShowIvar) {
            *((uint8_t *)((uint8_t *)(__bridge void *)cell + ivar_getOffset(canShowIvar))) = 1;
        }
        Ivar lvlIvar = class_getInstanceVariable(cls, "_playerLevel");
        if (lvlIvar) {
            *((int32_t *)((uint8_t *)(__bridge void *)cell + ivar_getOffset(lvlIvar))) = level;
        }
        Ivar lbIvar = class_getInstanceVariable(cls, "_leagueBadge");
        id nativeBadge = lbIvar ? object_getIvar(cell, lbIvar) : nil;
        SEL parentSel = NSSelectorFromString(@"parent");
        if (nativeBadge && hasNameLabel && [nativeBadge respondsToSelector:parentSel]) {
            id badgeParent = ((id (*)(id, SEL))objc_msgSend)(nativeBadge, parentSel);
            if (badgeParent != nil) return;
        }

        SEL getChildTag = NSSelectorFromString(@"getChildByTag:");
        NSString *badgeText = [NSString stringWithFormat:@"★ %d", level];
        if ([cell respondsToSelector:getChildTag]) {
            id existing = ((id (*)(id, SEL, NSInteger))objc_msgSend)(cell, getChildTag, 99142);
            if (existing) {
                SEL setStrSel = NSSelectorFromString(@"setString:");
                if ([existing respondsToSelector:setStrSel]) {
                    ((void (*)(id, SEL, NSString *))objc_msgSend)(existing, setStrSel, badgeText);
                }
                return;
            }
        }

        Class lblCls = NSClassFromString(@"MCLabelTTF") ?: NSClassFromString(@"CCLabelTTF");
        SEL lblFactory = NSSelectorFromString(@"labelWithString:fontName:fontSize:");
        if (!lblCls || ![lblCls respondsToSelector:lblFactory]) return;

        id lbl = ((id (*)(Class, SEL, NSString *, NSString *, float))objc_msgSend)(
            lblCls, lblFactory, badgeText, @"OpenSans-Bold.ttf", 18.0f);
        if (!lbl) return;

        struct AgarCC3B { uint8_t r, g, b; };
        SEL fillSel = NSSelectorFromString(@"setTextFillColor:");
        SEL setColorSel = NSSelectorFromString(@"setColor:");
        AgarCC3B gold = {255, 224, 64};
        if ([lbl respondsToSelector:fillSel]) {
            ((void (*)(id, SEL, AgarCC3B))objc_msgSend)(lbl, fillSel, gold);
        } else if ([lbl respondsToSelector:setColorSel]) {
            ((void (*)(id, SEL, AgarCC3B))objc_msgSend)(lbl, setColorSel, gold);
        }
        SEL setPosSel = NSSelectorFromString(@"setPosition:");
        if ([lbl respondsToSelector:setPosSel]) {
            CGPoint p = CGPointMake(0.0f, hasNameLabel ? 34.0f : 10.0f);
            ((void (*)(id, SEL, CGPoint))objc_msgSend)(lbl, setPosSel, p);
        }
        SEL setTagSel = NSSelectorFromString(@"setTag:");
        if ([lbl respondsToSelector:setTagSel]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(lbl, setTagSel, 99142);
        }
        SEL addChildSel = NSSelectorFromString(@"addChild:z:");
        if ([cell respondsToSelector:addChildSel]) {
            ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(cell, addChildSel, lbl, 20);
        }
    } @catch (...) {
    }
}

static void AgarAttachPartyBadgeToCell(id cell) {
    if (!cell) return;
    @try {
        Class cls = [cell class];
        uint8_t *base = (uint8_t *)(__bridge void *)cell;
        objc_setAssociatedObject(cell, "agar_cell_is_party", @(YES), OBJC_ASSOCIATION_COPY_NONATOMIC);
        Ivar pcIvar = class_getInstanceVariable(cls, "_isPartyCell");
        if (pcIvar) {
            *(base + ivar_getOffset(pcIvar)) = 1;
        }
        Ivar simIvar = class_getInstanceVariable(cls, "_isSimpleDraw");
        if (simIvar) {
            *(base + ivar_getOffset(simIvar)) = 0;
        }

        Ivar rootIv = class_getInstanceVariable(cls, "_rootNode");
        id attachParent = (rootIv ? object_getIvar(cell, rootIv) : nil) ?: cell;

        SEL getChildTag = NSSelectorFromString(@"getChildByTag:");
        if ([attachParent respondsToSelector:getChildTag]) {
            id existing = ((id (*)(id, SEL, NSInteger))objc_msgSend)(attachParent, getChildTag, 99143);
            if (existing) return;
        }
        if (attachParent != cell && [cell respondsToSelector:getChildTag]) {
            id oldCellBadge = ((id (*)(id, SEL, NSInteger))objc_msgSend)(cell, getChildTag, 99143);
            if (oldCellBadge && [oldCellBadge respondsToSelector:NSSelectorFromString(@"removeFromParentAndCleanup:")]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(oldCellBadge, NSSelectorFromString(@"removeFromParentAndCleanup:"), YES);
            }
        }

        id iconNode = nil;
        Class spCls = NSClassFromString(@"CCSprite");
        SEL sfSel = NSSelectorFromString(@"spriteWithSpriteFrameName:");
        if (spCls && [spCls respondsToSelector:sfSel]) {
            Class sfcCls = NSClassFromString(@"CCSpriteFrameCache");
            SEL shSfc = NSSelectorFromString(@"sharedSpriteFrameCache");
            SEL addSfc = NSSelectorFromString(@"addSpriteFramesWithFile:");
            if (sfcCls && [sfcCls respondsToSelector:shSfc]) {
                id sfc = ((id (*)(Class, SEL))objc_msgSend)(sfcCls, shSfc);
                if (sfc && [sfc respondsToSelector:addSfc]) {
                    ((void (*)(id, SEL, NSString *))objc_msgSend)(sfc, addSfc, @"ingameUI.plist");
                }
            }
            iconNode = ((id (*)(Class, SEL, NSString *))objc_msgSend)(spCls, sfSel, @"partybuddy-ingame-icon.png");
        }
        if (!iconNode) {
            id badgeTex = AgarTextureForFilename(@"partybuddy-ingame-icon.png");
            SEL wtSel = NSSelectorFromString(@"spriteWithTexture:");
            if (spCls && badgeTex && [spCls respondsToSelector:wtSel]) {
                iconNode = ((id (*)(Class, SEL, id))objc_msgSend)(spCls, wtSel, badgeTex);
            }
        }
        if (!iconNode) return;
        SEL csSel = NSSelectorFromString(@"contentSize");
        SEL scSel = NSSelectorFromString(@"setScale:");
        if ([iconNode respondsToSelector:csSel] && [iconNode respondsToSelector:scSel]) {
            CGSize sz = ((CGSize (*)(id, SEL))objc_msgSend)(iconNode, csSel);
            if (sz.width > 1.0 && sz.height > 1.0) {
                float fit = 22.0f / (float)fmax(sz.width, sz.height);
                ((void (*)(id, SEL, float))objc_msgSend)(iconNode, scSel, fit);
            }
        }
        SEL setPosSel = NSSelectorFromString(@"setPosition:");
        if ([iconNode respondsToSelector:setPosSel]) {
            ((void (*)(id, SEL, CGPoint))objc_msgSend)(iconNode, setPosSel, CGPointMake(0.0f, -26.0f));
        }
        SEL visSel = NSSelectorFromString(@"setVisible:");
        if ([iconNode respondsToSelector:visSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(iconNode, visSel, YES);
        }
        SEL setTagSel = NSSelectorFromString(@"setTag:");
        if ([iconNode respondsToSelector:setTagSel]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(iconNode, setTagSel, 99143);
        }
        SEL addChildSel = NSSelectorFromString(@"addChild:z:");
        if ([attachParent respondsToSelector:addChildSel]) {
            ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(attachParent, addChildSel, iconNode, 25);
        }
    } @catch (...) {
    }
}

static NSString *AgarEquippedSkinIdFromUserSettings(void) {
    Class usCls = NSClassFromString(@"UserSettings");
    SEL sharedSel = NSSelectorFromString(@"userSettings");
    if (!usCls || ![usCls respondsToSelector:sharedSel]) return nil;
    id us = ((id (*)(Class, SEL))objc_msgSend)(usCls, sharedSel);
    if (!us) return nil;
    @try {
        Ivar iv = class_getInstanceVariable([us class], "_selectedSkin") ?: class_getInstanceVariable([us class], "_storedSelectedSkin");
        if (iv) {
            const std::string *s = (const std::string *)((const uint8_t *)(__bridge void *)us + ivar_getOffset(iv));
            if (AgarIsSafePtr(s) && !s->empty() && s->size() < 128) {
                return [NSString stringWithUTF8String:s->c_str()];
            }
        }
    } @catch (...) {
    }
    return nil;
}

static id HookedSoftBodyCellInit(id self,
                                 SEL _cmd,
                                 const void *cellState,
                                 NSString *name,
                                 BOOL isShopCell,
                                 BOOL isPartyCell,
                                 BOOL isSkinEditorCell,
                                 BOOL isSoloLevellingCell) {
    BOOL isBotCell = NO;
    uint32_t ownerId = 0;
    uint32_t cellId = 0;
    int32_t cellType = -1;
    if (AgarIsSafePtr(cellState)) {
        cellType = *(const int32_t *)cellState;
        cellId = *(const uint32_t *)((const uint8_t *)cellState + 0x04);
        const uint32_t *ownerPtr = *(const uint32_t * const *)((const uint8_t *)cellState + 0x40);
        if (AgarIsSafePtr(ownerPtr)) ownerId = *ownerPtr;
    }

    // Seed sPlayerOwnerId early from OfflineModeManager if available
    if (sPlayerOwnerId == 0) {
        uint8_t *mgr = AgarAcquireOfflineMgr();
        if (AgarIsSafePtr(mgr)) {
            uint32_t mp = *(uint32_t *)(mgr + 0x24);
            if (mp != 0) sPlayerOwnerId = mp;
        }
    }

    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (!isShopCell && !isSkinEditorCell && cellType == 0 && cfg.blockRealServers) {
        NSString *cfgNick = cfg.playerNickname ?: @"";
        NSString *udNick = @"";
        Class appCls = NSClassFromString(@"Application");
        SEL sharedSel = NSSelectorFromString(@"sharedApplication");
        if (appCls && [appCls respondsToSelector:sharedSel]) {
            id app = ((id (*)(Class, SEL))objc_msgSend)(appCls, sharedSel);
            SEL udSel = NSSelectorFromString(@"userData");
            SEL nickSel = NSSelectorFromString(@"nickname");
            if (app && [app respondsToSelector:udSel]) {
                id ud = ((id (*)(id, SEL))objc_msgSend)(app, udSel);
                if (ud && [ud respondsToSelector:nickSel]) {
                    id n = ((id (*)(id, SEL))objc_msgSend)(ud, nickSel);
                    if ([n isKindOfClass:[NSString class]]) udNick = (NSString *)n;
                }
            }
        }
        BOOL isMyNick = (name.length > 0) &&
                        ((cfgNick.length > 0 && [name isEqualToString:cfgNick]) ||
                         (udNick.length > 0 && [name isEqualToString:udNick]));
        BOOL isMyOwner = (sPlayerOwnerId != 0 && ownerId == sPlayerOwnerId);
        if (isMyNick || isMyOwner || ownerId == 0) {
            isBotCell = NO;
            if (ownerId != 0) sPlayerOwnerId = ownerId;
        } else {
            isBotCell = YES;
            NSString *origBotName = name;
            NSString *customName = nil;
            if (ownerId != 0 && cfg.offlinePartyActive && cfg.partyBotNames.count > 0) {
                if (sPartyOwnerEpoch != sOfflineMatchEpoch) {
                    sPartyOwnerEpoch = sOfflineMatchEpoch;
                    sPartyOwnerToSlot.clear();
                    sNonPartyOwners.clear();
                }
                auto it = sPartyOwnerToSlot.find(ownerId);
                if (it != sPartyOwnerToSlot.end()) {
                    NSUInteger slot = it->second;
                    if (slot < cfg.partyBotNames.count) {
                        customName = cfg.partyBotNames[slot];
                        isPartyCell = YES;
                    }
                } else if (sNonPartyOwners.find(ownerId) == sNonPartyOwners.end()) {
                    if (sPartyOwnerToSlot.size() < cfg.partyBotNames.count) {
                        NSUInteger slot = (NSUInteger)sPartyOwnerToSlot.size();
                        sPartyOwnerToSlot[ownerId] = slot;
                        customName = cfg.partyBotNames[slot];
                        isPartyCell = YES;
                    } else {
                        sNonPartyOwners.insert(ownerId);
                        customName = AgarCustomBotNameForOwner(ownerId, origBotName);
                    }
                } else {
                    customName = AgarCustomBotNameForOwner(ownerId, origBotName);
                }
            } else {
                customName = AgarCustomBotNameForOwner(ownerId, origBotName);
            }
            if (customName.length) {
                if (origBotName.length) {
                    sOrigBotNameToCustom[std::string(origBotName.UTF8String ?: "")] = std::string(customName.UTF8String ?: "");
                }
                name = customName;
            }
        }
        if (cfg.offlinePartyActive && !isBotCell) {
            isPartyCell = YES;
        }
    }

    // Associate owner, cellId & resolved skin BEFORE sOrigSoftBodyCellInit so nested setupSkin/setupColor see them
    if (self && !isShopCell && !isSkinEditorCell && (cellType == 0 || cellType == 2)) {
        if (ownerId != 0) objc_setAssociatedObject(self, "agar_cell_owner_id", @(ownerId), OBJC_ASSOCIATION_COPY_NONATOMIC);
        if (cellId != 0) objc_setAssociatedObject(self, "agar_cell_id", @(cellId), OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(self, "agar_cell_is_bot", @(isBotCell), OBJC_ASSOCIATION_COPY_NONATOMIC);
        if (isPartyCell && cfg.offlinePartyActive) {
            objc_setAssociatedObject(self, "agar_cell_is_party", @(YES), OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        if (cellType == 0 && !isBotCell) {
            if (ownerId != 0) sPlayerOwnerId = ownerId;
            if (cellId != 0) sPlayerCellIds.insert(cellId);
            NSString *psid = AgarEquippedSkinIdFromUserSettings() ?: sLastPlayerSkinId;
            if (psid.length) {
                NSString *res = AgarResolveSkinIdForLookup(psid);
                sLastPlayerSkinId = res;
                if (ownerId != 0) sOwnerSkinMap[ownerId] = std::string(res.UTF8String);
                if (cellId != 0) sCellIdSkinMap[cellId] = std::string(res.UTF8String);
                objc_setAssociatedObject(self, "agar_cell_skin_id", res, OBJC_ASSOCIATION_COPY_NONATOMIC);
            }
        } else if (cellType == 2 && name.length == 0) {
            NSString *earlyEjectSid = nil;
            BOOL matchedUntexturedBot = NO;
            if (ownerId != 0) {
                if (ownerId == sPlayerOwnerId || sPlayerCellIds.find(ownerId) != sPlayerCellIds.end()) {
                    NSString *psid = AgarEquippedSkinIdFromUserSettings() ?: sLastPlayerSkinId;
                    if (psid.length) earlyEjectSid = AgarResolveSkinIdForLookup(psid);
                }
                if (!earlyEjectSid.length) {
                    auto cidIt = sCellIdSkinMap.find(ownerId);
                    if (cidIt != sCellIdSkinMap.end()) {
                        if (!cidIt->second.empty()) earlyEjectSid = [NSString stringWithUTF8String:cidIt->second.c_str()];
                        else matchedUntexturedBot = YES;
                    } else {
                        auto oidIt = sOwnerSkinMap.find(ownerId);
                        if (oidIt != sOwnerSkinMap.end()) {
                            if (!oidIt->second.empty()) earlyEjectSid = [NSString stringWithUTF8String:oidIt->second.c_str()];
                            else matchedUntexturedBot = YES;
                        }
                    }
                }
            }
            if (!earlyEjectSid.length && !matchedUntexturedBot && (ownerId == sPlayerOwnerId || ownerId == 0)) {
                NSString *psid = AgarEquippedSkinIdFromUserSettings() ?: sLastPlayerSkinId;
                if (psid.length) earlyEjectSid = AgarResolveSkinIdForLookup(psid);
            }
            if (earlyEjectSid.length) {
                objc_setAssociatedObject(self, "agar_cell_skin_id", earlyEjectSid, OBJC_ASSOCIATION_COPY_NONATOMIC);
            }
        }
    }

    int32_t injectedLevel = 0;
    void *origLevelPtr = NULL;
    BOOL patchedLevelPtr = NO;
    BOOL showLevels = AgarUserWantsPlayerLevels();
    if (showLevels && AgarIsSafePtr(cellState) && cellType == 0 && !isShopCell && !isSkinEditorCell && cfg.blockRealServers) {
        injectedLevel = AgarVisibleLevelForCell(ownerId, isBotCell);
        void **lvlSlot = (void **)((uint8_t *)const_cast<void *>(cellState) + 0x20);
        if (injectedLevel > 0 && *lvlSlot == NULL) {
            origLevelPtr = *lvlSlot;
            *lvlSlot = &injectedLevel;
            patchedLevelPtr = YES;
        }
    }

    id cell = ((id (*)(id, SEL, const void *, NSString *, BOOL, BOOL, BOOL, BOOL))sOrigSoftBodyCellInit)(
        self, _cmd, cellState, name, isShopCell, isPartyCell, isSkinEditorCell, isSoloLevellingCell);
    if (patchedLevelPtr && cellState) {
        *((void **)((uint8_t *)const_cast<void *>(cellState) + 0x20)) = origLevelPtr;
    }

    if (cell && !isShopCell && !isSkinEditorCell) {
        if (cellType == 0) {
            Ivar simIv = class_getInstanceVariable([cell class], "_isSimpleDraw");
            if (simIv) {
                *((uint8_t *)((uint8_t *)(__bridge void *)cell + ivar_getOffset(simIv))) = 0;
            }
            if (!isBotCell && ownerId != 0) {
                sPlayerOwnerId = ownerId;
                if (cellId != 0) sPlayerCellIds.insert(cellId);
                NSString *psid = AgarEquippedSkinIdFromUserSettings() ?: sLastPlayerSkinId;
                if (psid.length) {
                    NSString *res = AgarResolveSkinIdForLookup(psid);
                    sLastPlayerSkinId = res;
                    sOwnerSkinMap[ownerId] = std::string(res.UTF8String);
                    if (cellId != 0) sCellIdSkinMap[cellId] = std::string(res.UTF8String);
                    objc_setAssociatedObject(cell, "agar_cell_skin_id", res, OBJC_ASSOCIATION_COPY_NONATOMIC);
                    AgarApplySkinOutlineColorToCell(cell, res);
                } else if (cellId != 0) {
                    sCellIdSkinMap[cellId] = "";
                }
            } else if (isBotCell && ownerId != 0) {
                if (cfg.botSkinsEnabled && cfg.unlockAllSkins) {
                    NSString *botSkinPid = AgarBotSkinIdForOwner(ownerId);
                    if (botSkinPid.length) {
                        sOwnerSkinMap[ownerId] = std::string(botSkinPid.UTF8String);
                        if (cellId != 0) sCellIdSkinMap[cellId] = std::string(botSkinPid.UTF8String);
                        objc_setAssociatedObject(cell, "agar_cell_skin_id", botSkinPid, OBJC_ASSOCIATION_COPY_NONATOMIC);
                        SEL setupSel = NSSelectorFromString(@"setupSkinWithId:isShopCell:");
                        if ([cell respondsToSelector:setupSel]) {
                            std::string sidStr(botSkinPid.UTF8String);
                            ((void (*)(id, SEL, const std::string *, BOOL))objc_msgSend)(cell, setupSel, &sidStr, NO);
                        }
                        AgarApplySkinOutlineColorToCell(cell, botSkinPid);
                    } else if (cellId != 0) {
                        sCellIdSkinMap[cellId] = "";
                    }
                } else {
                    sOwnerSkinMap[ownerId] = "";
                    if (cellId != 0) sCellIdSkinMap[cellId] = "";
                }
            }
            if (showLevels) {
                int32_t visLvl = (injectedLevel > 0) ? injectedLevel : AgarVisibleLevelForCell(ownerId, isBotCell);
                if (visLvl > 0) {
                    AgarAttachLevelBadgeToCell(cell, visLvl, (name.length > 0));
                }
            }
            if (isPartyCell && cfg.offlinePartyActive) {
                AgarAttachPartyBadgeToCell(cell);
            }
        } else if (cellType == 5 || cellType == 7) {
            // Render Season (5) & Adventure (7) tokens directly as cell skin textures + visible fallback sprite
            @try {
                Class cCls = [cell class];
                uint8_t *cBase = (uint8_t *)(__bridge void *)cell;
                Ivar simIv = class_getInstanceVariable(cCls, "_isSimpleDraw");
                if (simIv) *(cBase + ivar_getOffset(simIv)) = 0;
                Ivar opIv = class_getInstanceVariable(cCls, "_opacity");
                if (opIv) *(cBase + ivar_getOffset(opIv)) = 255;

                uint8_t tr = (cellType == 5) ? 255 : 110;
                uint8_t tg = (cellType == 5) ? 205 : 210;
                uint8_t tb = (cellType == 5) ? 55  : 255;
                for (const char *ivn : {"_color4b", "_initialColor3b", "_parentColor3b", "_realColor", "_displayedColor"}) {
                    Ivar iv = class_getInstanceVariable(cCls, ivn);
                    if (!iv) continue;
                    uint8_t *p = cBase + ivar_getOffset(iv);
                    p[0] = tr; p[1] = tg; p[2] = tb;
                    if (strcmp(ivn, "_color4b") == 0) p[3] = 255;
                }
                if ([cell respondsToSelector:NSSelectorFromString(@"setVisible:")]) {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(cell, NSSelectorFromString(@"setVisible:"), YES);
                }
                if ([cell respondsToSelector:NSSelectorFromString(@"setOpacity:")]) {
                    ((void (*)(id, SEL, uint8_t))objc_msgSend)(cell, NSSelectorFromString(@"setOpacity:"), 255);
                }

                SEL getChildTag = NSSelectorFromString(@"getChildByTag:");
                if (![cell respondsToSelector:getChildTag] ||
                    ((id (*)(id, SEL, NSInteger))objc_msgSend)(cell, getChildTag, 99145) == nil) {
                    NSString *tokImg = (cellType == 5) ? @"agar_token_season.png" : @"agar_token_adventure.png";
                    id tokTex = AgarTextureForFilename(tokImg);
                    id tokSp = nil;
                    Class spCls = NSClassFromString(@"CCSprite");
                    SEL wtSel = NSSelectorFromString(@"spriteWithTexture:");
                    if (spCls && tokTex && [spCls respondsToSelector:wtSel]) {
                        tokSp = ((id (*)(Class, SEL, id))objc_msgSend)(spCls, wtSel, tokTex);
                    }
                    if (!tokSp) {
                        NSString *plistName = (cellType == 5) ? @"seasons-hd.plist" : @"Adventure-hd.plist";
                        NSString *frameName = (cellType == 5) ? @"Token_Placeholder.png" : @"10thbirthday_token.png";
                        Class sfcCls = NSClassFromString(@"CCSpriteFrameCache");
                        SEL shSfc = NSSelectorFromString(@"sharedSpriteFrameCache");
                        SEL addSfc = NSSelectorFromString(@"addSpriteFramesWithFile:");
                        SEL sfSel = NSSelectorFromString(@"spriteWithSpriteFrameName:");
                        if (sfcCls && spCls && [sfcCls respondsToSelector:shSfc] && [spCls respondsToSelector:sfSel]) {
                            id sfc = ((id (*)(Class, SEL))objc_msgSend)(sfcCls, shSfc);
                            if (sfc && [sfc respondsToSelector:addSfc]) {
                                ((void (*)(id, SEL, NSString *))objc_msgSend)(sfc, addSfc, plistName);
                            }
                            tokSp = ((id (*)(Class, SEL, NSString *))objc_msgSend)(spCls, sfSel, frameName);
                        }
                    }
                    if (tokSp) {
                        SEL csSel = NSSelectorFromString(@"contentSize");
                        SEL scSel = NSSelectorFromString(@"setScale:");
                        SEL tgSel = NSSelectorFromString(@"setTag:");
                        SEL acSel = NSSelectorFromString(@"addChild:z:");
                        SEL visSel = NSSelectorFromString(@"setVisible:");
                        SEL opSel = NSSelectorFromString(@"setOpacity:");
                        if ([tokSp respondsToSelector:csSel] && [tokSp respondsToSelector:scSel]) {
                            CGSize sz = ((CGSize (*)(id, SEL))objc_msgSend)(tokSp, csSel);
                            if (sz.width > 1.0 && sz.height > 1.0) {
                                float fit = 44.0f / (float)fmax(sz.width, sz.height);
                                ((void (*)(id, SEL, float))objc_msgSend)(tokSp, scSel, fit);
                            }
                        }
                        if ([tokSp respondsToSelector:visSel]) {
                            ((void (*)(id, SEL, BOOL))objc_msgSend)(tokSp, visSel, YES);
                        }
                        if ([tokSp respondsToSelector:opSel]) {
                            ((void (*)(id, SEL, uint8_t))objc_msgSend)(tokSp, opSel, 255);
                        }
                        if ([tokSp respondsToSelector:tgSel]) {
                            ((void (*)(id, SEL, NSInteger))objc_msgSend)(tokSp, tgSel, 99145);
                        }
                        if ([cell respondsToSelector:acSel]) {
                            ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(cell, acSel, tokSp, 25);
                        }
                    }
                }
            } @catch (...) {
            }
        } else if (cellType == 2 && name.length == 0) {
            // For ejected mass (cellType == 2), [cellState + 0x40] may hold parentCellId (split or spawn) OR ownerId.
            NSString *ejectSkinPid = nil;
            BOOL matchedUntexturedBot = NO;
            if (ownerId != 0) {
                if (ownerId == sPlayerOwnerId || sPlayerCellIds.find(ownerId) != sPlayerCellIds.end()) {
                    NSString *psid = AgarEquippedSkinIdFromUserSettings() ?: sLastPlayerSkinId;
                    if (psid.length) ejectSkinPid = AgarResolveSkinIdForLookup(psid);
                }
                if (!ejectSkinPid.length) {
                    auto cidIt = sCellIdSkinMap.find(ownerId);
                    if (cidIt != sCellIdSkinMap.end()) {
                        if (!cidIt->second.empty()) {
                            ejectSkinPid = [NSString stringWithUTF8String:cidIt->second.c_str()];
                        } else {
                            matchedUntexturedBot = YES;
                        }
                    } else {
                        auto oidIt = sOwnerSkinMap.find(ownerId);
                        if (oidIt != sOwnerSkinMap.end()) {
                            if (!oidIt->second.empty()) {
                                ejectSkinPid = [NSString stringWithUTF8String:oidIt->second.c_str()];
                            } else {
                                matchedUntexturedBot = YES;
                            }
                        }
                    }
                }
            }
            if (!ejectSkinPid.length && !matchedUntexturedBot) {
                NSString *psid = AgarEquippedSkinIdFromUserSettings() ?: sLastPlayerSkinId;
                if (psid.length && (ownerId == sPlayerOwnerId || ownerId == 0)) {
                    ejectSkinPid = AgarResolveSkinIdForLookup(psid);
                }
            }
            if (ejectSkinPid.length) {
                objc_setAssociatedObject(cell, "agar_cell_skin_id", ejectSkinPid, OBJC_ASSOCIATION_COPY_NONATOMIC);
                AgarApplySkinOutlineColorToCell(cell, ejectSkinPid);
            }
        }
    }
    return cell;
}

static void HookedMaybeSetupSeasonToken(id self, SEL _cmd) {
    if (AgarParityConfig.shared.blockRealServers) return;
    if (sOrigMaybeSetupSeasonToken) ((void (*)(id, SEL))sOrigMaybeSetupSeasonToken)(self, _cmd);
}

static void HookedMaybeSetupAdventureToken(id self, SEL _cmd) {
    if (AgarParityConfig.shared.blockRealServers) return;
    if (sOrigMaybeSetupAdventureToken) ((void (*)(id, SEL))sOrigMaybeSetupAdventureToken)(self, _cmd);
}

static void HookedSetupArenaTokenWithSkinId(id self, SEL _cmd, const std::string *skinIdPtr) {
    if (AgarParityConfig.shared.blockRealServers) {
        if (!self || !AgarIsSafePtr(skinIdPtr) || skinIdPtr->empty()) return;
        Ivar skIv = class_getInstanceVariable([self class], "_skin");
        if (skIv) {
            void *skPtr = *((void **)((uint8_t *)(__bridge void *)self + ivar_getOffset(skIv)));
            if (!AgarIsSafePtr(skPtr)) return; // Guard 0x1003a12d8 null deref when offline skin entry is absent
        }
    }
    if (sOrigSetupArenaTokenWithSkinId) {
        ((void (*)(id, SEL, const std::string *))sOrigSetupArenaTokenWithSkinId)(self, _cmd, skinIdPtr);
    }
}

static void HookedMaybeAddSeasonMultiplier(id self, SEL _cmd) {
    if (AgarParityConfig.shared.blockRealServers) return;
    if (sOrigMaybeAddSeasonMultiplier) ((void (*)(id, SEL))sOrigMaybeAddSeasonMultiplier)(self, _cmd);
}

static void HookedMaybeAddAdvMultiplier(id self, SEL _cmd) {
    if (AgarParityConfig.shared.blockRealServers) return;
    if (sOrigMaybeAddAdvMultiplier) ((void (*)(id, SEL))sOrigMaybeAddAdvMultiplier)(self, _cmd);
}

static void HookedMaybeSetupPowerUpSkin(id self, SEL _cmd) {
    if (AgarParityConfig.shared.blockRealServers) {
        Ivar skIv = class_getInstanceVariable([self class], "_skin");
        if (skIv) {
            void *skPtr = *((void **)((uint8_t *)(__bridge void *)self + ivar_getOffset(skIv)));
            if (!AgarIsSafePtr(skPtr)) return;
        }
    }
    if (sOrigMaybeSetupPowerUpSkin) ((void (*)(id, SEL))sOrigMaybeSetupPowerUpSkin)(self, _cmd);
}

static int HookedCollectibleGetMultiplier(id self, SEL _cmd, const std::string *tokenId) {
    if (AgarParityConfig.shared.blockRealServers) return 1;
    if (sOrigCollectibleGetMultiplier) {
        return ((int (*)(id, SEL, const std::string *))sOrigCollectibleGetMultiplier)(self, _cmd, tokenId);
    }
    return 1;
}

static void HookedCollectibleUpdateSeasonToken(id self, SEL _cmd, uintptr_t argVal) {
    if (AgarParityConfig.shared.blockRealServers) {
        static uint32_t sOfflineSeasonCount = 0;
        uint32_t displayCount = (argVal > 0 && argVal < 100000) ? (uint32_t)argVal : (++sOfflineSeasonCount);
        Ivar labelIv = class_getInstanceVariable([self class], "_countLabel");
        if (!labelIv) labelIv = class_getInstanceVariable([self class], "_collectibleCount");
        id lbl = labelIv ? object_getIvar(self, labelIv) : nil;
        if (lbl && [lbl respondsToSelector:NSSelectorFromString(@"setString:")]) {
            ((void (*)(id, SEL, NSString *))objc_msgSend)(lbl, NSSelectorFromString(@"setString:"),
                [NSString stringWithFormat:@"%u", displayCount]);
        }
        return;
    }
    if (sOrigCollectibleUpdateSeason) {
        ((void (*)(id, SEL, uintptr_t))sOrigCollectibleUpdateSeason)(self, _cmd, argVal);
    }
}

static void HookedCollectibleUpdateAdventureToken(id self, SEL _cmd, uintptr_t argVal) {
    if (AgarParityConfig.shared.blockRealServers) {
        static uint32_t sOfflineAdvCount = 0;
        uint32_t displayCount = (argVal > 0 && argVal < 100000) ? (uint32_t)argVal : (++sOfflineAdvCount);
        Ivar labelIv = class_getInstanceVariable([self class], "_countLabel");
        if (!labelIv) labelIv = class_getInstanceVariable([self class], "_collectibleCount");
        id lbl = labelIv ? object_getIvar(self, labelIv) : nil;
        if (lbl && [lbl respondsToSelector:NSSelectorFromString(@"setString:")]) {
            ((void (*)(id, SEL, NSString *))objc_msgSend)(lbl, NSSelectorFromString(@"setString:"),
                [NSString stringWithFormat:@"%u", displayCount]);
        }
        return;
    }
    if (sOrigCollectibleUpdateAdventure) {
        ((void (*)(id, SEL, uintptr_t))sOrigCollectibleUpdateAdventure)(self, _cmd, argVal);
    }
}

static void HookedSoftBodySetupColor(id self, SEL _cmd) {
    if (sOrigSoftBodySetupColor) {
        ((void (*)(id, SEL))sOrigSoftBodySetupColor)(self, _cmd);
    }
    SEL ctSel = NSSelectorFromString(@"cellType");
    if ([self respondsToSelector:ctSel]) {
        int ct = ((int (*)(id, SEL))objc_msgSend)(self, ctSel);
        if (ct == 5 || ct == 7) {
            Class cCls = [self class];
            uint8_t *cBase = (uint8_t *)(__bridge void *)self;
            uint8_t tr = (ct == 5) ? 255 : 110;
            uint8_t tg = (ct == 5) ? 205 : 210;
            uint8_t tb = (ct == 5) ? 55  : 255;
            for (const char *ivn : {"_color4b", "_initialColor3b", "_parentColor3b", "_realColor", "_displayedColor"}) {
                Ivar iv = class_getInstanceVariable(cCls, ivn);
                if (!iv) continue;
                uint8_t *p = cBase + ivar_getOffset(iv);
                p[0] = tr; p[1] = tg; p[2] = tb;
                if (strcmp(ivn, "_color4b") == 0) p[3] = 255;
            }
            Ivar opIv = class_getInstanceVariable(cCls, "_opacity");
            if (opIv) *(cBase + ivar_getOffset(opIv)) = 255;
            return;
        }
        if (ct != 0 && ct != 2) return; // Never alter virus (1,3,4) colors
    }
    NSString *assocSid = objc_getAssociatedObject(self, "agar_cell_skin_id");
    if (!assocSid.length) {
        NSNumber *cidNum = objc_getAssociatedObject(self, "agar_cell_id");
        if (cidNum && cidNum.unsignedIntValue != 0) {
            auto it = sCellIdSkinMap.find(cidNum.unsignedIntValue);
            if (it != sCellIdSkinMap.end() && !it->second.empty()) {
                assocSid = [NSString stringWithUTF8String:it->second.c_str()];
            }
        }
    }
    if (!assocSid.length) {
        NSNumber *ownerNum = objc_getAssociatedObject(self, "agar_cell_owner_id");
        if (ownerNum && ownerNum.unsignedIntValue != 0) {
            uint32_t oid = ownerNum.unsignedIntValue;
            if (oid == sPlayerOwnerId || sPlayerCellIds.find(oid) != sPlayerCellIds.end()) {
                NSString *psid = AgarEquippedSkinIdFromUserSettings() ?: sLastPlayerSkinId;
                if (psid.length) assocSid = AgarResolveSkinIdForLookup(psid);
            }
            if (!assocSid.length) {
                auto cidIt = sCellIdSkinMap.find(oid);
                if (cidIt != sCellIdSkinMap.end() && !cidIt->second.empty()) {
                    assocSid = [NSString stringWithUTF8String:cidIt->second.c_str()];
                } else {
                    auto oidIt = sOwnerSkinMap.find(oid);
                    if (oidIt != sOwnerSkinMap.end() && !oidIt->second.empty()) {
                        assocSid = [NSString stringWithUTF8String:oidIt->second.c_str()];
                    }
                }
            }
        }
    }
    if (assocSid.length) {
        AgarApplySkinOutlineColorToCell(self, assocSid);
    }
    if ([objc_getAssociatedObject(self, "agar_cell_is_party") boolValue]) {
        Ivar pcIv = class_getInstanceVariable([self class], "_isPartyCell");
        if (pcIv) *((uint8_t *)(__bridge void *)self + ivar_getOffset(pcIv)) = 1;
    }
}

static void HookedSoftBodySetupSkin(id self, SEL _cmd, const std::string *skinIdPtr, BOOL isShopCell) {
    if (sOrigSoftBodySetupSkin) {
        ((void (*)(id, SEL, const std::string *, BOOL))sOrigSoftBodySetupSkin)(self, _cmd, skinIdPtr, isShopCell);
    }
    if (!AgarParityConfig.shared.unlockAllSkins || !AgarIsSafePtr(skinIdPtr) || skinIdPtr->empty()) return;

    @try {
        NSString *rawSid = [NSString stringWithUTF8String:skinIdPtr->c_str()];
        NSString *sid = AgarResolveSkinIdForLookup(rawSid);
        if (!sid.length) return;
        objc_setAssociatedObject(self, "agar_cell_skin_id", sid, OBJC_ASSOCIATION_COPY_NONATOMIC);
        NSNumber *cidNum = objc_getAssociatedObject(self, "agar_cell_id");
        if (cidNum && cidNum.unsignedIntValue != 0) {
            sCellIdSkinMap[cidNum.unsignedIntValue] = std::string(sid.UTF8String);
        }
        NSNumber *ownerNum = objc_getAssociatedObject(self, "agar_cell_owner_id");
        if (ownerNum && ownerNum.unsignedIntValue != 0) {
            sOwnerSkinMap[ownerNum.unsignedIntValue] = std::string(sid.UTF8String);
            if (ownerNum.unsignedIntValue == sPlayerOwnerId) sLastPlayerSkinId = sid;
        } else if (!isShopCell) {
            sLastPlayerSkinId = sid;
        }
        AgarApplySkinOutlineColorToCell(self, sid);

        Class cls = [self class];
        uint8_t *base = (uint8_t *)(__bridge void *)self;
        Ivar edIv = class_getInstanceVariable(cls, "_isSkinEditorCell");
        BOOL isSkinEditor = edIv ? (*(base + ivar_getOffset(edIv)) != 0) : NO;

        NSString *imgName = AgarBundledSkinMap()[sid];
        NSDictionary *lvl3Info = AgarLevel3SkinMap()[sid] ?: AgarLevel3SkinMap()[sid.lowercaseString];
        if ([lvl3Info isKindOfClass:[NSDictionary class]]) {
            objc_setAssociatedObject(self, "agar_cell_lvl3_info", lvl3Info, OBJC_ASSOCIATION_COPY_NONATOMIC);
            if (isShopCell || isSkinEditor) {
                NSString *evo = lvl3Info[@"lvl3"];
                if (evo.length) imgName = evo;
            } else {
                CFTimeInterval now = CACurrentMediaTime();
                NSNumber *untilNum = objc_getAssociatedObject(self, "agar_lvl3_morph_until");
                BOOL wantEvo = (untilNum && now < untilNum.doubleValue);
                NSString *stateKey = wantEvo ? @"lvl3" : @"idle";
                NSString *picked = lvl3Info[stateKey];
                if (picked.length) imgName = picked;
                objc_setAssociatedObject(self, "agar_lvl3_state", stateKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
            }
        }
        if (!imgName.length) return;

        id tex = AgarTextureForFilename(imgName);
        if (!tex) return;
        AgarSetCellTextureClean(self, tex);
        AgarApplySkinOutlineColorToCell(self, sid);
    } @catch (...) {
    }
}

static void HookedSoftBodyDrawSkinTexture(id self, SEL _cmd, const void *verts, const void *texCoords, float scale) {
    if (self && AgarParityConfig.shared.blockRealServers) {
        Class cls = [self class];
        uint8_t *base = (uint8_t *)(__bridge void *)self;
        Ivar skIv = class_getInstanceVariable(cls, "_skin");
        void *skinPtr = skIv ? *((void **)(base + ivar_getOffset(skIv))) : NULL;
        if (!AgarIsSafePtr(skinPtr)) {
            SEL fillSel = NSSelectorFromString(@"drawFillingWithVertices:scale:");
            if ([self respondsToSelector:fillSel]) {
                ((void (*)(id, SEL, const void *, float))objc_msgSend)(self, fillSel, verts, scale);
            }
            return;
        }
    }
    if (sOrigSoftBodyDrawSkinTexture) {
        ((void (*)(id, SEL, const void *, const void *, float))sOrigSoftBodyDrawSkinTexture)(
            self, _cmd, verts, texCoords, scale);
    }
}

static void HookedSoftBodyDrawOutline(id self, SEL _cmd, const void *verts, float scale) {
    float drawScale = scale;
    if (self && AgarParityConfig.shared.blockRealServers) {
        Class cls = [self class];
        uint8_t *base = (uint8_t *)(__bridge void *)self;
        Ivar pcIv = class_getInstanceVariable(cls, "_isPartyCell");
        Ivar edIv = class_getInstanceVariable(cls, "_isSkinEditorCell");
        Ivar texIv = class_getInstanceVariable(cls, "_skinTexture");
        Ivar ctIv = class_getInstanceVariable(cls, "_type");
        Ivar rIv = class_getInstanceVariable(cls, "_radius");
        uint8_t isParty = pcIv ? *(base + ivar_getOffset(pcIv)) : 0;
        uint8_t isEditor = edIv ? *(base + ivar_getOffset(edIv)) : 0;
        id skinTex = texIv ? object_getIvar(self, texIv) : nil;
        int32_t ctype = ctIv ? *(int32_t *)(base + ivar_getOffset(ctIv)) : 0;
        if (!isParty && !isEditor && skinTex != nil && ctype == 0) {
            float rad = rIv ? *(float *)(base + ivar_getOffset(rIv)) : 30.0f;
            float ringBoost = fminf(0.085f, 3.8f / fmaxf(18.0f, rad * scale));
            drawScale = scale * (1.0f + ringBoost);
        }
    }
    if (sOrigSoftBodyDrawOutline) {
        ((void (*)(id, SEL, const void *, float))sOrigSoftBodyDrawOutline)(self, _cmd, verts, drawScale);
    }
}

struct AgarArenaCellDeath {
    uint32_t victimId;
    uint32_t killerId;
};

static void HookedBaseArenaOnCellAbsorption(id self, SEL _cmd, const AgarArenaCellDeath *death) {
    if (sOrigBaseArenaOnCellAbsorption) {
        ((void (*)(id, SEL, const AgarArenaCellDeath *))sOrigBaseArenaOnCellAbsorption)(self, _cmd, death);
    }
    if (!death || !AgarParityConfig.shared.blockRealServers) return;
    uint32_t killer = death->killerId;
    if (killer != 0) {
        if ([NSThread isMainThread]) {
            AgarTriggerLvl3MorphForId(killer);
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                AgarTriggerLvl3MorphForId(killer);
            });
        }
    }
}

} // namespace

// MARK: - ScoreWidget Top Score, Offline Party HUD (Tracker + Leaderboard) & MCScrollView

static void AgarApplyPeakScoreToWidget(id self) {
    if (!self) return;
    if (sPeakScoreEpoch != sOfflineMatchEpoch) {
        sPeakScoreEpoch = sOfflineMatchEpoch;
        sPeakMatchScore = 0;
    }
    Ivar scoreIv = class_getInstanceVariable([self class], "_score");
    Ivar massIv = class_getInstanceVariable([self class], "_currentPlayerMass");
    uint8_t *base = (uint8_t *)(__bridge void *)self;
    if (scoreIv) {
        int32_t *sp = (int32_t *)(base + ivar_getOffset(scoreIv));
        if (*sp > sPeakMatchScore) sPeakMatchScore = *sp;
        *sp = sPeakMatchScore;
    }
    if (massIv) {
        int32_t *mp = (int32_t *)(base + ivar_getOffset(massIv));
        if (*mp > sPeakMatchScore) sPeakMatchScore = *mp;
        *mp = sPeakMatchScore;
    }
}

static void HookedScoreUpdateScore(id self, SEL _cmd, int score) {
    if (sPeakScoreEpoch != sOfflineMatchEpoch) {
        sPeakScoreEpoch = sOfflineMatchEpoch;
        sPeakMatchScore = 0;
    }
    if (score > sPeakMatchScore) sPeakMatchScore = (int32_t)score;
    int topScore = (int)MAX(score, (int)sPeakMatchScore);
    if (sOrigScoreUpdateScore) {
        ((void (*)(id, SEL, int))sOrigScoreUpdateScore)(self, _cmd, topScore);
    }
}

static void HookedScoreShowAndSet(id self, SEL _cmd) {
    AgarApplyPeakScoreToWidget(self);
    if (sOrigScoreShowAndSet) ((void (*)(id, SEL))sOrigScoreShowAndSet)(self, _cmd);
}

static void HookedScoreSetForGameType(id self, SEL _cmd) {
    AgarApplyPeakScoreToWidget(self);
    Ivar gtIv = class_getInstanceVariable([self class], "_gameType");
    int origGt = 0;
    BOOL temporarilyForcedGt = NO;
    if (gtIv) {
        int *gtp = (int *)((uint8_t *)(__bridge void *)self + ivar_getOffset(gtIv));
        origGt = *gtp;
        if (origGt > 7) {
            *gtp = 0;
            temporarilyForcedGt = YES;
        }
    }
    if (sOrigScoreSetForGameType) ((void (*)(id, SEL))sOrigScoreSetForGameType)(self, _cmd);
    if (temporarilyForcedGt && gtIv) {
        *((int *)((uint8_t *)(__bridge void *)self + ivar_getOffset(gtIv))) = origGt;
    }
}

static void AgarUpdateOfflineFriendTracker(id self) {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (!self || !cfg.blockRealServers || !cfg.offlinePartyActive) return;
    @try {
        Ivar axisIv = class_getInstanceVariable([self class], "_axisSizes");
        if (axisIv) {
            CGPoint *ax = (CGPoint *)((uint8_t *)(__bridge void *)self + ivar_getOffset(axisIv));
            if (ax->x <= 1.0 && ax->y <= 1.0) {
                SEL stSel = NSSelectorFromString(@"startTracker");
                if ([self respondsToSelector:stSel]) ((void (*)(id, SEL))objc_msgSend)(self, stSel);
            }
        }
        if (!sLivePlayerTrackAlive || sLivePartyTrackPoints.empty()) {
            SEL hideSel = NSSelectorFromString(@"hide");
            if ([self respondsToSelector:hideSel]) ((void (*)(id, SEL))objc_msgSend)(self, hideSel);
            return;
        }
        float px = sLivePlayerTrackX;
        float py = sLivePlayerTrackY;
        const AgarPartyTrackPoint *best = nullptr;
        float bestD2 = 1e30f;
        for (const auto &pt : sLivePartyTrackPoints) {
            float dx = pt.x - px, dy = pt.y - py;
            float d2 = dx * dx + dy * dy;
            if (d2 < bestD2) {
                bestD2 = d2;
                best = &pt;
            }
        }
        if (!best) return;
        float dist = sqrtf(bestD2);
        if (dist < 220.0f) {
            SEL hideSel = NSSelectorFromString(@"hide");
            if ([self respondsToSelector:hideSel]) ((void (*)(id, SEL))objc_msgSend)(self, hideSel);
            return;
        }
        SEL showSel = NSSelectorFromString(@"show");
        if ([self respondsToSelector:showSel]) ((void (*)(id, SEL))objc_msgSend)(self, showSel);
        if ([self respondsToSelector:NSSelectorFromString(@"setVisible:")]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, NSSelectorFromString(@"setVisible:"), YES);
        }
        if ([self respondsToSelector:NSSelectorFromString(@"setOpacity:")]) {
            ((void (*)(id, SEL, uint8_t))objc_msgSend)(self, NSSelectorFromString(@"setOpacity:"), 255);
        }
        for (const char *arIvName : {"_defaultArrow", "_darkModeArrow"}) {
            Ivar aiv = class_getInstanceVariable([self class], arIvName);
            id arrNode = aiv ? object_getIvar(self, aiv) : nil;
            if (arrNode) {
                if ([arrNode respondsToSelector:NSSelectorFromString(@"setOpacity:")]) {
                    ((void (*)(id, SEL, uint8_t))objc_msgSend)(arrNode, NSSelectorFromString(@"setOpacity:"), 255);
                }
            }
        }

        Ivar fnIv = class_getInstanceVariable([self class], "_friendName");
        id fnLbl = fnIv ? object_getIvar(self, fnIv) : nil;
        if (fnLbl && [fnLbl respondsToSelector:NSSelectorFromString(@"setString:")]) {
            NSString *fname = [NSString stringWithUTF8String:best->name.c_str()] ?: @"Party";
            ((void (*)(id, SEL, NSString *))objc_msgSend)(fnLbl, NSSelectorFromString(@"setString:"), fname);
            if ([fnLbl respondsToSelector:NSSelectorFromString(@"setVisible:")]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(fnLbl, NSSelectorFromString(@"setVisible:"), YES);
            }
        }
        float dy = best->y - py;
        float dx = best->x - px;
        float deg = 180.0f - atan2f(dy, dx) * 57.29577951308232f;
        SEL rotSel = NSSelectorFromString(@"setTargetRotationWithPlayerPosition:andFriendPosition:");
        if ([self respondsToSelector:rotSel]) {
            ((void (*)(id, SEL, CGPoint, CGPoint))objc_msgSend)(
                self, rotSel, CGPointMake(px, py), CGPointMake(best->x, best->y));
        }
        SEL posSel = NSSelectorFromString(@"setPositionOnEllipseWithAngle:");
        if ([self respondsToSelector:posSel]) {
            ((void (*)(id, SEL, float))objc_msgSend)(self, posSel, deg);
        }
        SEL setRotSel = NSSelectorFromString(@"setRotation:");
        if ([self respondsToSelector:setRotSel]) {
            ((void (*)(id, SEL, float))objc_msgSend)(self, setRotSel, deg);
        }
    } @catch (...) {
    }
}

static void HookedFriendDidLoad(id self, SEL _cmd) {
    if (sOrigFriendDidLoad) ((void (*)(id, SEL))sOrigFriendDidLoad)(self, _cmd);
    if (AgarParityConfig.shared.blockRealServers && AgarParityConfig.shared.offlinePartyActive) {
        SEL stSel = NSSelectorFromString(@"startTracker");
        if ([self respondsToSelector:stSel]) ((void (*)(id, SEL))objc_msgSend)(self, stSel);
    }
}

static void HookedFriendTrackClosest(id self, SEL _cmd) {
    if (AgarParityConfig.shared.blockRealServers && AgarParityConfig.shared.offlinePartyActive) {
        AgarUpdateOfflineFriendTracker(self);
        return;
    }
    if (sOrigFriendTrackClosest) ((void (*)(id, SEL))sOrigFriendTrackClosest)(self, _cmd);
}

static void HookedFriendUpdate(id self, SEL _cmd, double dt) {
    if (sOrigFriendUpdate) ((void (*)(id, SEL, double))sOrigFriendUpdate)(self, _cmd, dt);
    if (AgarParityConfig.shared.blockRealServers && AgarParityConfig.shared.offlinePartyActive) {
        AgarUpdateOfflineFriendTracker(self);
    }
}

static NSString *AgarRewriteLeaderboardNameAndCheckParty(NSString *name, BOOL isUser, BOOL *outPartyOutline) {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    NSString *outName = name ?: @"";
    if (sLbPartyEpoch != sOfflineMatchEpoch) {
        sLbPartyEpoch = sOfflineMatchEpoch;
        sLbNameToPartySlot.clear();
    }
    if (outName.length && !isUser) {
        std::string rawKey(outName.UTF8String ?: "");
        auto it = sOrigBotNameToCustom.find(rawKey);
        if (it != sOrigBotNameToCustom.end() && !it->second.empty()) {
            NSString *mapped = [NSString stringWithUTF8String:it->second.c_str()];
            if (mapped.length) outName = mapped;
        } else if (cfg.offlinePartyActive && cfg.partyBotNames.count > 0) {
            auto lit = sLbNameToPartySlot.find(rawKey);
            if (lit != sLbNameToPartySlot.end()) {
                if (lit->second < cfg.partyBotNames.count) {
                    outName = cfg.partyBotNames[lit->second];
                }
            } else if (sLbNameToPartySlot.size() < cfg.partyBotNames.count && ![outName hasPrefix:@"[PARTY]"]) {
                NSUInteger slot = (NSUInteger)sLbNameToPartySlot.size();
                sLbNameToPartySlot[rawKey] = slot;
                outName = cfg.partyBotNames[slot];
            }
        }
    }
    BOOL isParty = NO;
    if (cfg.offlinePartyActive) {
        if (isUser || [outName hasPrefix:@"[PARTY]"]) {
            isParty = YES;
        } else {
            for (NSString *pn in cfg.partyBotNames) {
                if ([outName isEqualToString:pn]) { isParty = YES; break; }
            }
        }
    }
    if (outPartyOutline) *outPartyOutline = isParty;
    return outName;
}

static void HookedLeaderboardSetup(id self, SEL _cmd) {
    if (sOrigLbSetup) ((void (*)(id, SEL))sOrigLbSetup)(self, _cmd);
    if (self && AgarParityConfig.shared.blockRealServers && AgarParityConfig.shared.offlinePartyActive) {
        Ivar doIv = class_getInstanceVariable([self class], "_displayOutline");
        if (doIv) *((uint8_t *)((uint8_t *)(__bridge void *)self + ivar_getOffset(doIv))) = 1;
    }
}

static void HookedLeaderboardSetPlayerFull(id self, SEL _cmd, NSUInteger idx, id pos, NSString *name, NSString *avatarUrl, BOOL showOutline, BOOL isUser) {
    BOOL partyOutline = showOutline;
    if (AgarParityConfig.shared.blockRealServers) {
        if (AgarParityConfig.shared.offlinePartyActive) {
            Ivar doIv = class_getInstanceVariable([self class], "_displayOutline");
            if (doIv) *((uint8_t *)((uint8_t *)(__bridge void *)self + ivar_getOffset(doIv))) = 1;
        }
        name = AgarRewriteLeaderboardNameAndCheckParty(name, isUser, &partyOutline);
        if (isUser || partyOutline) showOutline = YES;
    }
    if (sOrigLbSetPlayerFull) {
        ((void (*)(id, SEL, NSUInteger, id, NSString *, NSString *, BOOL, BOOL))sOrigLbSetPlayerFull)(
            self, _cmd, idx, pos, name, avatarUrl, showOutline, isUser);
    }
}

static void HookedLeaderboardSetPlayerShort(id self, SEL _cmd, NSUInteger idx, id pos, NSString *name, BOOL isUser) {
    BOOL partyOutline = NO;
    if (AgarParityConfig.shared.blockRealServers) {
        if (AgarParityConfig.shared.offlinePartyActive) {
            Ivar doIv = class_getInstanceVariable([self class], "_displayOutline");
            if (doIv) *((uint8_t *)((uint8_t *)(__bridge void *)self + ivar_getOffset(doIv))) = 1;
        }
        name = AgarRewriteLeaderboardNameAndCheckParty(name, isUser, &partyOutline);
    }
    if (AgarParityConfig.shared.offlinePartyActive && partyOutline && sOrigLbSetPlayerFull &&
        [self respondsToSelector:NSSelectorFromString(@"setPlayerAtIndex:position:name:avatarUrl:showOutline:isUser:")]) {
        ((void (*)(id, SEL, NSUInteger, id, NSString *, NSString *, BOOL, BOOL))sOrigLbSetPlayerFull)(
            self,
            NSSelectorFromString(@"setPlayerAtIndex:position:name:avatarUrl:showOutline:isUser:"),
            idx, pos, name, nil, YES, isUser);
        return;
    }
    if (sOrigLbSetPlayerShort) {
        ((void (*)(id, SEL, NSUInteger, id, NSString *, BOOL))sOrigLbSetPlayerShort)(self, _cmd, idx, pos, name, isUser);
    }
}

static void HookedHlpSetupDisplay(id self, SEL _cmd, BOOL displayAvatar, BOOL displayOutline) {
    if (AgarParityConfig.shared.blockRealServers && AgarParityConfig.shared.offlinePartyActive) {
        displayOutline = YES;
    }
    if (sOrigHlpSetupDisplay) {
        ((void (*)(id, SEL, BOOL, BOOL))sOrigHlpSetupDisplay)(self, _cmd, displayAvatar, displayOutline);
    }
}

static void AgarForceHlpOutlineVisible(id self, BOOL show) {
    if (!self || !AgarParityConfig.shared.blockRealServers || !AgarParityConfig.shared.offlinePartyActive) return;
    Ivar doIv = class_getInstanceVariable([self class], "_displayOutline");
    if (doIv) *((uint8_t *)((uint8_t *)(__bridge void *)self + ivar_getOffset(doIv))) = 1;
    Ivar outIv = class_getInstanceVariable([self class], "_outlineSprite");
    id outSp = outIv ? object_getIvar(self, outIv) : nil;
    if (outSp && [outSp respondsToSelector:NSSelectorFromString(@"setVisible:")]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(outSp, NSSelectorFromString(@"setVisible:"), show);
    }
}

static BOOL HookedHlpSetAvatar(id self, SEL _cmd, NSString *avatarUrl, BOOL showOutline) {
    BOOL res = YES;
    if (sOrigHlpSetAvatar) {
        res = ((BOOL (*)(id, SEL, NSString *, BOOL))sOrigHlpSetAvatar)(self, _cmd, avatarUrl, showOutline);
    }
    AgarForceHlpOutlineVisible(self, showOutline);
    return res;
}

static BOOL HookedHlpSetFull(id self, SEL _cmd, id pos, NSString *name, NSString *avatarUrl, BOOL showOutline, BOOL isUser) {
    if (AgarParityConfig.shared.blockRealServers && AgarParityConfig.shared.offlinePartyActive) {
        if (isUser || [name hasPrefix:@"[PARTY]"]) showOutline = YES;
    }
    BOOL res = YES;
    if (sOrigHlpSetFull) {
        res = ((BOOL (*)(id, SEL, id, NSString *, NSString *, BOOL, BOOL))sOrigHlpSetFull)(
            self, _cmd, pos, name, avatarUrl, showOutline, isUser);
    }
    AgarForceHlpOutlineVisible(self, showOutline);
    return res;
}

static void AgarTuneScrollViewPhysics(id sv) {
    if (!sv) return;
    @try {
        Class cls = [sv class];
        uint8_t *base = (uint8_t *)(__bridge void *)sv;
        Ivar fIv = class_getInstanceVariable(cls, "_friction");
        if (fIv) {
            double *fp = (double *)(base + ivar_getOffset(fIv));
            if (*fp > 2.5 && *fp < 50000.0) *fp = 2.2;
        }
        Ivar dfIv = class_getInstanceVariable(cls, "_dragForce");
        if (dfIv) {
            double *df = (double *)(base + ivar_getOffset(dfIv));
            if (*df >= 0.0 && *df < 12.0) *df = 12.0;
        }
        Ivar ttIv = class_getInstanceVariable(cls, "_tapTolerance");
        if (ttIv) {
            double *tt = (double *)(base + ivar_getOffset(ttIv));
            if (*tt > 2.5) *tt = 2.0;
        }
        SEL showBarSel = NSSelectorFromString(@"setShowScrollBar:");
        if ([sv respondsToSelector:showBarSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(sv, showBarSel, YES);
        }
    } @catch (...) {
    }
}

static void HookedMCScrollDidLoad(id self, SEL _cmd) {
    if (sOrigMCScrollDidLoad) ((void (*)(id, SEL))sOrigMCScrollDidLoad)(self, _cmd);
    AgarTuneScrollViewPhysics(self);
}

static void HookedMCScrollOnEnter(id self, SEL _cmd) {
    if (sOrigMCScrollOnEnter) ((void (*)(id, SEL))sOrigMCScrollOnEnter)(self, _cmd);
    AgarTuneScrollViewPhysics(self);
}

static void HookedMCScrollRebuild(id self, SEL _cmd) {
    if (sOrigMCScrollRebuild) ((void (*)(id, SEL))sOrigMCScrollRebuild)(self, _cmd);
    AgarTuneScrollViewPhysics(self);
}

static void HookedMCScrollSetFriction(id self, SEL _cmd, double friction) {
    double tuned = (friction > 2.5) ? 2.2 : friction;
    if (sOrigMCScrollSetFriction) {
        ((void (*)(id, SEL, double))sOrigMCScrollSetFriction)(self, _cmd, tuned);
    }
}

static void HookedMCScrollSetDragForce(id self, SEL _cmd, double dragForce) {
    double tuned = (dragForce < 12.0) ? 12.0 : dragForce;
    if (sOrigMCScrollSetDragForce) {
        ((void (*)(id, SEL, double))sOrigMCScrollSetDragForce)(self, _cmd, tuned);
    }
}

static void HookedMCScrollSetTapTolerance(id self, SEL _cmd, double tapTol) {
    double tuned = (tapTol > 2.5) ? 2.0 : tapTol;
    if (sOrigMCScrollSetTapTolerance) {
        ((void (*)(id, SEL, double))sOrigMCScrollSetTapTolerance)(self, _cmd, tuned);
    }
}

static void HookedMCScrollTouchMoved(id self, SEL _cmd, id touch, id event) {
    AgarTuneScrollViewPhysics(self);
    if (sOrigMCScrollTouchMoved) {
        ((void (*)(id, SEL, id, id))sOrigMCScrollTouchMoved)(self, _cmd, touch, event);
    }
}

static void HookedMCScrollTouchEnded(id self, SEL _cmd, id touch, id event) {
    AgarTuneScrollViewPhysics(self);
    if (sOrigMCScrollTouchEnded) {
        ((void (*)(id, SEL, id, id))sOrigMCScrollTouchEnded)(self, _cmd, touch, event);
    }
}

// MARK: - Floating Mod Menu UI

@interface AgarModMenuController : NSObject <UITextFieldDelegate>
@property (nonatomic, strong) UIButton *floatingButton;
@property (nonatomic, strong) UIButton *macroButton;
@property (nonatomic, assign) BOOL macroButtonUserPositioned;
@property (nonatomic, strong) NSTimer *macroFireTimer;
@property (nonatomic, strong) NSTimer *hudVisibilityTimer;
@property (nonatomic, strong) UIView *partyBotsBar;
@property (nonatomic, strong) UILabel *partyBotsBarLabel;
@property (nonatomic, strong) UILabel *levelBadgeLabel;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UILabel *headerTitleLabel;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, strong) UILabel *playerMassLabel;
@property (nonatomic, strong) UILabel *botMassLabel;
@property (nonatomic, strong) UILabel *botCountLabel;
@property (nonatomic, strong) UILabel *zoomLabel;
@property (nonatomic, strong) UILabel *burstLabel;
@property (nonatomic, strong) UILabel *intervalLabel;
@property (nonatomic, strong) UILabel *serverStatusLabel;
@property (nonatomic, strong) UITextField *hostField;
@property (nonatomic, strong) UITextField *portField;
@property (nonatomic, strong) UITextField *nickField;
@property (nonatomic, strong) UITextField *partyField;
@property (nonatomic, strong) NSTimer *statusTimer;
+ (instancetype)shared;
- (void)attachIfNeeded;
- (void)updateMacroButtonVisibility;
@end

@implementation AgarModMenuController

+ (instancetype)shared {
    static AgarModMenuController *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AgarModMenuController alloc] init];
    });
    return instance;
}

- (UIWindow *)activeKeyWindow {
    UIApplication *app = [UIApplication sharedApplication];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in app.connectedScenes) {
            if (scene.activationState != UISceneActivationStateForegroundActive) continue;
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) return w;
            }
            if (ws.windows.firstObject) return ws.windows.firstObject;
        }
    }
    return app.keyWindow ?: app.windows.firstObject;
}

static void AgarHideBlockingUIViewsIn(UIView *container, CGRect winBounds, UIView *selfBtn, UIView *selfBackdrop, int depth) {
    if (!container || depth > 3) return;
    for (UIView *sub in container.subviews) {
        if (sub == selfBtn || sub == selfBackdrop) continue;
        NSString *cls = NSStringFromClass([sub class]);
        if ([cls containsString:@"CCGLView"] || [cls containsString:@"CCEAGLView"] || [cls containsString:@"MTKView"]) continue;

        if (!sub.hidden && sub.alpha > 0.05) {
            CGRect f = sub.frame;
            BOOL big = (f.size.width >= winBounds.size.width * 0.80 && f.size.height >= winBounds.size.height * 0.80);
            if (big && ([sub isKindOfClass:[UIImageView class]] || [cls containsString:@"Splash"] || [cls containsString:@"Launch"])) {
                sub.hidden = YES;
            }
        }
        AgarHideBlockingUIViewsIn(sub, winBounds, selfBtn, selfBackdrop, depth + 1);
    }
}

static void AgarHideBlockingCCNodesRecursive(id node, int depth) {
    if (!node || depth > 4) return;
    NSString *cls = NSStringFromClass([node class]);
    if ([cls isEqualToString:@"MenuLoadingView"] ||
        [cls isEqualToString:@"MenuLoginView"] ||
        [cls isEqualToString:@"LoadingWidget"]) {
        SEL visSel = NSSelectorFromString(@"setVisible:");
        if ([node respondsToSelector:visSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(node, visSel, NO);
        }
    }
    SEL chSel = NSSelectorFromString(@"children");
    if ([node respondsToSelector:chSel]) {
        id ch = ((id (*)(id, SEL))objc_msgSend)(node, chSel);
        if ([ch isKindOfClass:[NSArray class]]) {
            for (id child in (NSArray *)ch) {
                AgarHideBlockingCCNodesRecursive(child, depth + 1);
            }
        }
    }
}

static id AgarGetCCDirector(void) {
    Class dirCls = NSClassFromString(@"CCDirector");
    SEL sharedSel = NSSelectorFromString(@"sharedDirector");
    if (dirCls && [dirCls respondsToSelector:sharedSel]) {
        return ((id (*)(id, SEL))objc_msgSend)(dirCls, sharedSel);
    }
    return nil;
}

static void AgarClearBlockingOverlays(UIWindow *win, UIView *selfBtn, UIView *selfBackdrop) {
    id dir = AgarGetCCDirector();
    if (dir) {
        SEL pausedSel = NSSelectorFromString(@"isPaused");
        SEL resumeSel = NSSelectorFromString(@"resume");
        if ([dir respondsToSelector:pausedSel] && ((BOOL (*)(id, SEL))objc_msgSend)(dir, pausedSel)) {
            if ([dir respondsToSelector:resumeSel]) ((void (*)(id, SEL))objc_msgSend)(dir, resumeSel);
        }
        SEL animSel = NSSelectorFromString(@"isAnimating");
        SEL startSel = NSSelectorFromString(@"startAnimation");
        if ([dir respondsToSelector:animSel] && !((BOOL (*)(id, SEL))objc_msgSend)(dir, animSel)) {
            if ([dir respondsToSelector:startSel]) ((void (*)(id, SEL))objc_msgSend)(dir, startSel);
        }
        SEL sceneSel = NSSelectorFromString(@"runningScene");
        if ([dir respondsToSelector:sceneSel]) {
            id scene = ((id (*)(id, SEL))objc_msgSend)(dir, sceneSel);
            AgarHideBlockingCCNodesRecursive(scene, 0);
        }
    }
    if (win) {
        CGRect wb = win.bounds;
        AgarHideBlockingUIViewsIn(win, wb, selfBtn, selfBackdrop, 0);
        UIViewController *rvc = win.rootViewController;
        if (rvc) {
            AgarHideBlockingUIViewsIn(rvc.view, wb, selfBtn, selfBackdrop, 0);
            if ([rvc isKindOfClass:[UINavigationController class]]) {
                UIViewController *topVC = ((UINavigationController *)rvc).topViewController;
                if (topVC) AgarHideBlockingUIViewsIn(topVC.view, wb, selfBtn, selfBackdrop, 0);
            }
        }
    }
}

static CGFloat AgarHudUiScale(CGSize size) {
    CGFloat w = MAX(size.width, 1.0);
    CGFloat h = MAX(size.height, 1.0);
    BOOL isPhone = (UI_USER_INTERFACE_IDIOM() != UIUserInterfaceIdiomPad);
    CGFloat s = isPhone ? MIN(h / 320.0, w / 480.0) : (h / 400.0);
    return MAX(0.5, s);
}

static CGRect AgarDefaultMacroButtonFrame(UIWindow *win) {
    CGFloat s = AgarHudUiScale(win.bounds.size);
    CGFloat side = 65.0 * s;
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) safe = win.safeAreaInsets;
    CGFloat lead = MAX(0.0, safe.left - 6.0);
    CGFloat trail = MAX(0.0, safe.right - 6.0);
    CGFloat sceneW = MAX(1.0, win.bounds.size.width - lead - trail);
    CGFloat cx = lead + sceneW * 0.863 - side * 1.05;
    CGFloat cy = (win.bounds.size.height - 40.0 * s) - side * 1.10;
    return CGRectMake(cx - side * 0.5, cy - side * 0.5, side, side);
}

- (void)attachIfNeeded {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = [self activeKeyWindow];
        if (!win) return;

        if (!self.floatingButton) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.frame = CGRectMake(18, 90, 50, 50);
            btn.backgroundColor = [UIColor clearColor];
            btn.layer.borderWidth = 0.0;
            btn.layer.cornerRadius = 0.0;
            NSString *modHeic = [[NSBundle mainBundle] pathForResource:@"AgarModMenuBtn" ofType:@"heic"];
            UIImage *modImg = modHeic.length ? [UIImage imageWithContentsOfFile:modHeic] : [UIImage imageNamed:@"AgarModMenuBtn.heic"];
            if (modImg) {
                [btn setImage:modImg forState:UIControlStateNormal];
                btn.imageView.contentMode = UIViewContentModeScaleAspectFit;
                btn.adjustsImageWhenHighlighted = YES;
            } else {
                btn.layer.cornerRadius = 25;
                btn.layer.borderWidth = 2.0;
                btn.layer.borderColor = [UIColor colorWithRed:0.0 green:1.0 blue:0.0 alpha:1.0].CGColor;
                btn.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.75];
                btn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
                [btn setTitle:@"MOD" forState:UIControlStateNormal];
                [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            }
            btn.layer.zPosition = 99999;

            [btn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
            [btn addGestureRecognizer:pan];
            self.floatingButton = btn;
        }

        if (!self.macroButton) {
            UIButton *mbtn = [UIButton buttonWithType:UIButtonTypeCustom];
            mbtn.frame = AgarDefaultMacroButtonFrame(win);
            mbtn.backgroundColor = [UIColor clearColor];
            mbtn.layer.borderWidth = 0.0;
            mbtn.layer.cornerRadius = 0.0;
            NSString *heicPath = [[NSBundle mainBundle] pathForResource:@"AgarMacroButton" ofType:@"heic"];
            UIImage *macroImg = heicPath.length ? [UIImage imageWithContentsOfFile:heicPath] : [UIImage imageNamed:@"AgarMacroButton.heic"];
            if (macroImg) {
                [mbtn setImage:macroImg forState:UIControlStateNormal];
                mbtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
                mbtn.adjustsImageWhenHighlighted = NO;
            } else {
                mbtn.layer.cornerRadius = mbtn.frame.size.width * 0.5;
                mbtn.layer.borderWidth = 2.0;
                mbtn.layer.borderColor = [UIColor colorWithRed:0.20 green:0.88 blue:0.55 alpha:0.95].CGColor;
                mbtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.14 blue:0.10 alpha:0.82];
                mbtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
                [mbtn setTitle:@"MACRO" forState:UIControlStateNormal];
                [mbtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            }
            mbtn.exclusiveTouch = NO;
            mbtn.layer.zPosition = 99998;
            mbtn.hidden = YES;

            [mbtn addTarget:self action:@selector(onMacroButtonDown) forControlEvents:UIControlEventTouchDown];
            [mbtn addTarget:self
                     action:@selector(onMacroButtonUp)
           forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];
            UIPanGestureRecognizer *mpan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleMacroDrag:)];
            [mbtn addGestureRecognizer:mpan];
            self.macroButton = mbtn;
        }

        if (self.macroButton.superview != win) {
            [win addSubview:self.macroButton];
        }
        if (!self.macroButtonUserPositioned) {
            self.macroButton.frame = AgarDefaultMacroButtonFrame(win);
        }

        if (self.floatingButton.superview != win) {
            [win addSubview:self.floatingButton];
        }
        if (!self.partyBotsBar) {
            UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(CGRectGetMidX(win.bounds) - 145.0,
                                                                   win.bounds.size.height - 62.0,
                                                                   290.0,
                                                                   38.0)];
            bar.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.82];
            bar.layer.borderWidth = 1.5;
            bar.layer.borderColor = [UIColor colorWithRed:0.0 green:1.0 blue:0.0 alpha:1.0].CGColor;
            bar.layer.cornerRadius = 8.0;
            bar.layer.zPosition = 99997;
            bar.hidden = YES;

            UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 0, 128, 38)];
            lbl.font = [self xelahotFont:13];
            lbl.textColor = [UIColor whiteColor];
            [bar addSubview:lbl];
            self.partyBotsBarLabel = lbl;

            UIButton *addBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            addBtn.frame = CGRectMake(140, 5, 76, 28);
            addBtn.backgroundColor = [UIColor colorWithRed:0.0 green:0.55 blue:0.18 alpha:0.95];
            addBtn.layer.cornerRadius = 5.0;
            addBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
            [addBtn setTitle:@"+ Add Bot" forState:UIControlStateNormal];
            [addBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            [addBtn addTarget:self action:@selector(onAddPartyBot) forControlEvents:UIControlEventTouchUpInside];
            [bar addSubview:addBtn];

            UIButton *remBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            remBtn.frame = CGRectMake(222, 5, 60, 28);
            remBtn.backgroundColor = [UIColor colorWithRed:0.55 green:0.15 blue:0.15 alpha:0.95];
            remBtn.layer.cornerRadius = 5.0;
            remBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
            [remBtn setTitle:@"- Bot" forState:UIControlStateNormal];
            [remBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            [remBtn addTarget:self action:@selector(onRemovePartyBot) forControlEvents:UIControlEventTouchUpInside];
            [bar addSubview:remBtn];

            self.partyBotsBar = bar;
        }
        if (self.partyBotsBar.superview != win) {
            [win addSubview:self.partyBotsBar];
        }
        [win bringSubviewToFront:self.macroButton];
        [win bringSubviewToFront:self.partyBotsBar];
        if (self.panelView && self.panelView.superview == win) {
            [win bringSubviewToFront:self.panelView];
        }
        [win bringSubviewToFront:self.floatingButton];
        if (!self.hudVisibilityTimer) {
            self.hudVisibilityTimer = [NSTimer scheduledTimerWithTimeInterval:0.35
                                                                       target:self
                                                                     selector:@selector(updateMacroButtonVisibility)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
        [self updateMacroButtonVisibility];
        AgarClearBlockingOverlays(win, self.floatingButton, self.panelView);
    });
}

- (void)handleDrag:(UIPanGestureRecognizer *)pan {
    UIWindow *win = self.floatingButton.window;
    if (!win) return;
    CGPoint delta = [pan translationInView:win];
    CGPoint center = CGPointMake(self.floatingButton.center.x + delta.x,
                                 self.floatingButton.center.y + delta.y);
    CGRect bounds = win.bounds;
    center.x = MAX(28, MIN(bounds.size.width - 28, center.x));
    center.y = MAX(48, MIN(bounds.size.height - 28, center.y));
    self.floatingButton.center = center;
    [pan setTranslation:CGPointZero inView:win];
}

- (void)handlePanelDrag:(UIPanGestureRecognizer *)pan {
    UIWindow *win = self.panelView.window;
    if (!win) return;
    CGPoint delta = [pan translationInView:win];
    CGPoint center = CGPointMake(self.panelView.center.x + delta.x,
                                 self.panelView.center.y + delta.y);
    CGRect bounds = win.bounds;
    CGFloat halfW = self.panelView.bounds.size.width * 0.5;
    CGFloat halfH = self.panelView.bounds.size.height * 0.5;
    center.x = MAX(halfW + 4.0, MIN(bounds.size.width - halfW - 4.0, center.x));
    center.y = MAX(halfH + 16.0, MIN(bounds.size.height - halfH - 4.0, center.y));
    self.panelView.center = center;
    [pan setTranslation:CGPointZero inView:win];
}

- (void)handleMacroDrag:(UIPanGestureRecognizer *)pan {
    UIWindow *win = self.macroButton.window;
    if (!win) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        [self onMacroButtonUp];
    }
    CGPoint delta = [pan translationInView:win];
    CGPoint center = CGPointMake(self.macroButton.center.x + delta.x,
                                 self.macroButton.center.y + delta.y);
    CGRect bounds = win.bounds;
    CGFloat half = self.macroButton.bounds.size.width * 0.5;
    center.x = MAX(half, MIN(bounds.size.width - half, center.x));
    center.y = MAX(MAX(48.0, half), MIN(bounds.size.height - half, center.y));
    self.macroButton.center = center;
    self.macroButtonUserPositioned = YES;
    [pan setTranslation:CGPointZero inView:win];
}

- (void)onMacroFireTick:(NSTimer *)timer {
    (void)timer;
    if (!AgarParityConfig.shared.macroEnabled || self.macroButton.hidden) {
        [self onMacroButtonUp];
        return;
    }
    AgarFireMacroEjectOnce([self currentGameStateMachine]);
}

- (void)onMacroButtonDown {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (!cfg.macroEnabled) return;
    [UIView animateWithDuration:0.08 animations:^{
        self.macroButton.transform = CGAffineTransformMakeScale(1.15, 1.15);
        self.macroButton.alpha = 0.65;
    }];
    AgarFireMacroEjectOnce([self currentGameStateMachine]);

    [self.macroFireTimer invalidate];
    NSTimeInterval interval = MAX(14, MIN(cfg.macroIntervalMs, 250)) / 1000.0;
    self.macroFireTimer = [NSTimer scheduledTimerWithTimeInterval:interval
                                                            target:self
                                                          selector:@selector(onMacroFireTick:)
                                                          userInfo:nil
                                                           repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.macroFireTimer forMode:NSRunLoopCommonModes];
}

- (void)onMacroButtonUp {
    [self.macroFireTimer invalidate];
    self.macroFireTimer = nil;
    [UIView animateWithDuration:0.08 animations:^{
        self.macroButton.transform = CGAffineTransformIdentity;
        self.macroButton.alpha = 1.0;
    }];
}

- (void)updateMacroButtonVisibility {
    BOOL inArena = NO;
    BOOL inPartyMenu = NO;
    id sm = [self currentGameStateMachine];
    SEL topSel = NSSelectorFromString(@"currentStateInstance");
    if (sm && [sm respondsToSelector:topSel]) {
        id inst = ((id (*)(id, SEL))objc_msgSend)(sm, topSel);
        NSString *cname = inst ? NSStringFromClass([inst class]) : @"";
        if ([cname containsString:@"ArenaState"]) {
            inArena = YES;
        }
        if ([cname isEqualToString:@"MenuPartyMode"]) {
            inPartyMenu = YES;
        }
    }
    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (self.macroButton) {
        BOOL showMacro = (inArena && cfg.macroEnabled);
        if (!showMacro && self.macroFireTimer) {
            [self onMacroButtonUp];
        }
        self.macroButton.hidden = !showMacro;

        if (showMacro && !self.macroButtonUserPositioned && self.macroButton.window) {
            CGRect targetFrame = AgarDefaultMacroButtonFrame(self.macroButton.window);
            if (fabs(self.macroButton.frame.origin.x - targetFrame.origin.x) > 2.0 ||
                fabs(self.macroButton.frame.origin.y - targetFrame.origin.y) > 2.0 ||
                fabs(self.macroButton.frame.size.width - targetFrame.size.width) > 2.0) {
                self.macroButton.frame = targetFrame;
            }
        }
    }
    if (self.partyBotsBar && self.partyBotsBar.window) {
        BOOL showPartyBar = (inPartyMenu && cfg.blockRealServers && cfg.offlinePartyActive);
        self.partyBotsBar.hidden = !showPartyBar;
        if (showPartyBar) {
            self.partyBotsBar.frame = CGRectMake(CGRectGetMidX(self.partyBotsBar.window.bounds) - 145.0,
                                                 self.partyBotsBar.window.bounds.size.height - 62.0,
                                                 290.0,
                                                 38.0);
            self.partyBotsBarLabel.text = [NSString stringWithFormat:@"Party Bots: %lu/10",
                                           (unsigned long)cfg.partyBotNames.count];
            [self.partyBotsBar.window bringSubviewToFront:self.partyBotsBar];
        }
    }
}

- (void)togglePanel {
    if (self.panelView && !self.panelView.hidden) {
        [self closePanel];
    } else {
        [self openPanel];
    }
}

- (void)closePanel {
    [self.panelView endEditing:YES];
    [self.statusTimer invalidate];
    self.statusTimer = nil;
    [AgarParityConfig.shared save];
    [UIView animateWithDuration:0.30 animations:^{
        self.panelView.alpha = 0.0;
    } completion:^(BOOL finished) {
        (void)finished;
        self.panelView.hidden = YES;
    }];
    [self updateMacroButtonVisibility];
}

- (void)openPanel {
    UIWindow *win = [self activeKeyWindow];
    if (!win) return;

    if (!self.panelView) {
        [self buildXelahotPanelInWindow:win];
    }
    if (self.panelView.superview != win) {
        [win addSubview:self.panelView];
    }
    if (self.panelView.center.x < 40 || self.panelView.center.y < 40 ||
        self.panelView.center.x > win.bounds.size.width - 20 || self.panelView.center.y > win.bounds.size.height - 20) {
        self.panelView.center = CGPointMake(CGRectGetMidX(win.bounds), CGRectGetMidY(win.bounds));
    }
    [self goToPage:(self.currentPage >= 1 ? self.currentPage : 1)];
    self.panelView.hidden = NO;
    [win bringSubviewToFront:self.panelView];
    [win bringSubviewToFront:self.floatingButton];
    [UIView animateWithDuration:0.30 animations:^{
        self.panelView.alpha = 1.0;
    }];
    [self updateMacroButtonVisibility];

    [self refreshServerStatus];
    [self.statusTimer invalidate];
    self.statusTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                        target:self
                                                      selector:@selector(refreshServerStatus)
                                                      userInfo:nil
                                                       repeats:YES];
}

- (UIToolbar *)keyboardToolbar {
    UIToolbar *tb = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 40)];
    tb.barStyle = UIBarStyleBlack;
    UIBarButtonItem *flex = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissKeyboard)];
    tb.items = @[flex, done];
    return tb;
}

- (void)dismissKeyboard {
    [self.panelView endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (UIFont *)xelahotFont:(CGFloat)size {
    UIFont *f = [UIFont fontWithName:@"AppleSDGothicNeo-Light" size:size];
    return f ?: [UIFont systemFontOfSize:size weight:UIFontWeightLight];
}

- (void)showInfoAlert:(NSString *)desc {
    UIWindow *win = [self activeKeyWindow];
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    if (!vc) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Description :" message:desc preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)onXelahotInfoTap:(UIButton *)sender {
    NSString *desc = objc_getAssociatedObject(sender, "agar_desc");
    if (desc.length) [self showInfoAlert:desc];
}

- (void)onXelahotToggleTap:(UITapGestureRecognizer *)tap {
    UIView *row = tap.view;
    if (!row) return;
    BOOL (^getter)(void) = objc_getAssociatedObject(row, "agar_getter");
    void (^setter)(BOOL) = objc_getAssociatedObject(row, "agar_setter");
    if (!getter || !setter) return;
    BOOL next = !getter();
    setter(next);
    row.backgroundColor = next ? [UIColor colorWithRed:0.35 green:0.35 blue:0.35 alpha:0.75] : [UIColor clearColor];
}

- (void)onXelahotPageTap:(UITapGestureRecognizer *)tap {
    NSNumber *pg = objc_getAssociatedObject(tap.view, "agar_page");
    if (pg) [self goToPage:pg.integerValue];
}

- (void)onBackButton {
    [self goToPage:1];
}

- (UIView *)xelahotToggleRow:(NSString *)title
                         desc:(NSString *)desc
                        isOn:(BOOL)isOn
                      getter:(BOOL (^)(void))getter
                      setter:(void (^)(BOOL))setter
                           y:(CGFloat)y {
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, y, 200, 40)];
    row.backgroundColor = isOn ? [UIColor colorWithRed:0.35 green:0.35 blue:0.35 alpha:0.75] : [UIColor clearColor];
    row.layer.borderColor = [UIColor whiteColor].CGColor;
    row.layer.borderWidth = 0.5;

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 0, 154, 40)];
    lbl.text = title;
    lbl.font = [self xelahotFont:15];
    lbl.textColor = [UIColor whiteColor];
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [row addSubview:lbl];

    UIButton *infoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    infoBtn.frame = CGRectMake(166, 0, 30, 40);
    UIImage *infoImg = nil;
    if (@available(iOS 13.0, *)) infoImg = [UIImage systemImageNamed:@"info.circle"];
    if (infoImg) {
        [infoBtn setImage:infoImg forState:UIControlStateNormal];
        infoBtn.tintColor = [UIColor whiteColor];
    } else {
        [infoBtn setTitle:@"i" forState:UIControlStateNormal];
        [infoBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
    objc_setAssociatedObject(infoBtn, "agar_desc", desc, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [infoBtn addTarget:self action:@selector(onXelahotInfoTap:) forControlEvents:UIControlEventTouchUpInside];
    [row addSubview:infoBtn];

    objc_setAssociatedObject(row, "agar_getter", getter, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(row, "agar_setter", setter, OBJC_ASSOCIATION_COPY_NONATOMIC);
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onXelahotToggleTap:)];
    [row addGestureRecognizer:tap];
    return row;
}

- (UIView *)xelahotPageRow:(NSString *)title targetPage:(NSInteger)page y:(CGFloat)y {
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, y, 200, 40)];
    row.backgroundColor = [UIColor clearColor];
    row.layer.borderColor = [UIColor whiteColor].CGColor;
    row.layer.borderWidth = 0.5;

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 0, 155, 40)];
    lbl.text = title;
    lbl.font = [self xelahotFont:15];
    lbl.textColor = [UIColor whiteColor];
    [row addSubview:lbl];

    UILabel *chev = [[UILabel alloc] initWithFrame:CGRectMake(170, 10, 20, 20)];
    chev.text = @"›";
    chev.font = [UIFont boldSystemFontOfSize:19];
    chev.textColor = [UIColor whiteColor];
    chev.textAlignment = NSTextAlignmentCenter;
    [row addSubview:chev];

    objc_setAssociatedObject(row, "agar_page", @(page), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onXelahotPageTap:)];
    [row addGestureRecognizer:tap];
    return row;
}

- (UIView *)xelahotSliderRow:(NSString *)title
                        desc:(NSString *)desc
                         min:(double)minVal
                         max:(double)maxVal
                       value:(double)curVal
                  valueLabel:(UILabel * __strong *)outLabel
                      action:(SEL)action
                           y:(CGFloat)y {
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, y, 200, 60)];
    row.backgroundColor = [UIColor clearColor];
    row.layer.borderColor = [UIColor whiteColor].CGColor;
    row.layer.borderWidth = 0.5;

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 0, 160, 32)];
    lbl.text = title;
    lbl.font = [self xelahotFont:15];
    lbl.textColor = [UIColor whiteColor];
    [row addSubview:lbl];

    UIButton *infoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    infoBtn.frame = CGRectMake(168, 4, 24, 24);
    UIImage *infoImg = nil;
    if (@available(iOS 13.0, *)) infoImg = [UIImage systemImageNamed:@"info.circle"];
    if (infoImg) {
        [infoBtn setImage:infoImg forState:UIControlStateNormal];
        infoBtn.tintColor = [UIColor whiteColor];
    } else {
        [infoBtn setTitle:@"i" forState:UIControlStateNormal];
        [infoBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
    objc_setAssociatedObject(infoBtn, "agar_desc", desc, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [infoBtn addTarget:self action:@selector(onXelahotInfoTap:) forControlEvents:UIControlEventTouchUpInside];
    [row addSubview:infoBtn];

    UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(10, 30, 110, 22)];
    slider.minimumValue = (float)minVal;
    slider.maximumValue = (float)maxVal;
    slider.value = (float)curVal;
    slider.minimumTrackTintColor = [UIColor whiteColor];
    slider.maximumTrackTintColor = [UIColor whiteColor];
    [slider addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [row addSubview:slider];

    UILabel *valLbl = [[UILabel alloc] initWithFrame:CGRectMake(125, 30, 68, 22)];
    valLbl.font = [self xelahotFont:14];
    valLbl.textColor = [UIColor whiteColor];
    valLbl.adjustsFontSizeToFitWidth = YES;
    valLbl.minimumScaleFactor = 0.6;
    [row addSubview:valLbl];
    if (outLabel) *outLabel = valLbl;

    return row;
}

- (UIView *)xelahotTextfieldRow:(NSString *)title
                           desc:(NSString *)desc
                           text:(NSString *)text
                       keyboard:(UIKeyboardType)kb
                       outField:(UITextField * __strong *)outField
                              y:(CGFloat)y {
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, y, 200, 60)];
    row.backgroundColor = [UIColor clearColor];
    row.layer.borderColor = [UIColor whiteColor].CGColor;
    row.layer.borderWidth = 0.5;

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 0, 160, 32)];
    lbl.text = title;
    lbl.font = [self xelahotFont:15];
    lbl.textColor = [UIColor whiteColor];
    [row addSubview:lbl];

    UIButton *infoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    infoBtn.frame = CGRectMake(168, 4, 24, 24);
    UIImage *infoImg = nil;
    if (@available(iOS 13.0, *)) infoImg = [UIImage systemImageNamed:@"info.circle"];
    if (infoImg) {
        [infoBtn setImage:infoImg forState:UIControlStateNormal];
        infoBtn.tintColor = [UIColor whiteColor];
    } else {
        [infoBtn setTitle:@"i" forState:UIControlStateNormal];
        [infoBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }
    objc_setAssociatedObject(infoBtn, "agar_desc", desc, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [infoBtn addTarget:self action:@selector(onXelahotInfoTap:) forControlEvents:UIControlEventTouchUpInside];
    [row addSubview:infoBtn];

    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(15, 32, 140, 16)];
    tf.text = text;
    tf.font = [self xelahotFont:14];
    tf.textColor = [UIColor whiteColor];
    tf.tintColor = [UIColor whiteColor];
    tf.keyboardType = kb;
    tf.delegate = self;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.inputAccessoryView = [self keyboardToolbar];
    [row addSubview:tf];
    if (outField) *outField = tf;

    UIView *bottomRule = [[UIView alloc] initWithFrame:CGRectMake(10, 50, 150, 0.5)];
    bottomRule.backgroundColor = [UIColor whiteColor];
    [row addSubview:bottomRule];

    UIView *leftTick = [[UIView alloc] initWithFrame:CGRectMake(9.5, 30, 0.5, 20)];
    leftTick.backgroundColor = [UIColor whiteColor];
    [row addSubview:leftTick];

    return row;
}

- (UIView *)xelahotActionRow:(NSString *)title color:(UIColor *)color action:(SEL)action y:(CGFloat)y {
    UIButton *row = [UIButton buttonWithType:UIButtonTypeSystem];
    row.frame = CGRectMake(0, y, 200, 40);
    row.backgroundColor = [UIColor clearColor];
    row.layer.borderColor = [UIColor whiteColor].CGColor;
    row.layer.borderWidth = 0.5;
    row.titleLabel.font = [self xelahotFont:15];
    [row setTitle:title forState:UIControlStateNormal];
    [row setTitleColor:(color ?: [UIColor colorWithRed:0.0 green:1.0 blue:0.0 alpha:1.0]) forState:UIControlStateNormal];
    [row addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return row;
}

- (void)buildXelahotPanelInWindow:(UIWindow *)win {
    CGFloat w = 200.0;
    CGFloat h = 250.0;
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(CGRectGetMidX(win.bounds) - w * 0.5,
                                                             CGRectGetMidY(win.bounds) - h * 0.5, w, h)];
    panel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.75];
    panel.layer.cornerRadius = 0.0;
    panel.layer.borderWidth = 2.5;
    panel.layer.borderColor = [UIColor colorWithRed:0.0 green:1.0 blue:0.0 alpha:1.0].CGColor;
    panel.layer.zPosition = 99999;
    panel.alpha = 0.0;
    panel.hidden = YES;
    self.panelView = panel;

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 50)];
    header.backgroundColor = [UIColor clearColor];
    [panel addSubview:header];
    self.headerView = header;

    UIView *grab = [[UIView alloc] initWithFrame:CGRectMake(50, 4, 100, 2)];
    grab.backgroundColor = [UIColor whiteColor];
    grab.layer.cornerRadius = 1.0;
    [header addSubview:grab];

    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(32, 12, 136, 28)];
    titleLbl.text = @"Agar.io Mod";
    titleLbl.font = [self xelahotFont:17];
    titleLbl.textColor = [UIColor whiteColor];
    titleLbl.textAlignment = NSTextAlignmentCenter;
    [header addSubview:titleLbl];
    self.headerTitleLabel = titleLbl;

    UIButton *backBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    backBtn.frame = CGRectMake(10, 15, 20, 20);
    [backBtn setTitle:@"‹" forState:UIControlStateNormal];
    backBtn.titleLabel.font = [UIFont boldSystemFontOfSize:20];
    [backBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [backBtn addTarget:self action:@selector(onBackButton) forControlEvents:UIControlEventTouchUpInside];
    backBtn.hidden = YES;
    [header addSubview:backBtn];
    self.backButton = backBtn;

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(w - 30, 15, 20, 20);
    [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:closeBtn];

    UIView *divider = [[UIView alloc] initWithFrame:CGRectMake(0, 48.75, w, 1.25)];
    divider.backgroundColor = [UIColor colorWithRed:0.0 green:1.0 blue:0.0 alpha:1.0];
    [header addSubview:divider];

    UIPanGestureRecognizer *pdrag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanelDrag:)];
    [header addGestureRecognizer:pdrag];
    UITapGestureRecognizer *dtap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(closePanel)];
    dtap.numberOfTapsRequired = 2;
    [header addGestureRecognizer:dtap];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 50, w, h - 50)];
    scroll.showsVerticalScrollIndicator = NO;
    scroll.showsHorizontalScrollIndicator = NO;
    [panel addSubview:scroll];
    self.scrollView = scroll;

    self.currentPage = 1;
    [self goToPage:1];
}

- (void)goToPage:(NSInteger)page {
    self.currentPage = page;
    self.backButton.hidden = (page == 1);
    NSArray<NSString *> *titles = @[@"", @"Agar.io Mod", @"Macro", @"Gameplay", @"Bots", @"Server / Party", @"Actions"];
    self.headerTitleLabel.text = (page >= 1 && page < (NSInteger)titles.count) ? titles[(NSUInteger)page] : @"Agar.io Mod";

    for (UIView *sub in [self.scrollView.subviews copy]) {
        [sub removeFromSuperview];
    }

    AgarParityConfig *cfg = AgarParityConfig.shared;
    CGFloat y = 0.0;
    __weak AgarModMenuController *weakSelf = self;

    if (page == 2) {
        UILabel *l5 = nil, *l6 = nil;
        [self.scrollView addSubview:[self xelahotSliderRow:@"Eject Amount"
                                                     desc:@"Shots queued per macro tick (1 to 100)."
                                                      min:1 max:100 value:cfg.macroBurstCount valueLabel:&l5 action:@selector(onBurstCount:) y:y]];
        y += 60;
        [self.scrollView addSubview:[self xelahotSliderRow:@"Fire Interval"
                                                     desc:@"Delay in milliseconds between macro volleys (1 to 120 ms)."
                                                      min:1 max:120 value:cfg.macroIntervalMs valueLabel:&l6 action:@selector(onIntervalMs:) y:y]];
        y += 60;
        self.burstLabel = l5;
        self.intervalLabel = l6;
    } else if (page == 3) {
        UILabel *l1 = nil, *l4 = nil, *llv = nil;
        [self.scrollView addSubview:[self xelahotSliderRow:@"Start Mass"
                                                     desc:@"Player starting mass in offline mode (10 to 10000)."
                                                      min:10 max:10000 value:cfg.playerStartMass valueLabel:&l1 action:@selector(onPlayerMass:) y:y]];
        y += 60;
        [self.scrollView addSubview:[self xelahotSliderRow:@"Zoom Out"
                                                     desc:@"Camera zoom multiplier in arena."
                                                      min:0.25 max:3.0 value:cfg.zoomMultiplier valueLabel:&l4 action:@selector(onZoom:) y:y]];
        y += 60;
        [self.scrollView addSubview:[self xelahotSliderRow:@"Player Level"
                                                     desc:@"Your offline progression level (1 to 150, earns XP from matches)."
                                                      min:1 max:150 value:cfg.playerLevel valueLabel:&llv action:@selector(onPlayerLevel:) y:y]];
        y += 60;
        self.playerMassLabel = l1;
        self.zoomLabel = l4;
        self.levelBadgeLabel = llv;
        [self.scrollView addSubview:[self xelahotToggleRow:@"Burst Mode"
                                                     desc:@"Enables fast-paced Burst Mode HUD & arena tuning."
                                                     isOn:cfg.burstModeActive
                                                   getter:^BOOL{ return AgarParityConfig.shared.burstModeActive; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.burstModeActive = v;
                                                       [AgarParityConfig.shared save];
                                                       [weakSelf reloadGameplaySettingsNow];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Apply & Reload" color:nil action:@selector(onApplyConfig) y:y]];
        y += 40;
    } else if (page == 4) {
        UILabel *l2 = nil, *l3 = nil;
        [self.scrollView addSubview:[self xelahotSliderRow:@"Bot Count"
                                                     desc:@"Max bots in offline arena (5 to 120)."
                                                      min:5 max:120 value:cfg.botCount valueLabel:&l3 action:@selector(onBotCount:) y:y]];
        y += 60;
        [self.scrollView addSubview:[self xelahotSliderRow:@"Bot Start Mass"
                                                     desc:@"Starting mass for offline bots (10 to 10000)."
                                                      min:10 max:10000 value:cfg.botStartMass valueLabel:&l2 action:@selector(onBotMass:) y:y]];
        y += 60;
        self.botCountLabel = l3;
        self.botMassLabel = l2;
        [self.scrollView addSubview:[self xelahotToggleRow:@"Random Bot Mass"
                                                     desc:@"Randomizes bot spawn sizes across tiers (40 up to Bot Start Mass / 2500+)."
                                                     isOn:cfg.randomizeBotStartMass
                                                   getter:^BOOL{ return AgarParityConfig.shared.randomizeBotStartMass; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.randomizeBotStartMass = v;
                                                       [AgarParityConfig.shared save];
                                                       [weakSelf reloadGameplaySettingsNow];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotToggleRow:@"Bot Skins"
                                                     desc:@"Lets bots wear random official skins."
                                                     isOn:cfg.botSkinsEnabled
                                                   getter:^BOOL{ return AgarParityConfig.shared.botSkinsEnabled; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.botSkinsEnabled = v;
                                                       [AgarParityConfig.shared save];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Apply & Reload" color:nil action:@selector(onApplyConfig) y:y]];
        y += 40;
    } else if (page == 5) {
        UITextField *hf = nil, *pf = nil, *nf = nil, *ptf = nil;
        [self.scrollView addSubview:[self xelahotTextfieldRow:@"Server Host" desc:@"Custom server IP or hostname." text:cfg.customServerHost keyboard:UIKeyboardTypeURL outField:&hf y:y]];
        y += 60;
        [self.scrollView addSubview:[self xelahotTextfieldRow:@"Port" desc:@"Custom server port." text:[NSString stringWithFormat:@"%ld", (long)cfg.customServerPort] keyboard:UIKeyboardTypeNumberPad outField:&pf y:y]];
        y += 60;
        [self.scrollView addSubview:[self xelahotTextfieldRow:@"Nickname" desc:@"Player name." text:cfg.playerNickname keyboard:UIKeyboardTypeDefault outField:&nf y:y]];
        y += 60;
        [self.scrollView addSubview:[self xelahotTextfieldRow:@"Party Code" desc:@"6-character party room code." text:cfg.partyCode keyboard:UIKeyboardTypeASCIICapable outField:&ptf y:y]];
        y += 60;
        self.hostField = hf;
        self.portField = pf;
        self.nickField = nf;
        self.partyField = ptf;
        [self.scrollView addSubview:[self xelahotActionRow:@"Connect Server" color:nil action:@selector(onConnectServer) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Create Party" color:[UIColor whiteColor] action:@selector(onCreateParty) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"+ Add Party Bot" color:nil action:@selector(onAddPartyBot) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"- Remove Party Bot" color:[UIColor whiteColor] action:@selector(onRemovePartyBot) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Leave Party" color:[UIColor colorWithRed:1 green:0.7 blue:0.4 alpha:1] action:@selector(onLeaveParty) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Disconnect" color:[UIColor colorWithRed:1 green:0.45 blue:0.45 alpha:1] action:@selector(onDisconnectServer) y:y]];
        y += 40;
    } else if (page == 6) {
        [self.scrollView addSubview:[self xelahotActionRow:@"Play Offline" color:nil action:@selector(onQuickPlayOffline) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Play Burst Mode" color:[UIColor colorWithRed:1.0 green:0.82 blue:0.25 alpha:1.0] action:@selector(onQuickPlayBurst) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Main Menu" color:[UIColor whiteColor] action:@selector(onQuickMainMenu) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Skins Shop" color:[UIColor whiteColor] action:@selector(onQuickSkins) y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotActionRow:@"Clear Overlays" color:[UIColor whiteColor] action:@selector(onClearOverlay) y:y]];
        y += 40;
        UILabel *st = [[UILabel alloc] initWithFrame:CGRectMake(8, y + 4, 184, 34)];
        st.font = [self xelahotFont:11];
        st.textColor = [UIColor colorWithWhite:0.85 alpha:1];
        st.numberOfLines = 2;
        [self.scrollView addSubview:st];
        self.serverStatusLabel = st;
        y += 40;
    } else {
        [self.scrollView addSubview:[self xelahotToggleRow:@"Macro Button"
                                                     desc:@"Shows the fast-eject button in arena."
                                                     isOn:cfg.macroEnabled
                                                   getter:^BOOL{ return AgarParityConfig.shared.macroEnabled; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.macroEnabled = v;
                                                       [AgarParityConfig.shared save];
                                                       [weakSelf updateMacroButtonVisibility];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotToggleRow:@"Unlock Skins"
                                                     desc:@"Unlocks all 1900+ official skins offline."
                                                     isOn:cfg.unlockAllSkins
                                                   getter:^BOOL{ return AgarParityConfig.shared.unlockAllSkins; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.unlockAllSkins = v;
                                                       [AgarParityConfig.shared save];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotToggleRow:@"Fallback Shop Emojis"
                                                     desc:@"OFF = 2 real bundled emotes. ON = +114 fallback glyphs."
                                                     isOn:cfg.unlockAllEmojis
                                                   getter:^BOOL{ return AgarParityConfig.shared.unlockAllEmojis; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.unlockAllEmojis = v;
                                                       [AgarParityConfig.shared save];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotToggleRow:@"3x Mass Boost"
                                                     desc:@"Multiplies player starting mass by 3x."
                                                     isOn:cfg.massBoostActive
                                                   getter:^BOOL{ return AgarParityConfig.shared.massBoostActive; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.massBoostActive = v;
                                                       [AgarParityConfig.shared save];
                                                       [weakSelf reloadGameplaySettingsNow];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotToggleRow:@"3x XP Boost"
                                                     desc:@"Enables 3x XP boost status."
                                                     isOn:cfg.xpBoostActive
                                                   getter:^BOOL{ return AgarParityConfig.shared.xpBoostActive; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.xpBoostActive = v;
                                                       [AgarParityConfig.shared save];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotToggleRow:@"Block Live"
                                                     desc:@"Routes Play Classic to local offline engine."
                                                     isOn:cfg.blockRealServers
                                                   getter:^BOOL{ return AgarParityConfig.shared.blockRealServers; }
                                                   setter:^(BOOL v){
                                                       AgarParityConfig.shared.blockRealServers = v;
                                                       [AgarParityConfig.shared save];
                                                   } y:y]];
        y += 40;
        [self.scrollView addSubview:[self xelahotPageRow:@"Macro" targetPage:2 y:y]]; y += 40;
        [self.scrollView addSubview:[self xelahotPageRow:@"Gameplay" targetPage:3 y:y]]; y += 40;
        [self.scrollView addSubview:[self xelahotPageRow:@"Bots" targetPage:4 y:y]]; y += 40;
        [self.scrollView addSubview:[self xelahotPageRow:@"Server / Party" targetPage:5 y:y]]; y += 40;
        [self.scrollView addSubview:[self xelahotPageRow:@"Quick Actions" targetPage:6 y:y]]; y += 40;
    }

    self.scrollView.contentSize = CGSizeMake(200.0, MAX(200.0, y));
    [self updateSliderLabels];
}

- (void)updateSliderLabels {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    self.playerMassLabel.text = [NSString stringWithFormat:@"%.0f", cfg.playerStartMass];
    self.botMassLabel.text = [NSString stringWithFormat:@"%.0f", cfg.botStartMass];
    self.botCountLabel.text = [NSString stringWithFormat:@"%ld", (long)cfg.botCount];
    self.zoomLabel.text = [NSString stringWithFormat:@"%.2fx", cfg.zoomMultiplier];
    self.burstLabel.text = [NSString stringWithFormat:@"%ldx", (long)cfg.macroBurstCount];
    self.intervalLabel.text = [NSString stringWithFormat:@"%ld ms", (long)cfg.macroIntervalMs];
    self.levelBadgeLabel.text = [NSString stringWithFormat:@"Lv.%ld", (long)cfg.playerLevel];
}

- (void)onPlayerMass:(UISlider *)s { AgarParityConfig.shared.playerStartMass = round(s.value / 10.0) * 10.0; [self updateSliderLabels]; }
- (void)onBotMass:(UISlider *)s { AgarParityConfig.shared.botStartMass = round(s.value / 10.0) * 10.0; [self updateSliderLabels]; }
- (void)onBotCount:(UISlider *)s { AgarParityConfig.shared.botCount = (NSInteger)llroundf(s.value); [self updateSliderLabels]; }
- (void)onZoom:(UISlider *)s { AgarParityConfig.shared.zoomMultiplier = s.value; [self updateSliderLabels]; }
- (void)onPlayerLevel:(UISlider *)s {
    AgarParityConfig.shared.playerLevel = MAX(1, MIN(150, (NSInteger)llroundf(s.value)));
    [AgarParityConfig.shared save];
    [self updateSliderLabels];
}
- (void)onBurstCount:(UISlider *)s { AgarParityConfig.shared.macroBurstCount = MAX(1, MIN(100, (NSInteger)llroundf(s.value))); [self updateSliderLabels]; }
- (void)onIntervalMs:(UISlider *)s { AgarParityConfig.shared.macroIntervalMs = MAX(1, MIN(250, (NSInteger)llroundf(s.value))); [self updateSliderLabels]; }
- (void)onFeedBots:(UISlider *)s { AgarParityConfig.shared.feedBotCount = (NSInteger)llroundf(s.value); [self updateSliderLabels]; }

- (void)onToggleMacro:(UISwitch *)sw { AgarParityConfig.shared.macroEnabled = sw.isOn; [AgarParityConfig.shared save]; [self updateMacroButtonVisibility]; }
- (void)onToggleSkins:(UISwitch *)sw { AgarParityConfig.shared.unlockAllSkins = sw.isOn; [AgarParityConfig.shared save]; }
- (void)onToggleEmojis:(UISwitch *)sw { AgarParityConfig.shared.unlockAllEmojis = sw.isOn; [AgarParityConfig.shared save]; }
- (void)onToggleBlockServers:(UISwitch *)sw { AgarParityConfig.shared.blockRealServers = sw.isOn; [AgarParityConfig.shared save]; }
- (void)reloadGameplaySettingsNow {
    AgarApplyLiveCppConfig();
    AgarWriteLiveConfigPlistsToSearchDirs();
    Class gpCls = NSClassFromString(@"GameplaySettings");
    SEL sharedSel = NSSelectorFromString(@"sharedGameplaySettings");
    SEL reloadSel = NSSelectorFromString(@"reload");
    if (gpCls && [gpCls respondsToSelector:sharedSel]) {
        id gp = ((id (*)(Class, SEL))objc_msgSend)(gpCls, sharedSel);
        if (gp && [gp respondsToSelector:reloadSel]) {
            ((void (*)(id, SEL))objc_msgSend)(gp, reloadSel);
        }
    }
}

- (void)onToggleMassBoost:(UISwitch *)sw { AgarParityConfig.shared.massBoostActive = sw.isOn; [AgarParityConfig.shared save]; [self reloadGameplaySettingsNow]; }
- (void)onToggleXpBoost:(UISwitch *)sw { AgarParityConfig.shared.xpBoostActive = sw.isOn; [AgarParityConfig.shared save]; }

- (void)onApplyConfig {
    [AgarParityConfig.shared save];
    [self reloadGameplaySettingsNow];
    self.serverStatusLabel.text = @"Offline config saved & reloaded (restart match to apply).";
}

- (void)syncServerFieldsToConfig {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (self.hostField.text.length > 0) cfg.customServerHost = self.hostField.text;
    NSInteger port = [self.portField.text integerValue];
    cfg.customServerPort = (port > 0 && port <= 65535) ? port : 34567;
    if (self.nickField.text.length > 0) cfg.playerNickname = self.nickField.text;
    cfg.partyCode = [(self.partyField.text ?: @"") uppercaseString];
    [cfg save];
}

- (void)onCreateParty {
    static NSString * const alphabet = @"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    NSMutableString *code = [NSMutableString stringWithCapacity:6];
    for (int i = 0; i < 6; i++) {
        uint32_t idx = arc4random_uniform((uint32_t)alphabet.length);
        [code appendFormat:@"%C", [alphabet characterAtIndex:idx]];
    }
    self.partyField.text = code;
    AgarParityConfig *cfg = AgarParityConfig.shared;
    cfg.offlinePartyActive = YES;
    [self syncServerFieldsToConfig];
    AgarSetNativePartyCode(code);
    AgarRefreshActiveMyPartyView();
    [self updateMacroButtonVisibility];
    if (self.hostField.text.length > 0 && cfg.customServerEnabled) [self onConnectServer];
    else self.serverStatusLabel.text = [NSString stringWithFormat:@"Party created: %@", code];
}

- (void)onAddPartyBot {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    cfg.offlinePartyActive = YES;
    [cfg addPartyBot];
    AgarRefreshActiveMyPartyView();
    [self updateMacroButtonVisibility];
}

- (void)onRemovePartyBot {
    [AgarParityConfig.shared removeLastPartyBot];
    AgarRefreshActiveMyPartyView();
    [self updateMacroButtonVisibility];
}

- (void)onJoinParty {
    [self syncServerFieldsToConfig];
    AgarParityConfig.shared.offlinePartyActive = YES;
    [AgarParityConfig.shared save];
    AgarSetNativePartyCode(AgarParityConfig.shared.partyCode);
    AgarRefreshActiveMyPartyView();
    if (self.hostField.text.length > 0 && AgarParityConfig.shared.customServerEnabled) [self onConnectServer];
    else self.serverStatusLabel.text = [NSString stringWithFormat:@"Party set: %@", AgarParityConfig.shared.partyCode];
}

- (void)onLeaveParty {
    self.partyField.text = @"";
    AgarParityConfig.shared.offlinePartyActive = NO;
    [self syncServerFieldsToConfig];
    AgarSetNativePartyCode(@"");
    AgarRefreshActiveMyPartyView();
    [self updateMacroButtonVisibility];
    if (AgarMacroServerClient.shared.state == AgarMacroConnStateConnected) {
        [self onConnectServer];
    } else {
        self.serverStatusLabel.text = @"Left party";
    }
}

- (void)onConnectServer {
    [self dismissKeyboard];
    [self syncServerFieldsToConfig];
    AgarParityConfig *cfg = AgarParityConfig.shared;
    [AgarMacroServerClient.shared connectToHost:cfg.customServerHost
                                           port:(uint16_t)cfg.customServerPort
                                       nickname:cfg.playerNickname
                                           skin:@""];
    [self refreshServerStatus];
}

- (void)onDisconnectServer {
    [AgarMacroServerClient.shared disconnect];
    [self refreshServerStatus];
}

- (void)onRespawnServer {
    [self syncServerFieldsToConfig];
    [AgarMacroServerClient.shared sendRespawnWithNickname:AgarParityConfig.shared.playerNickname skin:@""];
}

- (void)onSendFeedBots {
    [self syncServerFieldsToConfig];
    AgarParityConfig *cfg = AgarParityConfig.shared;
    [AgarMacroServerClient.shared sendFeedBotsCount:(uint8_t)cfg.feedBotCount
                                               name:cfg.playerNickname
                                               skin:@""];
}

- (id)currentGameStateMachine {
    Class appCls = NSClassFromString(@"Application");
    if (!appCls) return nil;
    SEL sharedSel = NSSelectorFromString(@"sharedApplication");
    if (![appCls respondsToSelector:sharedSel]) return nil;
    id app = ((id (*)(id, SEL))objc_msgSend)(appCls, sharedSel);
    SEL smSel = NSSelectorFromString(@"stateMachine");
    if (!app || ![app respondsToSelector:smSel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(app, smSel);
}

- (void)dismissLoadingStateIfStacked:(id)sm {
    if (!sm) return;
    SEL onStackSel = NSSelectorFromString(@"isStateOnStack:");
    SEL instSel = NSSelectorFromString(@"instanceOfState:");
    SEL leaveSel = NSSelectorFromString(@"leaveApplicationStateFromTop:");
    SEL dismissSel = NSSelectorFromString(@"markForDismiss");
    if ([sm respondsToSelector:onStackSel] && ((BOOL (*)(id, SEL, unsigned int))objc_msgSend)(sm, onStackSel, 45)) {
        if ([sm respondsToSelector:instSel]) {
            id loading = ((id (*)(id, SEL, unsigned int))objc_msgSend)(sm, instSel, 45);
            if (loading && [loading respondsToSelector:dismissSel]) {
                ((void (*)(id, SEL))objc_msgSend)(loading, dismissSel);
            }
        }
        if ([sm respondsToSelector:leaveSel]) {
            ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, leaveSel, 45);
        }
    }
}

- (void)onClearOverlay {
    AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.panelView);
    [self refreshServerStatus];
}

- (void)onQuickPlayOffline {
    [self closePanel];
    AgarEnsurePostLoginServices();
    AgarParityConfig.shared.burstModeActive = NO;
    [AgarParityConfig.shared save];
    [self reloadGameplaySettingsNow];
    AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.panelView);
    id sm = [self currentGameStateMachine];
    if (!sm) return;
    [self dismissLoadingStateIfStacked:sm];
    SEL playSel = NSSelectorFromString(@"playOfflineClassicGame");
    if ([sm respondsToSelector:playSel]) {
        ((void (*)(id, SEL))objc_msgSend)(sm, playSel);
    }
}

- (void)onQuickPlayBurst {
    [self closePanel];
    AgarEnsurePostLoginServices();
    AgarParityConfig.shared.burstModeActive = YES;
    [AgarParityConfig.shared save];
    [self reloadGameplaySettingsNow];
    AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.panelView);
    id sm = [self currentGameStateMachine];
    if (!sm) return;
    [self dismissLoadingStateIfStacked:sm];
    SEL playSel = NSSelectorFromString(@"playOfflineClassicGame");
    if ([sm respondsToSelector:playSel]) {
        ((void (*)(id, SEL))objc_msgSend)(sm, playSel);
    }
}

- (void)onQuickMainMenu {
    [self closePanel];
    AgarEnsurePostLoginServices();
    AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.panelView);
    id sm = [self currentGameStateMachine];
    if (!sm) return;
    [self dismissLoadingStateIfStacked:sm];
    SEL goSel = NSSelectorFromString(@"goToApplicationState:");
    if ([sm respondsToSelector:goSel]) {
        ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, goSel, 1);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id curSm = [self currentGameStateMachine];
        SEL instSel = NSSelectorFromString(@"instanceOfState:");
        if (curSm && [curSm respondsToSelector:instSel]) {
            id mm = ((id (*)(id, SEL, unsigned int))objc_msgSend)(curSm, instSel, 1);
            AgarKickMenuMainVisibleObj(mm);
        }
        AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.panelView);
    });
}

- (void)onQuickSkins {
    [self closePanel];
    AgarEnsurePostLoginServices();
    id sm = [self currentGameStateMachine];
    if (!sm) return;
    [self dismissLoadingStateIfStacked:sm];
    SEL goSel = NSSelectorFromString(@"goToApplicationState:");
    if ([sm respondsToSelector:goSel]) {
        ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, goSel, 20);
    }
}

- (void)refreshServerStatus {
    AgarMacroServerClient *c = AgarMacroServerClient.shared;
    self.serverStatusLabel.text = [NSString stringWithFormat:@"%@\nPing: %.0f ms | Mass: %.0f (%ld)",
                                   c.statusText ?: @"Offline",
                                   c.pingMs,
                                   c.playerMass,
                                   (long)c.liveCellCount];
}

@end

extern "C" void AgarInstallGameplayAndModMenuHooks(void) {
    // 1. Config / Start-Mass / Bot Count dynamic overrides
    AgarSwizzleClass([NSArray class],
                     @selector(arrayWithContentsOfFile:),
                     (IMP)HookedArrayWithContentsOfFile,
                     &sOrigArrayWithContentsOfFile);
    AgarSwizzleClass([NSDictionary class],
                     @selector(dictionaryWithContentsOfFile:),
                     (IMP)HookedDictionaryWithContentsOfFile,
                     &sOrigDictWithContentsOfFile);
    AgarSwizzleClass([NSData class],
                     @selector(dataWithContentsOfFile:),
                     (IMP)HookedDataWithContentsOfFile,
                     &sOrigDataWithContentsOfFile);
    AgarSwizzleClass([NSData class],
                     @selector(dataWithContentsOfFile:options:error:),
                     (IMP)HookedDataWithContentsOfFileOpts,
                     &sOrigDataWithContentsOfFileOpts);
    AgarSwizzleClass([NSJSONSerialization class],
                     @selector(JSONObjectWithData:options:error:),
                     (IMP)HookedJSONObjectWithData,
                     &sOrigJSONObjectWithData);
    AgarSwizzleInstance([NSBundle class],
                        @selector(pathForResource:ofType:),
                        (IMP)HookedBundlePathForResource,
                        &sOrigBundlePathForRes);
    AgarSwizzleInstance([NSBundle class],
                        @selector(pathForResource:ofType:inDirectory:),
                        (IMP)HookedBundlePathForResourceInDir,
                        &sOrigBundlePathForResDir);

    Class gpCls = NSClassFromString(@"GameplaySettings");
    if (gpCls) {
        AgarSwizzleInstance(gpCls,
                            NSSelectorFromString(@"setOfflineModeSettings:"),
                            (IMP)HookedSetOfflineModeSettings,
                            &sOrigSetOfflineModeSettings);
    }

    // 1b. Custom offline bot names, party teammates & bundled local skin textures + border colors
    Class cellViewCls = NSClassFromString(@"SoftBodyCellView");
    if (cellViewCls) {
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"initWithCellState:name:isShopCell:isPartyCell:isSkinEditorCell:isSoloLevellingCell:"),
                            (IMP)HookedSoftBodyCellInit,
                            &sOrigSoftBodyCellInit);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"setupSkinWithId:isShopCell:"),
                            (IMP)HookedSoftBodySetupSkin,
                            &sOrigSoftBodySetupSkin);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"setupColor"),
                            (IMP)HookedSoftBodySetupColor,
                            &sOrigSoftBodySetupColor);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"drawOutlineWithVertices:scale:"),
                            (IMP)HookedSoftBodyDrawOutline,
                            &sOrigSoftBodyDrawOutline);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"drawSkinTextureWithVertices:texCoordinates:scale:"),
                            (IMP)HookedSoftBodyDrawSkinTexture,
                            &sOrigSoftBodyDrawSkinTexture);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"maybeSetupSeasonTokenSkin"),
                            (IMP)HookedMaybeSetupSeasonToken,
                            &sOrigMaybeSetupSeasonToken);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"maybeSetupAdventureTokenSkin"),
                            (IMP)HookedMaybeSetupAdventureToken,
                            &sOrigMaybeSetupAdventureToken);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"setupArenaTokenWithSkinId:"),
                            (IMP)HookedSetupArenaTokenWithSkinId,
                            &sOrigSetupArenaTokenWithSkinId);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"maybeAddTokenPeriodMultiplierToSeasonToken"),
                            (IMP)HookedMaybeAddSeasonMultiplier,
                            &sOrigMaybeAddSeasonMultiplier);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"maybeAddTokenPeriodMultiplierToAdventureToken"),
                            (IMP)HookedMaybeAddAdvMultiplier,
                            &sOrigMaybeAddAdvMultiplier);
        AgarSwizzleInstance(cellViewCls,
                            NSSelectorFromString(@"maybeSetupPowerUpSkin"),
                            (IMP)HookedMaybeSetupPowerUpSkin,
                            &sOrigMaybeSetupPowerUpSkin);
    }

    Class collectibleCls = NSClassFromString(@"CollectibleCounterWidget");
    if (collectibleCls) {
        AgarSwizzleInstance(collectibleCls,
                            NSSelectorFromString(@"getTokenMultiplier:"),
                            (IMP)HookedCollectibleGetMultiplier,
                            &sOrigCollectibleGetMultiplier);
        AgarSwizzleInstance(collectibleCls,
                            NSSelectorFromString(@"updateSeasonToken:"),
                            (IMP)HookedCollectibleUpdateSeasonToken,
                            &sOrigCollectibleUpdateSeason);
        AgarSwizzleInstance(collectibleCls,
                            NSSelectorFromString(@"updateAdventureToken:"),
                            (IMP)HookedCollectibleUpdateAdventureToken,
                            &sOrigCollectibleUpdateAdventure);
    }

    // 2. Camera Zoom & Axis Forwarding
    Class arenaView = NSClassFromString(@"BaseArenaView");
    if (arenaView) {
        AgarSwizzleInstance(arenaView,
                            NSSelectorFromString(@"calculateZoom:cellAmount:"),
                            (IMP)HookedCalculateZoom,
                            &sOrigCalculateZoom);
        AgarSwizzleInstance(arenaView,
                            NSSelectorFromString(@"onInputAxisChanged:nearlyStopped:"),
                            (IMP)HookedOnInputAxisChanged,
                            &sOrigOnInputAxisChanged);
        AgarSwizzleInstance(arenaView,
                            NSSelectorFromString(@"playSoundsOnCellAbsorption:withVictimId:withKillerId:"),
                            (IMP)HookedPlaySoundsOnCellAbsorption,
                            &sOrigPlaySoundsOnAbsorption);
    }

    // 3. Macro Eject & Split Forwarding
    Class controlsWidget = NSClassFromString(@"ControlsWidget");
    if (controlsWidget) {
        AgarSwizzleInstance(controlsWidget,
                            NSSelectorFromString(@"setupControls"),
                            (IMP)HookedControlsSetupControls,
                            &sOrigControlsSetupControls);
        AgarSwizzleInstance(controlsWidget,
                            NSSelectorFromString(@"maybeShootMass"),
                            (IMP)HookedControlsMaybeShootMass,
                            &sOrigControlsMaybeShootMass);
        AgarSwizzleInstance(controlsWidget,
                            NSSelectorFromString(@"shootMass"),
                            (IMP)HookedControlsShootMass,
                            &sOrigControlsShootMass);
        AgarSwizzleInstance(controlsWidget,
                            NSSelectorFromString(@"splitPlayer"),
                            (IMP)HookedControlsSplitPlayer,
                            &sOrigControlsSplitPlayer);
        AgarSwizzleInstance(controlsWidget,
                            NSSelectorFromString(@"enableBurstMode:"),
                            (IMP)HookedControlsEnableBurstMode,
                            &sOrigControlsEnableBurst);
    }

    // 3b. Native Score, Offline Party HUD & Smooth Native Skins UI Scrolling
    Class scoreCls = NSClassFromString(@"ScoreWidget");
    if (scoreCls) {
        AgarSwizzleInstance(scoreCls,
                            NSSelectorFromString(@"updateScore:"),
                            (IMP)HookedScoreUpdateScore,
                            &sOrigScoreUpdateScore);
        AgarSwizzleInstance(scoreCls,
                            NSSelectorFromString(@"showAndSetScore"),
                            (IMP)HookedScoreShowAndSet,
                            &sOrigScoreShowAndSet);
        AgarSwizzleInstance(scoreCls,
                            NSSelectorFromString(@"setScoreForGameType"),
                            (IMP)HookedScoreSetForGameType,
                            &sOrigScoreSetForGameType);
    }

    Class friendCls = NSClassFromString(@"FriendTrackerWidget");
    if (friendCls) {
        AgarSwizzleInstance(friendCls,
                            NSSelectorFromString(@"didLoadFromCCB"),
                            (IMP)HookedFriendDidLoad,
                            &sOrigFriendDidLoad);
        AgarSwizzleInstance(friendCls,
                            NSSelectorFromString(@"trackClosestFriend"),
                            (IMP)HookedFriendTrackClosest,
                            &sOrigFriendTrackClosest);
        AgarSwizzleInstance(friendCls,
                            NSSelectorFromString(@"update:"),
                            (IMP)HookedFriendUpdate,
                            &sOrigFriendUpdate);
    }

    Class lbCls = NSClassFromString(@"LeaderboardWidget");
    if (lbCls) {
        AgarSwizzleInstance(lbCls,
                            NSSelectorFromString(@"setup"),
                            (IMP)HookedLeaderboardSetup,
                            &sOrigLbSetup);
        AgarSwizzleInstance(lbCls,
                            NSSelectorFromString(@"setPlayerAtIndex:position:name:avatarUrl:showOutline:isUser:"),
                            (IMP)HookedLeaderboardSetPlayerFull,
                            &sOrigLbSetPlayerFull);
        AgarSwizzleInstance(lbCls,
                            NSSelectorFromString(@"setPlayerAtIndex:position:name:isUser:"),
                            (IMP)HookedLeaderboardSetPlayerShort,
                            &sOrigLbSetPlayerShort);
    }

    Class hlpCls = NSClassFromString(@"HUDLeaderboardPlayer");
    if (hlpCls) {
        AgarSwizzleInstance(hlpCls,
                            NSSelectorFromString(@"setupDisplayAvatar:displayOutline:"),
                            (IMP)HookedHlpSetupDisplay,
                            &sOrigHlpSetupDisplay);
        AgarSwizzleInstance(hlpCls,
                            NSSelectorFromString(@"setAvatarUrl:showOutline:"),
                            (IMP)HookedHlpSetAvatar,
                            &sOrigHlpSetAvatar);
        AgarSwizzleInstance(hlpCls,
                            NSSelectorFromString(@"setPlayerWithPosition:name:avatarUrl:showOutline:isUser:"),
                            (IMP)HookedHlpSetFull,
                            &sOrigHlpSetFull);
    }

    Class baseArenaCls = NSClassFromString(@"BaseArenaView");
    if (baseArenaCls) {
        AgarSwizzleInstance(baseArenaCls,
                            NSSelectorFromString(@"onCellAbsorption:"),
                            (IMP)HookedBaseArenaOnCellAbsorption,
                            &sOrigBaseArenaOnCellAbsorption);
    }

    Class mcScrollCls = NSClassFromString(@"MCScrollView");
    if (mcScrollCls) {
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"didLoadFromCCBAfterChildren"),
                            (IMP)HookedMCScrollDidLoad,
                            &sOrigMCScrollDidLoad);
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"onEnter"),
                            (IMP)HookedMCScrollOnEnter,
                            &sOrigMCScrollOnEnter);
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"rebuild"),
                            (IMP)HookedMCScrollRebuild,
                            &sOrigMCScrollRebuild);
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"setFriction:"),
                            (IMP)HookedMCScrollSetFriction,
                            &sOrigMCScrollSetFriction);
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"setDragForce:"),
                            (IMP)HookedMCScrollSetDragForce,
                            &sOrigMCScrollSetDragForce);
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"setTapTolerance:"),
                            (IMP)HookedMCScrollSetTapTolerance,
                            &sOrigMCScrollSetTapTolerance);
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"ccTouchMoved:withEvent:"),
                            (IMP)HookedMCScrollTouchMoved,
                            &sOrigMCScrollTouchMoved);
        AgarSwizzleInstance(mcScrollCls,
                            NSSelectorFromString(@"ccTouchEnded:withEvent:"),
                            (IMP)HookedMCScrollTouchEnded,
                            &sOrigMCScrollTouchEnded);
    }

    // 4. Offline Arena setupView & update hooks
    Class offlineState = NSClassFromString(@"OfflineModeArenaState");
    if (offlineState) {
        AgarSwizzleInstance(offlineState,
                            NSSelectorFromString(@"setupView"),
                            (IMP)HookedOfflineArenaSetupView,
                            &sOrigOfflineArenaSetupView);
        AgarSwizzleInstance(offlineState,
                            NSSelectorFromString(@"update:"),
                            (IMP)HookedOfflineArenaUpdate,
                            &sOrigOfflineArenaUpdate);
    }

    // 5. Floating Mod Menu Attachment
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [AgarModMenuController.shared attachIfNeeded];
        });
    }];
    [nc addObserverForName:UIWindowDidBecomeKeyNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        [AgarModMenuController.shared attachIfNeeded];
    }];
}
