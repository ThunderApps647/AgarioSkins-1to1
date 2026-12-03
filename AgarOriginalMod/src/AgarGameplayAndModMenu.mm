#import "AgarSwizzle.h"
#import "AgarParityConfig.h"
#import "AgarMacroServerClient.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <string>

extern "C" void AgarEnsurePostLoginServices(void);
extern "C" void AgarKickMenuMainVisibleObj(id mm);

namespace {

static IMP sOrigCalculateZoom = NULL;
static IMP sOrigOnInputAxisChanged = NULL;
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
static IMP sOrigSoftBodyCellInit = NULL;
static IMP sOrigSoftBodySetupSkin = NULL;
static IMP sOrigSetOfflineModeSettings = NULL;
static __weak id sActiveControlsWidget = nil;
static __weak id sActiveArenaView = nil;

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
        double startRad = fmax(31.6227766, cfg.playerStartRadius);
        int64_t maxBots = (int64_t)MAX(5, MIN(cfg.botCount, 120));
        int64_t startPop = (int64_t)MAX(5, MIN(maxBots, maxBots / 2));
        double botRelAdv = fmax(0.25, fmin(5.0, sqrt(fmax(10.0, cfg.botStartMass) / fmax(10.0, cfg.playerStartMass))));

        auto isMutableScalar = [sentinelAddr](AgarConfigValue *v) -> BOOL {
            if (!v || (uintptr_t)v == sentinelAddr) return NO;
            return (v->type == 1 || v->type == 2 || v->type == 3);
        };

        std::string keyBaseRad("baseRadius");
        const char *modes[] = {"free_for_all", "free_for_all_burst", "battle_royale", "offline", "experimental"};
        for (const char *m : modes) {
            std::string modeStr(m);
            AgarConfigValue *v = getGameplaySetting(cfgData, &modeStr, &keyBaseRad);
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
        std::string kKey("key");
        std::string kMaxBots("maxBotsInArena");
        std::string kStartPop("startingPopulationSize");
        std::string kBotAdv("botRelativeSizeAdvantage");
        std::string kBotDecay("maxDecayRateForBots");

        for (const char *t : tables) {
            std::string tbl(t);
            AgarConfigValue *vMax = getOfflineSetting(cfgData, &kMaxBots, &tbl, &kKey);
            if (isMutableScalar(vMax)) {
                vMax->i64 = maxBots;
                vMax->type = 1;
            }
            AgarConfigValue *vPop = getOfflineSetting(cfgData, &kStartPop, &tbl, &kKey);
            if (isMutableScalar(vPop)) {
                vPop->i64 = startPop;
                vPop->type = 1;
            }
            AgarConfigValue *vAdv = getOfflineSetting(cfgData, &kBotAdv, &tbl, &kKey);
            if (isMutableScalar(vAdv)) {
                vAdv->f64 = botRelAdv;
                vAdv->type = 2;
            }
            AgarConfigValue *vDec = getOfflineSetting(cfgData, &kBotDecay, &tbl, &kKey);
            if (isMutableScalar(vDec)) {
                vDec->f64 = 0.99922;
                vDec->type = 2;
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
        } else if ([keyName isEqualToString:@"maxDecayRateForBots"]) {
            valDict[@"_value"] = @(0.99922);
        } else if ([keyName isEqualToString:@"maxAllowedMatches"]) {
            valDict[@"_value"] = @(999999);
        } else if ([keyName isEqualToString:@"maxRewardedMatchesPerDay"]) {
            valDict[@"_value"] = @(999999);
        } else if ([keyName isEqualToString:@"churnThresholdInSecs"]) {
            valDict[@"_value"] = @(999999);
        } else if ([keyName isEqualToString:@"isOfflineAvailable"]) {
            valDict[@"_value"] = @"YES";
        }
    }
}

static void PatchOfflineBotsArrayInPlace(NSMutableArray *arr, AgarParityConfig *cfg) {
    double botRadius = cfg.botStartRadius;
    for (id item in arr) {
        if (![item isKindOfClass:[NSMutableDictionary class]]) continue;
        NSMutableDictionary *entry = (NSMutableDictionary *)item;
        NSMutableDictionary *adv = [entry[@"advantage"] isKindOfClass:[NSMutableDictionary class]] ? entry[@"advantage"] : nil;
        if (adv && adv[@"_value"] != nil) {
            adv[@"_value"] = @(1);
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
        [path containsString:@"Slice_Default Settings - FTUE"]) {
        NSMutableArray *m = DeepMutableCopyIfNeeded(result);
        AgarParityConfig *cfg = AgarParityConfig.shared;
        if ([path containsString:@"Offline Mode - Settings"]) {
            PatchOfflineSettingsArrayInPlace(m, cfg);
        } else if ([path containsString:@"Offline Mode - Bots"]) {
            PatchOfflineBotsArrayInPlace(m, cfg);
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

static void HookedOnInputAxisChanged(id self, SEL _cmd, CGPoint axis, BOOL stopped) {
    sActiveArenaView = self;
    ((void (*)(id, SEL, CGPoint, BOOL))sOrigOnInputAxisChanged)(self, _cmd, axis, stopped);

    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        double mag = hypot(axis.x, axis.y);
        float dx = mag > 1e-4 ? (float)(axis.x / mag) : 0.0f;
        float dy = mag > 1e-4 ? (float)(axis.y / mag) : 0.0f;
        float speed = (float)fmin(1.0, mag);
        [client sendInputX:dx y:dy speed:speed stop:stopped];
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
    AgarClearShootCooldowns(self);
}

static void AgarFireMacroEjectOnce(id stateMachine) {
    AgarParityConfig *cfg = AgarParityConfig.shared;
    NSInteger pulses = MAX(1, MIN(cfg.macroBurstCount, 6));
    id cw = sActiveControlsWidget;
    if (cw && sOrigControlsShootMass) {
        for (NSInteger i = 0; i < pulses; i++) {
            AgarClearShootCooldowns(cw);
            ((void (*)(id, SEL))sOrigControlsShootMass)(cw, NSSelectorFromString(@"shootMass"));
        }
    } else if (stateMachine) {
        SEL topSel = NSSelectorFromString(@"currentStateInstance");
        if ([stateMachine respondsToSelector:topSel]) {
            id inst = ((id (*)(id, SEL))objc_msgSend)(stateMachine, topSel);
            SEL onShootSel = NSSelectorFromString(@"onShoot");
            if (inst && [inst respondsToSelector:onShootSel]) {
                for (NSInteger i = 0; i < pulses; i++) {
                    ((void (*)(id, SEL))objc_msgSend)(inst, onShootSel);
                }
            }
        }
    }
    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        [client sendEjectTimes:(uint8_t)pulses];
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
    double intervalSec = MAX(15, MIN(cfg.macroIntervalMs, 250)) / 1000.0;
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
    static BOOL sInBurst = NO;
    AgarParityConfig *cfg = AgarParityConfig.shared;
    if (cfg.macroEnabled) AgarClearShootCooldowns(self);
    ((void (*)(id, SEL))sOrigControlsShootMass)(self, _cmd);

    if (sInBurst) return;

    NSInteger burst = cfg.macroEnabled ? MAX(1, MIN(cfg.macroBurstCount, 20)) : 1;

    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        [client sendEjectTimes:(uint8_t)burst];
    }

    if (!cfg.macroEnabled || burst <= 1) return;

    NSInteger intervalMs = MAX(15, MIN(cfg.macroIntervalMs, 250));
    __weak id weakSelf = self;
    for (NSInteger i = 1; i < burst; i++) {
        dispatch_time_t when = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * intervalMs) * NSEC_PER_MSEC);
        dispatch_after(when, dispatch_get_main_queue(), ^{
            id strongSelf = weakSelf;
            if (!strongSelf) return;
            sInBurst = YES;
            AgarClearShootCooldowns(strongSelf);
            ((void (*)(id, SEL))sOrigControlsShootMass)(strongSelf, _cmd);
            sInBurst = NO;
        });
    }
}

static void HookedControlsSplitPlayer(id self, SEL _cmd) {
    sActiveControlsWidget = self;
    ((void (*)(id, SEL))sOrigControlsSplitPlayer)(self, _cmd);
    AgarMacroServerClient *client = AgarMacroServerClient.shared;
    if (client.state == AgarMacroConnStateConnected) {
        [client sendSplit];
    }
}

static void HookedOfflineArenaUpdate(id self, SEL _cmd, float dt) {
    ((void (*)(id, SEL, float))sOrigOfflineArenaUpdate)(self, _cmd, dt);
}

static NSString *AgarCustomBotNameForSeed(uintptr_t seed, const void *cellState) {
    static NSArray<NSString *> *names = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[
            @"Doge", @"Sanik", @"Wun Wun", @"Sir", @"Poker Face", @"Moustache", @"Ayy Lmao",
            @"Moon", @"Earth", @"Mars", @"NASA", @"USA", @"China", @"Russia", @"Turkey",
            @"Poland", @"Germany", @"France", @"Italy", @"Spain", @"Japan", @"Brazil",
            @"Mexico", @"Canada", @"Texas", @"Scotland", @"Ukraine", @"Greece", @"Sealand",
            @"Steam", @"Reddit", @"Facebook", @"Google", @"Wikipedia", @"Piccolo", @"Goku",
            @"Vegeta", @"Spy", @"Obama", @"Feed Me", @"Don't Eat", @"Pro", @"Jumbo",
            @"TyT", @"W = Team", @"Split Me", @"Tiny", @"King", @"Noob"
        ];
    });
    uint32_t h = (uint32_t)((seed >> 4) ^ (seed >> 13));
    if (cellState) {
        const uint32_t *u = (const uint32_t *)cellState;
        h ^= u[0] * 2654435761U;
    }
    return names[h % names.count];
}

static id HookedSoftBodyCellInit(id self,
                                 SEL _cmd,
                                 const void *cellState,
                                 NSString *name,
                                 BOOL isShopCell,
                                 BOOL isPartyCell,
                                 BOOL isSkinEditorCell,
                                 BOOL isSoloLevellingCell) {
    if (!isShopCell && !isSkinEditorCell && name.length > 0 && AgarParityConfig.shared.blockRealServers) {
        NSString *cfgNick = AgarParityConfig.shared.playerNickname ?: @"";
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
        BOOL isMyNick = (cfgNick.length > 0 && [name isEqualToString:cfgNick]) ||
                        (udNick.length > 0 && [name isEqualToString:udNick]);
        if (!isMyNick) {
            name = AgarCustomBotNameForSeed((uintptr_t)cellState ^ (uintptr_t)(__bridge void *)self, cellState);
        }
    }
    return ((id (*)(id, SEL, const void *, NSString *, BOOL, BOOL, BOOL, BOOL))sOrigSoftBodyCellInit)(
        self, _cmd, cellState, name, isShopCell, isPartyCell, isSkinEditorCell, isSoloLevellingCell);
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

static void HookedSoftBodySetupSkin(id self, SEL _cmd, const std::string *skinIdPtr, BOOL isShopCell) {
    if (sOrigSoftBodySetupSkin) {
        ((void (*)(id, SEL, const std::string *, BOOL))sOrigSoftBodySetupSkin)(self, _cmd, skinIdPtr, isShopCell);
    }
    if (!AgarParityConfig.shared.unlockAllSkins || !skinIdPtr || skinIdPtr->empty()) return;

    @try {
        NSString *sid = [NSString stringWithUTF8String:skinIdPtr->c_str()];
        if (!sid.length) return;
        NSString *imgName = AgarBundledSkinMap()[sid];
        if (!imgName.length) return;

        Class tcCls = NSClassFromString(@"CCTextureCache");
        SEL sharedSel = NSSelectorFromString(@"sharedTextureCache");
        SEL addImgSel = NSSelectorFromString(@"addImage:");
        if (!tcCls || ![tcCls respondsToSelector:sharedSel]) return;
        id tc = ((id (*)(Class, SEL))objc_msgSend)(tcCls, sharedSel);
        if (!tc || ![tc respondsToSelector:addImgSel]) return;

        id tex = ((id (*)(id, SEL, id))objc_msgSend)(tc, addImgSel, imgName);
        if (!tex) {
            NSString *base = [imgName stringByDeletingPathExtension];
            NSString *ext = [imgName pathExtension];
            NSString *full = [[NSBundle mainBundle] pathForResource:base ofType:(ext.length ? ext : @"png")];
            if (full.length) {
                tex = ((id (*)(id, SEL, id))objc_msgSend)(tc, addImgSel, full);
            }
        }
        if (!tex) return;

        SEL tempSel = NSSelectorFromString(@"setHasTemporarySkin:");
        if ([self respondsToSelector:tempSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, tempSel, NO);
        }
        SEL setTexSel = NSSelectorFromString(@"setSkinTexture:");
        if ([self respondsToSelector:setTexSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self, setTexSel, tex);
        }
    } @catch (...) {
    }
}

} // namespace

// MARK: - Floating Mod Menu UI

@interface AgarModMenuController : NSObject <UITextFieldDelegate>
@property (nonatomic, strong) UIButton *floatingButton;
@property (nonatomic, strong) UIButton *macroButton;
@property (nonatomic, strong) UIButton *emoteButton;
@property (nonatomic, strong) UIView *emoteBar;
@property (nonatomic, assign) BOOL macroButtonUserPositioned;
@property (nonatomic, assign) BOOL emoteButtonUserPositioned;
@property (nonatomic, strong) NSTimer *macroFireTimer;
@property (nonatomic, strong) NSTimer *hudVisibilityTimer;
@property (nonatomic, strong) UIView *backdropView;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UILabel *playerMassLabel;
@property (nonatomic, strong) UILabel *botMassLabel;
@property (nonatomic, strong) UILabel *botCountLabel;
@property (nonatomic, strong) UILabel *zoomLabel;
@property (nonatomic, strong) UILabel *burstLabel;
@property (nonatomic, strong) UILabel *intervalLabel;
@property (nonatomic, strong) UILabel *feedBotLabel;
@property (nonatomic, strong) UILabel *gameStateLabel;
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

- (void)attachIfNeeded {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = [self activeKeyWindow];
        if (!win) return;

        if (!self.floatingButton) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.frame = CGRectMake(18, 90, 48, 48);
            btn.layer.cornerRadius = 24;
            btn.layer.borderWidth = 2.0;
            btn.layer.borderColor = [UIColor colorWithRed:0.20 green:0.86 blue:0.55 alpha:0.95].CGColor;
            btn.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.13 alpha:0.88];
            btn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
            [btn setTitle:@"MOD" forState:UIControlStateNormal];
            [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            btn.layer.zPosition = 99999;

            [btn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
            [btn addGestureRecognizer:pan];
            self.floatingButton = btn;
        }

        if (!self.macroButton) {
            UIButton *mbtn = [UIButton buttonWithType:UIButtonTypeCustom];
            CGFloat defX = MAX(16.0, win.bounds.size.width - 102.0);
            CGFloat defY = MAX(90.0, win.bounds.size.height - 196.0);
            mbtn.frame = CGRectMake(defX, defY, 64, 64);
            mbtn.layer.cornerRadius = 32;
            mbtn.layer.borderWidth = 2.5;
            mbtn.layer.borderColor = [UIColor colorWithRed:0.20 green:0.88 blue:0.55 alpha:0.95].CGColor;
            mbtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.14 blue:0.10 alpha:0.82];
            mbtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
            [mbtn setTitle:@"MACRO" forState:UIControlStateNormal];
            [mbtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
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

        if (!self.emoteButton) {
            UIButton *ebtn = [UIButton buttonWithType:UIButtonTypeCustom];
            CGFloat defX = MAX(16.0, win.bounds.size.width - 168.0);
            CGFloat defY = MAX(90.0, win.bounds.size.height - 191.0);
            ebtn.frame = CGRectMake(defX, defY, 54, 54);
            ebtn.layer.cornerRadius = 27;
            ebtn.layer.borderWidth = 2.0;
            ebtn.layer.borderColor = [UIColor colorWithRed:0.95 green:0.75 blue:0.20 alpha:0.95].CGColor;
            ebtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.10 blue:0.05 alpha:0.84];
            UIImage *btnImg = [UIImage imageNamed:@"emoji_flash_tongue.png"];
            if (btnImg) {
                [ebtn setImage:btnImg forState:UIControlStateNormal];
                ebtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
                ebtn.imageEdgeInsets = UIEdgeInsetsMake(8, 8, 8, 8);
            } else {
                ebtn.titleLabel.font = [UIFont boldSystemFontOfSize:22];
                [ebtn setTitle:@"😜" forState:UIControlStateNormal];
            }
            ebtn.layer.zPosition = 99998;
            ebtn.hidden = YES;

            [ebtn addTarget:self action:@selector(onToggleEmoteMenu) forControlEvents:UIControlEventTouchUpInside];
            UIPanGestureRecognizer *epan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleEmoteDrag:)];
            [ebtn addGestureRecognizer:epan];
            self.emoteButton = ebtn;
        }

        if (!self.emoteBar) {
            UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 260, 50)];
            bar.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.94];
            bar.layer.cornerRadius = 25;
            bar.layer.borderWidth = 1.5;
            bar.layer.borderColor = [UIColor colorWithRed:0.95 green:0.75 blue:0.20 alpha:0.90].CGColor;
            bar.layer.zPosition = 99998;
            bar.hidden = YES;

            NSArray<NSDictionary *> *emotes = @[
                @{@"id": @"emoji_default", @"img": @"emoji_flash_tongue.png", @"title": @"😜"},
                @{@"id": @"emoji_scared",  @"img": @"emoji_scared.png",       @"title": @"😱"},
                @{@"id": @"emoji_poop",    @"img": @"emoji_poop.png",         @"title": @"💩"},
                @{@"id": @"emoji_cyber",   @"img": @"emoji_cyber.png",        @"title": @"🤖"},
                @{@"id": @"emoji_grinch",  @"img": @"emoji_grinch.png",       @"title": @"😈"}
            ];
            for (NSUInteger i = 0; i < emotes.count; i++) {
                UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
                b.frame = CGRectMake(10.0 + i * 48.0, 5.0, 40.0, 40.0);
                b.tag = (NSInteger)i;
                UIImage *eImg = [UIImage imageNamed:emotes[i][@"img"]];
                if (eImg) {
                    [b setImage:eImg forState:UIControlStateNormal];
                    b.imageView.contentMode = UIViewContentModeScaleAspectFit;
                    b.imageEdgeInsets = UIEdgeInsetsMake(3, 3, 3, 3);
                } else {
                    b.titleLabel.font = [UIFont systemFontOfSize:24];
                    [b setTitle:emotes[i][@"title"] forState:UIControlStateNormal];
                }
                [b addTarget:self action:@selector(onSelectEmote:) forControlEvents:UIControlEventTouchUpInside];
                [bar addSubview:b];
            }
            self.emoteBar = bar;
        }

        if (self.macroButton.superview != win) {
            [win addSubview:self.macroButton];
        }
        if (self.emoteButton.superview != win) {
            [win addSubview:self.emoteButton];
        }
        if (self.emoteBar.superview != win) {
            [win addSubview:self.emoteBar];
        }
        if (!self.macroButtonUserPositioned) {
            CGFloat defX = MAX(16.0, win.bounds.size.width - 102.0);
            CGFloat defY = MAX(90.0, win.bounds.size.height - 196.0);
            self.macroButton.frame = CGRectMake(defX, defY, 64, 64);
        }
        if (!self.emoteButtonUserPositioned) {
            CGFloat defX = MAX(16.0, win.bounds.size.width - 168.0);
            CGFloat defY = MAX(90.0, win.bounds.size.height - 191.0);
            self.emoteButton.frame = CGRectMake(defX, defY, 54, 54);
        }

        if (self.floatingButton.superview != win) {
            [win addSubview:self.floatingButton];
        }
        [win bringSubviewToFront:self.emoteButton];
        [win bringSubviewToFront:self.emoteBar];
        [win bringSubviewToFront:self.macroButton];
        [win bringSubviewToFront:self.floatingButton];
        if (self.backdropView && self.backdropView.superview == win) {
            [win bringSubviewToFront:self.backdropView];
        }
        if (!self.hudVisibilityTimer) {
            self.hudVisibilityTimer = [NSTimer scheduledTimerWithTimeInterval:0.35
                                                                       target:self
                                                                     selector:@selector(updateMacroButtonVisibility)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
        [self updateMacroButtonVisibility];
        AgarClearBlockingOverlays(win, self.floatingButton, self.backdropView);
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
    center.x = MAX(34, MIN(bounds.size.width - 34, center.x));
    center.y = MAX(48, MIN(bounds.size.height - 34, center.y));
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
    self.macroButton.backgroundColor = [UIColor colorWithRed:0.14 green:0.55 blue:0.32 alpha:0.95];
    self.macroButton.transform = CGAffineTransformMakeScale(0.93, 0.93);
    AgarFireMacroEjectOnce([self currentGameStateMachine]);

    [self.macroFireTimer invalidate];
    NSTimeInterval interval = MAX(10, MIN(cfg.macroIntervalMs, 250)) / 1000.0;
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
    self.macroButton.backgroundColor = [UIColor colorWithRed:0.06 green:0.14 blue:0.10 alpha:0.82];
    self.macroButton.transform = CGAffineTransformIdentity;
}

- (void)handleEmoteDrag:(UIPanGestureRecognizer *)pan {
    UIWindow *win = self.emoteButton.window;
    if (!win) return;
    CGPoint delta = [pan translationInView:win];
    CGPoint center = CGPointMake(self.emoteButton.center.x + delta.x,
                                 self.emoteButton.center.y + delta.y);
    CGRect bounds = win.bounds;
    center.x = MAX(30, MIN(bounds.size.width - 30, center.x));
    center.y = MAX(48, MIN(bounds.size.height - 30, center.y));
    self.emoteButton.center = center;
    self.emoteButtonUserPositioned = YES;
    [pan setTranslation:CGPointZero inView:win];
}

- (void)onToggleEmoteMenu {
    if (!self.emoteBar || !self.emoteButton) return;
    self.emoteBar.hidden = !self.emoteBar.hidden;
    if (!self.emoteBar.hidden && self.emoteButton.window) {
        CGRect wb = self.emoteButton.window.bounds;
        CGFloat bw = 260.0;
        CGFloat bh = 50.0;
        CGFloat bx = MAX(12.0, MIN(wb.size.width - bw - 12.0, self.emoteButton.center.x - bw * 0.5));
        CGFloat by = MAX(60.0, self.emoteButton.frame.origin.y - bh - 10.0);
        self.emoteBar.frame = CGRectMake(bx, by, bw, bh);
        [self.emoteButton.window bringSubviewToFront:self.emoteBar];
    }
}

- (void)onSelectEmote:(UIButton *)sender {
    static NSArray<NSString *> *emoteIds = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        emoteIds = @[@"emoji_default", @"emoji_scared", @"emoji_poop", @"emoji_cyber", @"emoji_grinch"];
    });
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)emoteIds.count) return;
    NSString *emojiId = emoteIds[(NSUInteger)idx];
    self.emoteBar.hidden = YES;

    id arena = sActiveArenaView;
    if (!arena) return;
    uint32_t ownerId = 0;
    Ivar ownIvar = class_getInstanceVariable([arena class], "_myCellOwnerId");
    if (ownIvar) {
        ownerId = *((uint32_t *)((uint8_t *)(__bridge void *)arena + ivar_getOffset(ownIvar)));
    }
    SEL qSel = NSSelectorFromString(@"queueOwnerIdDisplayingEmoji:emojiId:");
    if ([arena respondsToSelector:qSel]) {
        std::string cppId(emojiId.UTF8String);
        ((void (*)(id, SEL, unsigned int, const void *))objc_msgSend)(arena, qSel, ownerId, &cppId);
    }
}

- (void)updateMacroButtonVisibility {
    if (!self.macroButton) return;
    BOOL inArena = NO;
    BOOL panelClosed = (!self.backdropView || self.backdropView.hidden);
    if (panelClosed) {
        id sm = [self currentGameStateMachine];
        SEL topSel = NSSelectorFromString(@"currentStateInstance");
        if (sm && [sm respondsToSelector:topSel]) {
            id inst = ((id (*)(id, SEL))objc_msgSend)(sm, topSel);
            if (inst && [NSStringFromClass([inst class]) containsString:@"ArenaState"]) {
                inArena = YES;
            }
        }
    }
    BOOL showMacro = (inArena && AgarParityConfig.shared.macroEnabled);
    BOOL showEmote = (inArena && AgarParityConfig.shared.unlockAllEmojis);
    if (!showMacro && self.macroFireTimer) {
        [self onMacroButtonUp];
    }
    self.macroButton.hidden = !showMacro;
    if (self.emoteButton) self.emoteButton.hidden = !showEmote;
    if (!showEmote && self.emoteBar) self.emoteBar.hidden = YES;

    if (showMacro && !self.macroButtonUserPositioned && self.macroButton.window) {
        CGRect b = self.macroButton.window.bounds;
        CGFloat defX = MAX(16.0, b.size.width - 102.0);
        CGFloat defY = MAX(90.0, b.size.height - 196.0);
        if (fabs(self.macroButton.frame.origin.x - defX) > 2.0 || fabs(self.macroButton.frame.origin.y - defY) > 2.0) {
            self.macroButton.frame = CGRectMake(defX, defY, 64, 64);
        }
    }
    if (showEmote && !self.emoteButtonUserPositioned && self.emoteButton.window) {
        CGRect b = self.emoteButton.window.bounds;
        CGFloat defX = MAX(16.0, b.size.width - 168.0);
        CGFloat defY = MAX(90.0, b.size.height - 191.0);
        if (fabs(self.emoteButton.frame.origin.x - defX) > 2.0 || fabs(self.emoteButton.frame.origin.y - defY) > 2.0) {
            self.emoteButton.frame = CGRectMake(defX, defY, 54, 54);
        }
    }
}

- (void)togglePanel {
    if (self.backdropView && !self.backdropView.hidden) {
        [self closePanel];
    } else {
        [self openPanel];
    }
}

- (void)closePanel {
    [self.panelView endEditing:YES];
    self.backdropView.hidden = YES;
    [self.statusTimer invalidate];
    self.statusTimer = nil;
    [AgarParityConfig.shared save];
    [self updateMacroButtonVisibility];
}

- (void)openPanel {
    UIWindow *win = [self activeKeyWindow];
    if (!win) return;

    if (!self.backdropView) {
        [self buildPanelInWindow:win];
    }
    if (self.backdropView.superview != win) {
        [win addSubview:self.backdropView];
    }
    self.backdropView.frame = win.bounds;
    self.backdropView.hidden = NO;
    [self updateMacroButtonVisibility];
    [win bringSubviewToFront:self.backdropView];
    [win bringSubviewToFront:self.floatingButton];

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

- (UILabel *)sectionLabel:(NSString *)title {
    UILabel *l = [[UILabel alloc] init];
    l.text = title;
    l.font = [UIFont boldSystemFontOfSize:13];
    l.textColor = [UIColor colorWithRed:0.25 green:0.90 blue:0.60 alpha:1.0];
    return l;
}

- (UIView *)sliderRowWithTitle:(NSString *)title
                           min:(double)minVal
                           max:(double)maxVal
                         value:(double)curVal
                   valueLabel:(UILabel * __strong *)outLabel
                        action:(SEL)action {
    UIStackView *box = [[UIStackView alloc] init];
    box.axis = UILayoutConstraintAxisVertical;
    box.spacing = 2;

    UIStackView *top = [[UIStackView alloc] init];
    top.axis = UILayoutConstraintAxisHorizontal;
    top.distribution = UIStackViewDistributionEqualSpacing;

    UILabel *left = [[UILabel alloc] init];
    left.text = title;
    left.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    left.textColor = [UIColor whiteColor];

    UILabel *right = [[UILabel alloc] init];
    right.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
    right.textColor = [UIColor colorWithWhite:0.85 alpha:1.0];
    if (outLabel) *outLabel = right;

    [top addArrangedSubview:left];
    [top addArrangedSubview:right];

    UISlider *slider = [[UISlider alloc] init];
    slider.minimumValue = (float)minVal;
    slider.maximumValue = (float)maxVal;
    slider.value = (float)curVal;
    slider.minimumTrackTintColor = [UIColor colorWithRed:0.20 green:0.86 blue:0.55 alpha:1.0];
    [slider addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    [box addArrangedSubview:top];
    [box addArrangedSubview:slider];
    return box;
}

- (UIView *)toggleRowWithTitle:(NSString *)title isOn:(BOOL)isOn action:(SEL)action {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.distribution = UIStackViewDistributionEqualSpacing;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = title;
    lbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    lbl.textColor = [UIColor whiteColor];

    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = isOn;
    sw.onTintColor = [UIColor colorWithRed:0.20 green:0.86 blue:0.55 alpha:1.0];
    [sw addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    [row addArrangedSubview:lbl];
    [row addArrangedSubview:sw];
    return row;
}

- (UITextField *)styledFieldWithText:(NSString *)text placeholder:(NSString *)ph keyboard:(UIKeyboardType)kb {
    UITextField *tf = [[UITextField alloc] init];
    tf.text = text;
    tf.placeholder = ph;
    tf.keyboardType = kb;
    tf.delegate = self;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
    tf.textColor = [UIColor whiteColor];
    tf.font = [UIFont systemFontOfSize:13];
    tf.layer.cornerRadius = 6;
    tf.borderStyle = UITextBorderStyleRoundedRect;
    tf.inputAccessoryView = [self keyboardToolbar];
    return tf;
}

- (UIButton *)styledButton:(NSString *)title color:(UIColor *)color action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.backgroundColor = color;
    btn.layer.cornerRadius = 8;
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [btn.heightAnchor constraintEqualToConstant:36].active = YES;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)buildPanelInWindow:(UIWindow *)win {
    AgarParityConfig *cfg = AgarParityConfig.shared;

    UIView *bg = [[UIView alloc] initWithFrame:win.bounds];
    bg.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    bg.layer.zPosition = 99990;
    self.backdropView = bg;

    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.backgroundColor = [UIColor colorWithRed:0.09 green:0.11 blue:0.15 alpha:0.97];
    panel.layer.cornerRadius = 14;
    panel.layer.borderWidth = 1.5;
    panel.layer.borderColor = [UIColor colorWithRed:0.20 green:0.86 blue:0.55 alpha:0.65].CGColor;
    [bg addSubview:panel];
    self.panelView = panel;

    [NSLayoutConstraint activateConstraints:@[
        [panel.centerXAnchor constraintEqualToAnchor:bg.centerXAnchor],
        [panel.centerYAnchor constraintEqualToAnchor:bg.centerYAnchor],
        [panel.widthAnchor constraintLessThanOrEqualToConstant:400],
        [panel.widthAnchor constraintEqualToAnchor:bg.widthAnchor multiplier:0.90],
        [panel.heightAnchor constraintLessThanOrEqualToAnchor:bg.heightAnchor multiplier:0.82]
    ]];

    UIStackView *header = [[UIStackView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.axis = UILayoutConstraintAxisHorizontal;
    header.alignment = UIStackViewAlignmentCenter;
    header.distribution = UIStackViewDistributionEqualSpacing;

    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.text = @"Agar.io 1:1 Mod Menu";
    titleLbl.font = [UIFont boldSystemFontOfSize:16];
    titleLbl.textColor = [UIColor whiteColor];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeBtn setTitle:@"Close" forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [closeBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.45 blue:0.45 alpha:1.0] forState:UIControlStateNormal];
    [closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];

    [header addArrangedSubview:titleLbl];
    [header addArrangedSubview:closeBtn];
    [panel addSubview:header];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:scroll];

    NSLayoutConstraint *prefH = [panel.heightAnchor constraintEqualToConstant:500];
    prefH.priority = UILayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:panel.topAnchor constant:12],
        [header.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:16],
        [header.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-16],
        [scroll.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:10],
        [scroll.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-12],
        prefH
    ]];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-12],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-16],
        [stack.widthAnchor constraintEqualToAnchor:scroll.widthAnchor constant:-32]
    ]];

    [stack addArrangedSubview:[self sectionLabel:@"QUICK LAUNCH"]];
    UILabel *gsLbl = [[UILabel alloc] init];
    gsLbl.font = [UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightMedium];
    gsLbl.textColor = [UIColor colorWithWhite:0.85 alpha:1.0];
    gsLbl.numberOfLines = 6;
    gsLbl.text = @"State: ...";
    self.gameStateLabel = gsLbl;
    [stack addArrangedSubview:gsLbl];

    UIStackView *qlRow = [[UIStackView alloc] init];
    qlRow.axis = UILayoutConstraintAxisHorizontal;
    qlRow.spacing = 8;
    qlRow.distribution = UIStackViewDistributionFillEqually;
    [qlRow addArrangedSubview:[self styledButton:@"Play Offline Classic" color:[UIColor colorWithRed:0.15 green:0.68 blue:0.42 alpha:1.0] action:@selector(onQuickPlayOffline)]];
    [qlRow addArrangedSubview:[self styledButton:@"Main Menu" color:[UIColor colorWithRed:0.22 green:0.46 blue:0.82 alpha:1.0] action:@selector(onQuickMainMenu)]];
    [stack addArrangedSubview:qlRow];

    UIStackView *qlRow2 = [[UIStackView alloc] init];
    qlRow2.axis = UILayoutConstraintAxisHorizontal;
    qlRow2.spacing = 8;
    qlRow2.distribution = UIStackViewDistributionFillEqually;
    [qlRow2 addArrangedSubview:[self styledButton:@"Open Skins Shop" color:[UIColor colorWithRed:0.55 green:0.35 blue:0.78 alpha:1.0] action:@selector(onQuickSkins)]];
    [qlRow2 addArrangedSubview:[self styledButton:@"Clear Overlay" color:[UIColor colorWithRed:0.75 green:0.35 blue:0.20 alpha:1.0] action:@selector(onClearOverlay)]];
    [stack addArrangedSubview:qlRow2];

    [stack addArrangedSubview:[self sectionLabel:@"OFFLINE ENGINE & CAMERA"]];
    UILabel *l1 = nil, *l2 = nil, *l3 = nil, *l4 = nil;
    [stack addArrangedSubview:[self sliderRowWithTitle:@"Player Start Mass" min:10 max:2000 value:cfg.playerStartMass valueLabel:&l1 action:@selector(onPlayerMass:)]];
    [stack addArrangedSubview:[self sliderRowWithTitle:@"Bot Start Mass" min:10 max:500 value:cfg.botStartMass valueLabel:&l2 action:@selector(onBotMass:)]];
    [stack addArrangedSubview:[self sliderRowWithTitle:@"Bot Count" min:5 max:120 value:cfg.botCount valueLabel:&l3 action:@selector(onBotCount:)]];
    [stack addArrangedSubview:[self sliderRowWithTitle:@"Camera Zoom" min:0.35 max:2.0 value:cfg.zoomMultiplier valueLabel:&l4 action:@selector(onZoom:)]];
    self.playerMassLabel = l1;
    self.botMassLabel = l2;
    self.botCountLabel = l3;
    self.zoomLabel = l4;

    [stack addArrangedSubview:[self styledButton:@"Apply Offline Config (Live Reload)" color:[UIColor colorWithRed:0.18 green:0.52 blue:0.86 alpha:1.0] action:@selector(onApplyConfig)]];

    [stack addArrangedSubview:[self sectionLabel:@"MACRO & UNLOCKS"]];
    [stack addArrangedSubview:[self toggleRowWithTitle:@"Macro Eject Burst" isOn:cfg.macroEnabled action:@selector(onToggleMacro:)]];
    UILabel *l5 = nil, *l6 = nil;
    [stack addArrangedSubview:[self sliderRowWithTitle:@"Macro Burst Count" min:1 max:16 value:cfg.macroBurstCount valueLabel:&l5 action:@selector(onBurstCount:)]];
    [stack addArrangedSubview:[self sliderRowWithTitle:@"Macro Interval (ms)" min:20 max:150 value:cfg.macroIntervalMs valueLabel:&l6 action:@selector(onIntervalMs:)]];
    self.burstLabel = l5;
    self.intervalLabel = l6;

    [stack addArrangedSubview:[self toggleRowWithTitle:@"Unlock All Skins" isOn:cfg.unlockAllSkins action:@selector(onToggleSkins:)]];
    [stack addArrangedSubview:[self toggleRowWithTitle:@"Unlock All Emotes" isOn:cfg.unlockAllEmojis action:@selector(onToggleEmojis:)]];
    [stack addArrangedSubview:[self toggleRowWithTitle:@"3x Mass Boost Active" isOn:cfg.massBoostActive action:@selector(onToggleMassBoost:)]];
    [stack addArrangedSubview:[self toggleRowWithTitle:@"3x XP Boost Active" isOn:cfg.xpBoostActive action:@selector(onToggleXpBoost:)]];
    [stack addArrangedSubview:[self toggleRowWithTitle:@"Block Miniclip / Ad Servers" isOn:cfg.blockRealServers action:@selector(onToggleBlockServers:)]];

    UILabel *walletInfo = [[UILabel alloc] init];
    walletInfo.text = [NSString stringWithFormat:@"Level %ld | %lu Coins | %lu DNA",
                       (long)cfg.playerLevel, (unsigned long)cfg.freeCoins, (unsigned long)cfg.freeDNA];
    walletInfo.font = [UIFont systemFontOfSize:12];
    walletInfo.textColor = [UIColor colorWithRed:1.0 green:0.82 blue:0.30 alpha:1.0];
    [stack addArrangedSubview:walletInfo];

    [stack addArrangedSubview:[self sectionLabel:@"CUSTOM SERVER & PARTY (MacroProtocol v4)"]];
    self.hostField = [self styledFieldWithText:cfg.customServerHost placeholder:@"Host / IP (e.g. 192.168.1.50)" keyboard:UIKeyboardTypeURL];
    self.portField = [self styledFieldWithText:[NSString stringWithFormat:@"%ld", (long)cfg.customServerPort] placeholder:@"34567" keyboard:UIKeyboardTypeNumberPad];
    self.nickField = [self styledFieldWithText:cfg.playerNickname placeholder:@"Nickname" keyboard:UIKeyboardTypeDefault];
    self.partyField = [self styledFieldWithText:cfg.partyCode placeholder:@"Party Code (6 chars, blank=none)" keyboard:UIKeyboardTypeASCIICapable];
    self.partyField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    [stack addArrangedSubview:self.hostField];
    [stack addArrangedSubview:self.portField];
    [stack addArrangedSubview:self.nickField];
    [stack addArrangedSubview:self.partyField];

    UIStackView *partyRow = [[UIStackView alloc] init];
    partyRow.axis = UILayoutConstraintAxisHorizontal;
    partyRow.spacing = 6;
    partyRow.distribution = UIStackViewDistributionFillEqually;
    [partyRow addArrangedSubview:[self styledButton:@"Create Party" color:[UIColor colorWithRed:0.20 green:0.60 blue:0.78 alpha:1.0] action:@selector(onCreateParty)]];
    [partyRow addArrangedSubview:[self styledButton:@"Join Party" color:[UIColor colorWithRed:0.35 green:0.55 blue:0.85 alpha:1.0] action:@selector(onJoinParty)]];
    [partyRow addArrangedSubview:[self styledButton:@"Leave Party" color:[UIColor colorWithRed:0.50 green:0.30 blue:0.35 alpha:1.0] action:@selector(onLeaveParty)]];
    [stack addArrangedSubview:partyRow];

    UILabel *l7 = nil;
    [stack addArrangedSubview:[self sliderRowWithTitle:@"Custom Server Feed Bots" min:0 max:25 value:cfg.feedBotCount valueLabel:&l7 action:@selector(onFeedBots:)]];
    self.feedBotLabel = l7;

    UILabel *statusLbl = [[UILabel alloc] init];
    statusLbl.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
    statusLbl.textColor = [UIColor colorWithWhite:0.85 alpha:1.0];
    statusLbl.numberOfLines = 2;
    self.serverStatusLabel = statusLbl;
    [stack addArrangedSubview:statusLbl];

    UIStackView *btnRow1 = [[UIStackView alloc] init];
    btnRow1.axis = UILayoutConstraintAxisHorizontal;
    btnRow1.spacing = 8;
    btnRow1.distribution = UIStackViewDistributionFillEqually;
    [btnRow1 addArrangedSubview:[self styledButton:@"Connect" color:[UIColor colorWithRed:0.15 green:0.68 blue:0.42 alpha:1.0] action:@selector(onConnectServer)]];
    [btnRow1 addArrangedSubview:[self styledButton:@"Disconnect" color:[UIColor colorWithRed:0.65 green:0.25 blue:0.25 alpha:1.0] action:@selector(onDisconnectServer)]];
    [stack addArrangedSubview:btnRow1];

    UIStackView *btnRow2 = [[UIStackView alloc] init];
    btnRow2.axis = UILayoutConstraintAxisHorizontal;
    btnRow2.spacing = 8;
    btnRow2.distribution = UIStackViewDistributionFillEqually;
    [btnRow2 addArrangedSubview:[self styledButton:@"Respawn" color:[UIColor colorWithRed:0.28 green:0.44 blue:0.78 alpha:1.0] action:@selector(onRespawnServer)]];
    [btnRow2 addArrangedSubview:[self styledButton:@"Send Feed Bots" color:[UIColor colorWithRed:0.65 green:0.45 blue:0.15 alpha:1.0] action:@selector(onSendFeedBots)]];
    [stack addArrangedSubview:btnRow2];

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
    self.feedBotLabel.text = [NSString stringWithFormat:@"%ld", (long)cfg.feedBotCount];
}

- (void)onPlayerMass:(UISlider *)s { AgarParityConfig.shared.playerStartMass = round(s.value / 5.0) * 5.0; [self updateSliderLabels]; }
- (void)onBotMass:(UISlider *)s { AgarParityConfig.shared.botStartMass = round(s.value / 5.0) * 5.0; [self updateSliderLabels]; }
- (void)onBotCount:(UISlider *)s { AgarParityConfig.shared.botCount = (NSInteger)llroundf(s.value); [self updateSliderLabels]; }
- (void)onZoom:(UISlider *)s { AgarParityConfig.shared.zoomMultiplier = s.value; [self updateSliderLabels]; }
- (void)onBurstCount:(UISlider *)s { AgarParityConfig.shared.macroBurstCount = (NSInteger)llroundf(s.value); [self updateSliderLabels]; }
- (void)onIntervalMs:(UISlider *)s { AgarParityConfig.shared.macroIntervalMs = (NSInteger)(round(s.value / 5.0) * 5.0); [self updateSliderLabels]; }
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
    [self syncServerFieldsToConfig];
    if (self.hostField.text.length > 0) [self onConnectServer];
    else self.serverStatusLabel.text = [NSString stringWithFormat:@"Party created: %@ (enter host to connect)", code];
}

- (void)onJoinParty {
    [self syncServerFieldsToConfig];
    if (self.hostField.text.length > 0) [self onConnectServer];
    else self.serverStatusLabel.text = [NSString stringWithFormat:@"Party set: %@ (enter host to connect)", AgarParityConfig.shared.partyCode];
}

- (void)onLeaveParty {
    self.partyField.text = @"";
    [self syncServerFieldsToConfig];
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
    AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.backdropView);
    [self refreshServerStatus];
}

- (void)onQuickPlayOffline {
    [self closePanel];
    AgarEnsurePostLoginServices();
    [AgarParityConfig.shared save];
    [self reloadGameplaySettingsNow];
    AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.backdropView);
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
    AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.backdropView);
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
        AgarClearBlockingOverlays([self activeKeyWindow], self.floatingButton, self.backdropView);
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

static id AgarPanelIvarObj(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar iv = class_getInstanceVariable([obj class], name);
    return iv ? object_getIvar(obj, iv) : nil;
}

static BOOL AgarNodeVisibleFlag(id node) {
    if (!node) return NO;
    SEL isVisSel = NSSelectorFromString(@"visible");
    if ([node respondsToSelector:isVisSel]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(node, isVisSel);
    }
    return NO;
}

- (void)refreshServerStatus {
    id sm = [self currentGameStateMachine];
    if (sm) {
        SEL curSel = NSSelectorFromString(@"currentState");
        SEL topSel = NSSelectorFromString(@"currentStateInstance");
        unsigned int curId = [sm respondsToSelector:curSel] ? ((unsigned int (*)(id, SEL))objc_msgSend)(sm, curSel) : 0;
        id inst = [sm respondsToSelector:topSel] ? ((id (*)(id, SEL))objc_msgSend)(sm, topSel) : nil;
        NSString *clsName = inst ? NSStringFromClass([inst class]) : @"none";

        NSString *extra = @"";
        if (curId == 1 && inst) {
            id mv = AgarPanelIvarObj(inst, "_menuMainView");
            id mmNode = AgarPanelIvarObj(mv, "_menuMain");
            id inpNode = AgarPanelIvarObj(mv, "_inputBox");
            id mgr = (mv && [mv respondsToSelector:NSSelectorFromString(@"userObject")])
                ? ((id (*)(id, SEL))objc_msgSend)(mv, NSSelectorFromString(@"userObject")) : nil;
            NSString *seq = (mgr && [mgr respondsToSelector:NSSelectorFromString(@"runningSequenceName")])
                ? ((id (*)(id, SEL))objc_msgSend)(mgr, NSSelectorFromString(@"runningSequenceName")) : @"nil";
            NSUInteger chCount = (mmNode && [mmNode respondsToSelector:NSSelectorFromString(@"children")])
                ? [((id (*)(id, SEL))objc_msgSend)(mmNode, NSSelectorFromString(@"children")) count] : 0;
            extra = [NSString stringWithFormat:@"\nviewVis=%d menuVis=%d(%lu) inVis=%d seq=%@",
                     AgarNodeVisibleFlag(mv), AgarNodeVisibleFlag(mmNode), (unsigned long)chCount,
                     AgarNodeVisibleFlag(inpNode), seq ?: @"nil"];
        }
        NSString *uiSummary = @"";
        UIWindow *win = [self activeKeyWindow];
        UIView *rootV = win.rootViewController.view;
        if ([win.rootViewController isKindOfClass:[UINavigationController class]]) {
            UIViewController *topVC = ((UINavigationController *)win.rootViewController).topViewController;
            if (topVC) rootV = topVC.view;
        }
        if (rootV) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (UIView *sub in rootV.subviews) {
                if (sub == self.floatingButton || sub == self.backdropView) continue;
                if (!sub.hidden && sub.alpha > 0.01) {
                    [parts addObject:[NSString stringWithFormat:@"%@(%.0fx%.0f)",
                                      NSStringFromClass([sub class]), sub.frame.size.width, sub.frame.size.height]];
                }
            }
            uiSummary = [NSString stringWithFormat:@"\nUI: %@", parts.count ? [parts componentsJoinedByString:@", "] : @"empty"];
        }

        NSString *ccSummary = @"";
        id dir = AgarGetCCDirector();
        id scene = (dir && [dir respondsToSelector:NSSelectorFromString(@"runningScene")])
            ? ((id (*)(id, SEL))objc_msgSend)(dir, NSSelectorFromString(@"runningScene")) : nil;
        if (scene) {
            NSMutableArray<NSString *> *ccParts = [NSMutableArray array];
            SEL chSel = NSSelectorFromString(@"children");
            SEL zSel = NSSelectorFromString(@"zOrder");
            NSArray *topCh = [scene respondsToSelector:chSel] ? ((id (*)(id, SEL))objc_msgSend)(scene, chSel) : nil;
            for (id n in topCh) {
                if (!AgarNodeVisibleFlag(n)) continue;
                NSInteger z = [n respondsToSelector:zSel] ? ((NSInteger (*)(id, SEL))objc_msgSend)(n, zSel) : 0;
                [ccParts addObject:[NSString stringWithFormat:@"%@(z%ld)", NSStringFromClass([n class]), (long)z]];
                NSArray *subCh = [n respondsToSelector:chSel] ? ((id (*)(id, SEL))objc_msgSend)(n, chSel) : nil;
                for (id s in subCh) {
                    if (!AgarNodeVisibleFlag(s)) continue;
                    NSInteger sz = [s respondsToSelector:zSel] ? ((NSInteger (*)(id, SEL))objc_msgSend)(s, zSel) : 0;
                    [ccParts addObject:[NSString stringWithFormat:@" >%@(z%ld)", NSStringFromClass([s class]), (long)sz]];
                    if (ccParts.count >= 10) break;
                }
                if (ccParts.count >= 10) break;
            }
            ccSummary = [NSString stringWithFormat:@"\nCC: %@", ccParts.count ? [ccParts componentsJoinedByString:@" "] : @"none"];
        }

        self.gameStateLabel.text = [NSString stringWithFormat:@"State: %u (%@)%@%@%@", curId, clsName, extra, uiSummary, ccSummary];
    } else {
        self.gameStateLabel.text = @"State: unavailable";
    }

    AgarMacroServerClient *c = AgarMacroServerClient.shared;
    self.serverStatusLabel.text = [NSString stringWithFormat:@"%@\nPing: %.0f ms | Server Mass: %.0f (%ld cells)",
                                   c.statusText ?: @"Disconnected",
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

    // 1b. Custom offline bot names & bundled local skin textures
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
    }

    // 4. Offline Arena update hook
    Class offlineState = NSClassFromString(@"OfflineModeArenaState");
    if (offlineState) {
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
