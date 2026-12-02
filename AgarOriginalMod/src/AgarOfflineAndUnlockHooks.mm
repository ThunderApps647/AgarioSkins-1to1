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

static BOOL ShouldBlockHost(NSString *host) {
    if (!host.length || ![AgarParityConfig shared].blockRealServers) return NO;
    NSString *lh = host.lowercaseString;
    NSString *custom = [AgarParityConfig shared].customServerHost.lowercaseString;
    if (custom.length && [lh isEqualToString:custom]) return NO;
    if ([lh isEqualToString:@"localhost"] || [lh isEqualToString:@"127.0.0.1"] ||
        [lh hasPrefix:@"192.168."] || [lh hasPrefix:@"10."] || [lh hasPrefix:@"172.16."]) {
        return NO;
    }
    static NSArray<NSString *> *blockedSubstrings = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        blockedSubstrings = @[
            @"miniclip", @"agar.io", @"agario", @"applovin", @"tapjoy", @"inmobi",
            @"moloco", @"ironsrc", @"supersonicads", @"vungle", @"unityads", @"unity3d",
            @"doubleclick", @"googlesyndication", @"googleadservices", @"admob", @"app-measurement",
            @"firebase", @"crashlytics", @"datadog", @"appsflyer", @"adjust.com",
            @"chartboost", @"bidmachine", @"appodeal", @"omid", @"moatads", @"facebook.com", @"graph.facebook"
        ];
    });
    for (NSString *tok in blockedSubstrings) {
        if ([lh containsString:tok]) return YES;
    }
    return NO;
}

// MARK: - NSURLSession network stripper

static IMP gOrigDataTaskReq = NULL;
static IMP gOrigDataTaskReqComp = NULL;
static IMP gOrigDataTaskURL = NULL;
static IMP gOrigDataTaskURLComp = NULL;

static id Agar_dummyCancelledTask(NSURLSession *self, NSError * __nullable err) {
    // Return a real but inert NSURLSessionDataTask on about:blank so callers get a valid object without hitting the wire.
    NSURL *inert = [NSURL URLWithString:@"about:blank"];
    return ((id (*)(id, SEL, NSURL *))gOrigDataTaskURL)(self, @selector(dataTaskWithURL:), inert);
}

static id Agar_dataTaskWithRequest(NSURLSession *self, SEL _cmd, NSURLRequest *req) {
    if (ShouldBlockHost(req.URL.host)) {
        return Agar_dummyCancelledTask(self, nil);
    }
    return ((id (*)(id, SEL, id))gOrigDataTaskReq)(self, _cmd, req);
}

static id Agar_dataTaskWithRequestComp(NSURLSession *self, SEL _cmd, NSURLRequest *req, void (^comp)(NSData *, NSURLResponse *, NSError *)) {
    if (ShouldBlockHost(req.URL.host)) {
        if (comp) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                comp(nil, nil, [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]);
            });
        }
        return Agar_dummyCancelledTask(self, nil);
    }
    return ((id (*)(id, SEL, id, id))gOrigDataTaskReqComp)(self, _cmd, req, comp);
}

static id Agar_dataTaskWithURL(NSURLSession *self, SEL _cmd, NSURL *url) {
    if (ShouldBlockHost(url.host)) {
        return Agar_dummyCancelledTask(self, nil);
    }
    return ((id (*)(id, SEL, id))gOrigDataTaskURL)(self, _cmd, url);
}

static id Agar_dataTaskWithURLComp(NSURLSession *self, SEL _cmd, NSURL *url, void (^comp)(NSData *, NSURLResponse *, NSError *)) {
    if (ShouldBlockHost(url.host)) {
        if (comp) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                comp(nil, nil, [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]);
            });
        }
        return Agar_dummyCancelledTask(self, nil);
    }
    return ((id (*)(id, SEL, id, id))gOrigDataTaskURLComp)(self, _cmd, url, comp);
}

// MARK: - Login bypass & Offline routing

static IMP gOrigGoToState = NULL;
static IMP gOrigGoToStateCond = NULL;
static IMP gOrigPlayAppropriate = NULL;
static IMP gOrigOfflineHandleParams = NULL;

static void Agar_goToApplicationState(id self, SEL _cmd, unsigned int stateId) {
    // Redirect MenuLogin (4) -> MenuMain (1)
    if (stateId == 4) stateId = 1;
    ((void (*)(id, SEL, unsigned int))gOrigGoToState)(self, _cmd, stateId);
}

static void Agar_goToApplicationStateCond(id self, SEL _cmd, unsigned int stateId, id block) {
    if (stateId == 4) stateId = 1;
    ((void (*)(id, SEL, unsigned int, id))gOrigGoToStateCond)(self, _cmd, stateId, block);
}

static void Agar_showMenuConn(id self, SEL _cmd, BOOL connected) {
    id sm = GetStateMachine();
    if (sm) ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, NSSelectorFromString(@"goToApplicationState:"), 1);
}

static void Agar_showMenuNoConn(id self, SEL _cmd) {
    id sm = GetStateMachine();
    if (sm) ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, NSSelectorFromString(@"goToApplicationState:"), 1);
}

static void Agar_showMenuAutoLogin(id self, SEL _cmd, BOOL autoLogin) {
    id sm = GetStateMachine();
    if (sm) ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, NSSelectorFromString(@"goToApplicationState:"), 1);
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
    ((void (*)(id, SEL))gOrigPlayAppropriate)(self, _cmd);
}

static void Agar_markToShowAd(id self, SEL _cmd) {
    // Strip interstitial ad triggers cleanly
}

static void Agar_offlineHandleParams(id self, SEL _cmd, id dict) {
    if ([dict isKindOfClass:[NSDictionary class]] && dict[@"showInterstitialOnGameOver"] != nil) {
        NSMutableDictionary *mut = [dict mutableCopy];
        mut[@"showInterstitialOnGameOver"] = @(NO);
        dict = mut;
    }
    ((void (*)(id, SEL, id))gOrigOfflineHandleParams)(self, _cmd, dict);
}

// MARK: - MenuMain mode unlocks & ad polling disable

static void Agar_noopVoid(id self, SEL _cmd) {}
static BOOL Agar_alwaysYES(id self, SEL _cmd) { return YES; }

// MARK: - UserWallet free coins, DNA, skins & emojis

static IMP gOrigQuantityOwnedOf = NULL;
static IMP gOrigQuantityOwnedWith = NULL;
static IMP gOrigCreateSkinTokens = NULL;

static unsigned long long Agar_quantityOwnedOf(id self, SEL _cmd, const void *cppStrPtr) {
    unsigned long long orig = ((unsigned long long (*)(id, SEL, const void *))gOrigQuantityOwnedOf)(self, _cmd, cppStrPtr);
    if (!cppStrPtr) return orig;
    const std::string *str = (const std::string *)cppStrPtr;
    std::string lower = LowercaseCopy(*str);
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (lower.find("coin") != std::string::npos || lower == "softcurrency_0") {
        return MAX(orig, (unsigned long long)cfg.freeCoins);
    }
    if (lower.find("dna") != std::string::npos || lower == "softcurrency_1") {
        return MAX(orig, (unsigned long long)cfg.freeDNA);
    }
    if (cfg.unlockAllSkins && (lower.find("skin") != std::string::npos || lower.find("potion") != std::string::npos || lower.find("boost") != std::string::npos)) {
        return MAX(orig, 1ULL);
    }
    if (cfg.unlockAllEmojis && lower.find("emoji") != std::string::npos) {
        return MAX(orig, 1ULL);
    }
    if (cfg.unlockAllSkins && cfg.unlockAllEmojis && !lower.empty()) {
        return MAX(orig, 1ULL);
    }
    return orig;
}

static unsigned long long Agar_quantityOwnedWith(id self, SEL _cmd, const void *cppVecPtr) {
    unsigned long long orig = ((unsigned long long (*)(id, SEL, const void *))gOrigQuantityOwnedWith)(self, _cmd, cppVecPtr);
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.unlockAllSkins || cfg.unlockAllEmojis) {
        return MAX(orig, 1ULL);
    }
    return orig;
}

static unsigned long long Agar_quantityCreateTokens(id self, SEL _cmd) {
    unsigned long long orig = ((unsigned long long (*)(id, SEL))gOrigCreateSkinTokens)(self, _cmd);
    return [AgarParityConfig shared].unlockAllSkins ? MAX(orig, 999ULL) : orig;
}

void AgarInstallOfflineAndUnlockHooks(void) {
    // Network blocking
    Class urlSessionCls = [NSURLSession class];
    AgarSwizzleInstance(urlSessionCls, @selector(dataTaskWithRequest:), (IMP)Agar_dataTaskWithRequest, &gOrigDataTaskReq);
    AgarSwizzleInstance(urlSessionCls, @selector(dataTaskWithRequest:completionHandler:), (IMP)Agar_dataTaskWithRequestComp, &gOrigDataTaskReqComp);
    AgarSwizzleInstance(urlSessionCls, @selector(dataTaskWithURL:), (IMP)Agar_dataTaskWithURL, &gOrigDataTaskURL);
    AgarSwizzleInstance(urlSessionCls, @selector(dataTaskWithURL:completionHandler:), (IMP)Agar_dataTaskWithURLComp, &gOrigDataTaskURLComp);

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
