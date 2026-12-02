#import "AgarParityConfig.h"
#import "AgarSwizzle.h"
#import "AgarMacroServerClient.h"
#import <Foundation/Foundation.h>
#import <string>
#import <vector>
#import <algorithm>
#import <cctype>

static id GetSharedApplication(void) {
    Class appCls = NSClassFromString(@"Application");
    if (!appCls) return nil;
    SEL sel = NSSelectorFromString(@"sharedApplication");
    if (![appCls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(appCls, sel);
}

static id GetStateMachine(void) {
    id app = GetSharedApplication();
    if (!app) return nil;
    SEL smSel = NSSelectorFromString(@"stateMachine");
    if (![app respondsToSelector:smSel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(app, smSel);
}

static std::string LowercaseCopy(const std::string &in) {
    std::string out = in;
    std::transform(out.begin(), out.end(), out.begin(), [](unsigned char c){ return (char)std::tolower(c); });
    return out;
}

static BOOL ShouldBlockRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    NSString *host = url.host;
    if (!host.length || ![AgarParityConfig shared].blockRealServers) return NO;
    NSString *lh = host.lowercaseString;
    NSString *custom = [AgarParityConfig shared].customServerHost.lowercaseString;
    if (custom.length && [lh isEqualToString:custom]) return NO;
    if ([lh isEqualToString:@"localhost"] || [lh isEqualToString:@"127.0.0.1"] ||
        [lh hasPrefix:@"192.168."] || [lh hasPrefix:@"10."] || [lh hasPrefix:@"172.16."]) {
        return NO;
    }

    NSString *fullUrl = url.absoluteString.lowercaseString ?: @"";
    NSString *path = url.path.lowercaseString ?: @"";

    static NSArray<NSString *> *adAndAnalyticsTokens = nil;
    static NSArray<NSString *> *assetAllowExts = nil;
    static NSArray<NSString *> *assetAllowTokens = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        adAndAnalyticsTokens = @[
            @"applovin", @"tapjoy", @"inmobi", @"moloco", @"ironsrc", @"supersonicads",
            @"vungle", @"unityads", @"unity3d", @"doubleclick", @"googlesyndication",
            @"googleadservices", @"admob", @"app-measurement", @"firebase", @"crashlytics",
            @"datadog", @"appsflyer", @"adjust.com", @"chartboost", @"bidmachine",
            @"appodeal", @"omid", @"moatads", @"facebook.com", @"graph.facebook",
            @"mintegral", @"mtgglobals"
        ];
        assetAllowExts = @[
            @".png", @".jpg", @".jpeg", @".webp", @".atlas",
            @".skel", @".plist", @".zip", @".bin", @".ccbi"
        ];
        assetAllowTokens = @[
            @"skin", @"emoji", @"cdn", @"static", @"assets",
            @"cloudfront", @"akamai", @"fastly"
        ];
    });

    for (NSString *tok in adAndAnalyticsTokens) {
        if ([lh containsString:tok]) return YES;
    }
    for (NSString *ext in assetAllowExts) {
        if ([path hasSuffix:ext]) return NO;
    }
    for (NSString *tok in assetAllowTokens) {
        if ([fullUrl containsString:tok]) return NO;
    }

    if ([lh containsString:@"miniclip"] || [lh containsString:@"agar.io"] || [lh containsString:@"agario"]) {
        return YES;
    }
    return NO;
}

// MARK: - NSURLProtocol + NSURLSessionConfiguration network stripper

@interface AgarHostBlockerProtocol : NSURLProtocol
@end

@implementation AgarHostBlockerProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    return ShouldBlockRequest(request);
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    NSError *err = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    [self.client URLProtocol:self didFailWithError:err];
}

- (void)stopLoading {}

@end

static IMP gOrigDefaultSessionConfig = NULL;
static IMP gOrigEphemeralSessionConfig = NULL;

static NSURLSessionConfiguration *InjectBlockerProtocol(NSURLSessionConfiguration *cfg) {
    if (!cfg) return cfg;
    Class protoCls = [AgarHostBlockerProtocol class];
    NSArray<Class> *existing = cfg.protocolClasses;
    if (![existing containsObject:protoCls]) {
        NSMutableArray<Class> *updated = [NSMutableArray arrayWithObject:protoCls];
        if (existing) [updated addObjectsFromArray:existing];
        cfg.protocolClasses = updated;
    }
    return cfg;
}

static NSURLSessionConfiguration *Agar_defaultSessionConfig(Class self, SEL _cmd) {
    NSURLSessionConfiguration *cfg = gOrigDefaultSessionConfig
        ? ((NSURLSessionConfiguration * (*)(Class, SEL))gOrigDefaultSessionConfig)(self, _cmd)
        : nil;
    return InjectBlockerProtocol(cfg);
}

static NSURLSessionConfiguration *Agar_ephemeralSessionConfig(Class self, SEL _cmd) {
    NSURLSessionConfiguration *cfg = gOrigEphemeralSessionConfig
        ? ((NSURLSessionConfiguration * (*)(Class, SEL))gOrigEphemeralSessionConfig)(self, _cmd)
        : nil;
    return InjectBlockerProtocol(cfg);
}

// MARK: - Login bypass & Offline routing

static IMP gOrigGoToState = NULL;
static IMP gOrigGoToStateCond = NULL;
static IMP gOrigPlayAppropriate = NULL;
static IMP gOrigOfflineHandleParams = NULL;
static IMP gOrigMenuMainEnter = NULL;

static void AgarDismissLoadingIfPresent(id sm) {
    if (!sm) return;
    SEL onStackSel = NSSelectorFromString(@"isStateOnStack:");
    SEL instSel = NSSelectorFromString(@"instanceOfState:");
    SEL leaveSel = NSSelectorFromString(@"leaveApplicationStateFromTop:");
    SEL dismissSel = NSSelectorFromString(@"markForDismiss");
    if ([sm respondsToSelector:onStackSel]) {
        BOOL hasLoading = ((BOOL (*)(id, SEL, unsigned int))objc_msgSend)(sm, onStackSel, 45);
        if (hasLoading) {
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
}

extern "C" void AgarEnsurePostLoginServices(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id app = GetSharedApplication();
        SEL initPostSel = NSSelectorFromString(@"initializePostLoginServices");
        if (app && [app respondsToSelector:initPostSel]) {
            ((void (*)(id, SEL))objc_msgSend)(app, initPostSel);
        }
        Class usCls = NSClassFromString(@"UserSettings");
        SEL usSharedSel = NSSelectorFromString(@"userSettings");
        if (usCls && [usCls respondsToSelector:usSharedSel]) {
            id us = ((id (*)(Class, SEL))objc_msgSend)(usCls, usSharedSel);
            if (us) {
                SEL loadDefSel = NSSelectorFromString(@"loadDefaultSettings:");
                if ([us respondsToSelector:loadDefSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(us, loadDefSel, NO);
                SEL setSkinsSel = NSSelectorFromString(@"setShowSkins:");
                if ([us respondsToSelector:setSkinsSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(us, setSkinsSel, YES);
                SEL setEmojiSel = NSSelectorFromString(@"setShowEmojiWidget:");
                if ([us respondsToSelector:setEmojiSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(us, setEmojiSel, YES);
                SEL setNickSel = NSSelectorFromString(@"setShowNicknames:");
                if ([us respondsToSelector:setNickSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(us, setNickSel, YES);
                SEL setMassSel = NSSelectorFromString(@"setShowMass:");
                if ([us respondsToSelector:setMassSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(us, setMassSel, YES);
            }
        }
    });
}

static id AgarSafeObjectIvar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return nil;
    return object_getIvar(obj, ivar);
}

static void AgarForceNodeVisible(id node) {
    if (!node) return;
    SEL visSel = NSSelectorFromString(@"setVisible:");
    if ([node respondsToSelector:visSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(node, visSel, YES);
    }
    SEL opSel = NSSelectorFromString(@"setOpacity:");
    if ([node respondsToSelector:opSel]) {
        ((void (*)(id, SEL, uint8_t))objc_msgSend)(node, opSel, (uint8_t)255);
    }
}

extern "C" void AgarKickMenuMainVisibleObj(id mm) {
    if (!mm) return;
    Ivar enIvar = class_getInstanceVariable([mm class], "_enablePlayButtons");
    if (enIvar) {
        *((BOOL *)((uint8_t *)(__bridge void *)mm + ivar_getOffset(enIvar))) = YES;
    }

    id view = AgarSafeObjectIvar(mm, "_menuMainView");
    if (view) {
        AgarForceNodeVisible(view);
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_menuMain"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_inputBox"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_staticPlayButtonsContainer"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_playButtonsScrollNode"));

        SEL uoSel = NSSelectorFromString(@"userObject");
        if ([view respondsToSelector:uoSel]) {
            id animMgr = ((id (*)(id, SEL))objc_msgSend)(view, uoSel);
            SEL runSeqSel = NSSelectorFromString(@"runAnimationsForSequenceNamed:");
            if (animMgr && [animMgr respondsToSelector:runSeqSel]) {
                ((void (*)(id, SEL, id))objc_msgSend)(animMgr, runSeqSel, @"enter");
            }
        }
    }

    SEL enterAnimSel = NSSelectorFromString(@"enterAnimation");
    SEL enableInputSel = NSSelectorFromString(@"enableInput");
    if ([mm respondsToSelector:enterAnimSel]) {
        ((void (*)(id, SEL))objc_msgSend)(mm, enterAnimSel);
    }
    if ([mm respondsToSelector:enableInputSel]) {
        ((void (*)(id, SEL))objc_msgSend)(mm, enableInputSel);
    }
}

static void AgarKickMenuMainVisible(id mm) {
    AgarKickMenuMainVisibleObj(mm);
}

static void AgarForceShowMainMenu(void) {
    AgarEnsurePostLoginServices();
    id sm = GetStateMachine();
    if (!sm) return;
    AgarDismissLoadingIfPresent(sm);
    ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, NSSelectorFromString(@"goToApplicationState:"), 1);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id curSm = GetStateMachine();
        if (!curSm) return;
        AgarDismissLoadingIfPresent(curSm);
        SEL instSel = NSSelectorFromString(@"instanceOfState:");
        if ([curSm respondsToSelector:instSel]) {
            id mm = ((id (*)(id, SEL, unsigned int))objc_msgSend)(curSm, instSel, 1);
            AgarKickMenuMainVisibleObj(mm);
        }
    });
}

static double Agar_menuMainEnter(id self, SEL _cmd, unsigned long long prevState, BOOL fromStack) {
    double r = gOrigMenuMainEnter
        ? ((double (*)(id, SEL, unsigned long long, BOOL))gOrigMenuMainEnter)(self, _cmd, prevState, fromStack)
        : 0.0;
    __weak id weakMM = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AgarDismissLoadingIfPresent(GetStateMachine());
        AgarKickMenuMainVisible(weakMM);
    });
    return r;
}

static void Agar_goToApplicationState(id self, SEL _cmd, unsigned int stateId) {
    // Redirect MenuLogin (4) -> MenuMain (1)
    if (stateId == 4) stateId = 1;
    if (gOrigGoToState) ((void (*)(id, SEL, unsigned int))gOrigGoToState)(self, _cmd, stateId);
}

static void Agar_goToApplicationStateCond(id self, SEL _cmd, unsigned int stateId, id block) {
    if (stateId == 4) stateId = 1;
    if (gOrigGoToStateCond) ((void (*)(id, SEL, unsigned int, id))gOrigGoToStateCond)(self, _cmd, stateId, block);
}

static void Agar_showMenuConn(id self, SEL _cmd, BOOL connected) {
    (void)self; (void)_cmd; (void)connected;
    AgarForceShowMainMenu();
}

static void Agar_showMenuNoConn(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    AgarForceShowMainMenu();
}

static void Agar_showMenuAutoLogin(id self, SEL _cmd, BOOL autoLogin) {
    (void)self; (void)_cmd; (void)autoLogin;
    AgarForceShowMainMenu();
}

static void Agar_playAppropriateClassicGameMode(id self, SEL _cmd) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.customServerEnabled) {
        [[AgarMacroServerClient shared] connectToHost:cfg.customServerHost
                                                 port:(uint16_t)cfg.customServerPort
                                             nickname:cfg.playerNickname
                                                 skin:@""];
    }
    if (cfg.blockRealServers) {
        SEL offlineSel = NSSelectorFromString(@"playOfflineClassicGame");
        if ([self respondsToSelector:offlineSel]) {
            ((void (*)(id, SEL))objc_msgSend)(self, offlineSel);
            return;
        }
    }
    if (gOrigPlayAppropriate) ((void (*)(id, SEL))gOrigPlayAppropriate)(self, _cmd);
}

static void Agar_markToShowAd(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    // Strip interstitial ad triggers cleanly
}

static void Agar_offlineHandleParams(id self, SEL _cmd, id dict) {
    if ([dict isKindOfClass:[NSDictionary class]] && dict[@"showInterstitialOnGameOver"] != nil) {
        NSMutableDictionary *mut = [dict mutableCopy];
        mut[@"showInterstitialOnGameOver"] = @(NO);
        dict = mut;
    }
    if (gOrigOfflineHandleParams) ((void (*)(id, SEL, id))gOrigOfflineHandleParams)(self, _cmd, dict);
}

// MARK: - MenuMain mode unlocks & ad polling disable

static void Agar_noopVoid(id self, SEL _cmd) { (void)self; (void)_cmd; }
static void Agar_noopArg1(id self, SEL _cmd, unsigned long long arg) { (void)self; (void)_cmd; (void)arg; }
static BOOL Agar_alwaysYES(id self, SEL _cmd) { (void)self; (void)_cmd; return YES; }
static BOOL Agar_alwaysNO(id self, SEL _cmd) { (void)self; (void)_cmd; return NO; }

static void Agar_playButtonCallback(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    id sm = GetStateMachine();
    if (sm) {
        SEL playSel = NSSelectorFromString(@"playAppropriateClassicGameMode");
        if ([sm respondsToSelector:playSel]) {
            ((void (*)(id, SEL))objc_msgSend)(sm, playSel);
        }
    }
}

// MARK: - UserInfo Level / FTUE / Boosts & UserSettings offline hooks

static IMP gOrigUserInfoLevel = NULL;
static IMP gOrigUserInfoJoinedLevel = NULL;
static IMP gOrigUserInfoHasActiveBoost = NULL;
static IMP gOrigUserSettingsShowEmoji = NULL;

static int Agar_userInfoLevel(id self, SEL _cmd) {
    int orig = gOrigUserInfoLevel ? ((int (*)(id, SEL))gOrigUserInfoLevel)(self, _cmd) : 1;
    int target = (int)MAX(10, [AgarParityConfig shared].playerLevel);
    return MAX(orig, target);
}

static int Agar_userInfoJoinedLevel(id self, SEL _cmd) {
    int orig = gOrigUserInfoJoinedLevel ? ((int (*)(id, SEL))gOrigUserInfoJoinedLevel)(self, _cmd) : 1;
    int target = (int)MAX(10, [AgarParityConfig shared].playerLevel);
    return MAX(orig, target);
}

static BOOL Agar_userInfoHasActiveBoost(id self, SEL _cmd, int boostType) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (boostType == 1 && cfg.xpBoostActive) return YES;
    if (boostType == 2 && cfg.massBoostActive) return YES;
    return gOrigUserInfoHasActiveBoost ? ((BOOL (*)(id, SEL, int))gOrigUserInfoHasActiveBoost)(self, _cmd, boostType) : NO;
}

static BOOL Agar_userSettingsShowEmoji(id self, SEL _cmd) {
    if ([AgarParityConfig shared].unlockAllEmojis) return YES;
    return gOrigUserSettingsShowEmoji ? ((BOOL (*)(id, SEL))gOrigUserSettingsShowEmoji)(self, _cmd) : NO;
}

static void Agar_userSettingsMaybeUpdateServer(id self, SEL _cmd) {
    (void)_cmd;
    SEL ackSel = NSSelectorFromString(@"acknowledgeSettings");
    if (self && [self respondsToSelector:ackSel]) {
        ((void (*)(id, SEL))objc_msgSend)(self, ackSel);
    }
}

static void Agar_menuMassButtonCallback(id self, SEL _cmd) {
    (void)_cmd;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    cfg.massBoostActive = !cfg.massBoostActive;
    [cfg save];
    SEL updSel = NSSelectorFromString(@"updateBoostButtons");
    if (self && [self respondsToSelector:updSel]) ((void (*)(id, SEL))objc_msgSend)(self, updSel);
}

static void Agar_menuXpButtonCallback(id self, SEL _cmd) {
    (void)_cmd;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    cfg.xpBoostActive = !cfg.xpBoostActive;
    [cfg save];
    SEL updSel = NSSelectorFromString(@"updateBoostButtons");
    if (self && [self respondsToSelector:updSel]) ((void (*)(id, SEL))objc_msgSend)(self, updSel);
}

// MARK: - UserWallet free coins, DNA, skins, potions, boosts & emojis

static IMP gOrigQuantityOwnedOf = NULL;
static IMP gOrigQuantityOwnedWith = NULL;
static IMP gOrigCreateSkinTokens = NULL;

static unsigned long long Agar_quantityOwnedOf(id self, SEL _cmd, const void *cppStrPtr) {
    unsigned long long orig = gOrigQuantityOwnedOf
        ? ((unsigned long long (*)(id, SEL, const void *))gOrigQuantityOwnedOf)(self, _cmd, cppStrPtr)
        : 0;
    if (!cppStrPtr) return orig;
    @try {
        const std::string *str = (const std::string *)cppStrPtr;
        if (str->size() >= 256) return orig;
        std::string lower = LowercaseCopy(*str);
        AgarParityConfig *cfg = [AgarParityConfig shared];
        if (lower.find("coin") != std::string::npos || lower == "softcurrency_0") {
            return MAX(orig, (unsigned long long)cfg.freeCoins);
        }
        if (lower.find("dna") != std::string::npos || lower == "softcurrency_1") {
            return MAX(orig, (unsigned long long)cfg.freeDNA);
        }
        if (lower.find("potion") != std::string::npos || lower.find("boost") != std::string::npos ||
            lower.find("token") != std::string::npos || lower.find("ticket") != std::string::npos ||
            lower.find("slot") != std::string::npos || lower.find("key") != std::string::npos) {
            return MAX(orig, 99ULL);
        }
        if (cfg.unlockAllSkins && lower.find("skin") != std::string::npos) {
            return MAX(orig, 1ULL);
        }
        if (cfg.unlockAllEmojis && lower.find("emoji") != std::string::npos) {
            return MAX(orig, 1ULL);
        }
        if (cfg.unlockAllSkins && cfg.unlockAllEmojis && !lower.empty()) {
            return MAX(orig, 1ULL);
        }
    } @catch (...) {
        return orig;
    }
    return orig;
}

static unsigned long long Agar_quantityOwnedWith(id self, SEL _cmd, const void *cppVecPtr) {
    unsigned long long orig = gOrigQuantityOwnedWith
        ? ((unsigned long long (*)(id, SEL, const void *))gOrigQuantityOwnedWith)(self, _cmd, cppVecPtr)
        : 0;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.unlockAllSkins || cfg.unlockAllEmojis) {
        return MAX(orig, 1ULL);
    }
    return orig;
}

static unsigned long long Agar_quantityCreateTokens(id self, SEL _cmd) {
    unsigned long long orig = gOrigCreateSkinTokens
        ? ((unsigned long long (*)(id, SEL))gOrigCreateSkinTokens)(self, _cmd)
        : 0;
    return [AgarParityConfig shared].unlockAllSkins ? MAX(orig, 999ULL) : orig;
}

void AgarInstallOfflineAndUnlockHooks(void) {
    // Safe NSURLProtocol network blocking (compatible with NSURLSession class cluster)
    [NSURLProtocol registerClass:[AgarHostBlockerProtocol class]];
    Class cfgCls = [NSURLSessionConfiguration class];
    AgarSwizzleClass(cfgCls, @selector(defaultSessionConfiguration), (IMP)Agar_defaultSessionConfig, &gOrigDefaultSessionConfig);
    AgarSwizzleClass(cfgCls, @selector(ephemeralSessionConfiguration), (IMP)Agar_ephemeralSessionConfig, &gOrigEphemeralSessionConfig);

    // StateMachine + Login bypass
    Class smCls = NSClassFromString(@"StateMachine");
    if (smCls) {
        AgarSwizzleInstance(smCls, NSSelectorFromString(@"goToApplicationState:"), (IMP)Agar_goToApplicationState, &gOrigGoToState);
        AgarSwizzleInstance(smCls, NSSelectorFromString(@"goToApplicationState:withConditionBlock:"), (IMP)Agar_goToApplicationStateCond, &gOrigGoToStateCond);
        AgarSwizzleInstance(smCls, NSSelectorFromString(@"playAppropriateClassicGameMode"), (IMP)Agar_playAppropriateClassicGameMode, &gOrigPlayAppropriate);
        AgarSwizzleInstance(smCls, NSSelectorFromString(@"markToShowAd"), (IMP)Agar_markToShowAd, NULL);
    }

    Class loginCls = NSClassFromString(@"MenuLogin");
    if (loginCls) {
        AgarSwizzleClass(loginCls, NSSelectorFromString(@"showMenuWithConnectionState:"), (IMP)Agar_showMenuConn, NULL);
        AgarSwizzleClass(loginCls, NSSelectorFromString(@"showMenuWithNoConnection"), (IMP)Agar_showMenuNoConn, NULL);
        AgarSwizzleClass(loginCls, NSSelectorFromString(@"showMenuWithAutoLogin:"), (IMP)Agar_showMenuAutoLogin, NULL);
    }

    Class menuMainCls = NSClassFromString(@"MenuMain");
    if (menuMainCls) {
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"maybeLockPlayButtons"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"startAdsPolling"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"canPlayBattleRoyale"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"canPlayRush"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"canPlayBurst"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"updateNewsfeedButton"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"updateFriendsOnlineCounter"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"updateSkinEditorSpeechBubble"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"updateSeasonsSpeechBubble"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"updateSeasonsPotionsSpeechBubble"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"updateQuestTrackerEntryPoint"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"maybePreloadInterstitial"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"maybeShowSpeechBubbleInMainMenu:"), (IMP)Agar_noopArg1, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"shouldShowSeasonsSpeechBubble"), (IMP)Agar_alwaysNO, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"shouldShowSeasonsPotionsSpeechBubble"), (IMP)Agar_alwaysNO, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"playButtonCallback"), (IMP)Agar_playButtonCallback, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"massButtonCallback"), (IMP)Agar_menuMassButtonCallback, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"xpButtonCallback"), (IMP)Agar_menuXpButtonCallback, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"enterWithPreviousState:fromStack:"), (IMP)Agar_menuMainEnter, &gOrigMenuMainEnter);
    }

    Class userInfoCls = NSClassFromString(@"UserInfo");
    if (userInfoCls) {
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"level"), (IMP)Agar_userInfoLevel, &gOrigUserInfoLevel);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"gameJoinedLevel"), (IMP)Agar_userInfoJoinedLevel, &gOrigUserInfoJoinedLevel);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"isPayingUser"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"hasActiveBoostWithType:"), (IMP)Agar_userInfoHasActiveBoost, &gOrigUserInfoHasActiveBoost);
    }

    Class userSettingsCls = NSClassFromString(@"UserSettings");
    if (userSettingsCls) {
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"maybeUpdateSettingsOnServer"), (IMP)Agar_userSettingsMaybeUpdateServer, NULL);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"unknownSkinFallbackEquip"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"showEmojiWidget"), (IMP)Agar_userSettingsShowEmoji, &gOrigUserSettingsShowEmoji);
    }

    Class menuMainViewCls = NSClassFromString(@"MenuMainView");
    if (menuMainViewCls) {
        AgarSwizzleInstance(menuMainViewCls, NSSelectorFromString(@"skipEnterAnimation"), (IMP)Agar_alwaysNO, NULL);
    }

    Class offlineStateCls = NSClassFromString(@"OfflineModeArenaState");
    if (offlineStateCls) {
        AgarSwizzleInstance(offlineStateCls, NSSelectorFromString(@"handleParameters:"), (IMP)Agar_offlineHandleParams, &gOrigOfflineHandleParams);
    }

    Class emojiCls = NSClassFromString(@"EmojiWidget");
    if (emojiCls) {
        AgarSwizzleClass(emojiCls, NSSelectorFromString(@"shouldShowEmojiWidget"), (IMP)Agar_alwaysYES, NULL);
    }

    Class walletCls = NSClassFromString(@"UserWallet");
    if (walletCls) {
        AgarSwizzleInstance(walletCls, NSSelectorFromString(@"quantityOwnedOf:"), (IMP)Agar_quantityOwnedOf, &gOrigQuantityOwnedOf);
        AgarSwizzleInstance(walletCls, NSSelectorFromString(@"quantityOwnedWith:"), (IMP)Agar_quantityOwnedWith, &gOrigQuantityOwnedWith);
        AgarSwizzleInstance(walletCls, NSSelectorFromString(@"quantityOwnedOfCreateSkinTokens"), (IMP)Agar_quantityCreateTokens, &gOrigCreateSkinTokens);
    }
}
