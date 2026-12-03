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
    if ([lh hasPrefix:@"mobile-live"] ||
        [lh containsString:@"newsfeed"] ||
        [lh isEqualToString:@"cm.sereng.miniclippt.com"] ||
        [lh containsString:@"goliath"]) {
        return YES;
    }
    if ([lh hasSuffix:@".agario.miniclippt.com"] &&
        ([lh hasPrefix:@"configs"] || [lh containsString:@"cdn"] || [lh containsString:@"static"] || [lh containsString:@"asset"] || [lh containsString:@"skin"])) {
        return NO;
    }
    if ([lh hasSuffix:@".cloudfront.net"] || [lh containsString:@"bacon-cdn"]) {
        return NO;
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

static IMP gOrigOfflineOnGameOver = NULL;
static IMP gOrigMenuPauseLeaveLobby = NULL;
static IMP gOrigMenuPauseLeaveOffline = NULL;
static IMP gOrigBaseArenaLeave = NULL;

static void AgarForceExitOfflineArenaToMainMenu(id pauseSelf) {
    if (pauseSelf && gOrigMenuPauseLeaveOffline) {
        ((void (*)(id, SEL))gOrigMenuPauseLeaveOffline)(pauseSelf, NSSelectorFromString(@"leaveOfflineMode"));
    } else {
        Class mpCls = NSClassFromString(@"MenuPause");
        if (mpCls && [mpCls instancesRespondToSelector:NSSelectorFromString(@"leaveOfflineMode")]) {
            if (pauseSelf && [pauseSelf respondsToSelector:NSSelectorFromString(@"leaveOfflineMode")]) {
                ((void (*)(id, SEL))objc_msgSend)(pauseSelf, NSSelectorFromString(@"leaveOfflineMode"));
            }
        }
    }
    id sm = GetStateMachine();
    if (!sm) return;
    SEL leaveTopSel = NSSelectorFromString(@"leaveApplicationStateFromTop:");
    if ([sm respondsToSelector:leaveTopSel]) {
        ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, leaveTopSel, 45);
    }
    AgarDismissLoadingIfPresent(sm);
    SEL goSel = NSSelectorFromString(@"goToApplicationState:");
    if ([sm respondsToSelector:goSel]) {
        ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, goSel, 1);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id curSm = GetStateMachine();
        if (!curSm) return;
        SEL curSel = NSSelectorFromString(@"currentState");
        if ([curSm respondsToSelector:curSel]) {
            unsigned int st = ((unsigned int (*)(id, SEL))objc_msgSend)(curSm, curSel);
            if (st == 129 || st == 45 || st == 116) {
                AgarDismissLoadingIfPresent(curSm);
                if ([curSm respondsToSelector:goSel]) {
                    ((void (*)(id, SEL, unsigned int))objc_msgSend)(curSm, goSel, 1);
                }
            }
        }
    });
}

static void Agar_menuPauseLeaveLobby(id self, SEL _cmd) {
    id sm = GetStateMachine();
    unsigned int curState = 0;
    if (sm && [sm respondsToSelector:NSSelectorFromString(@"currentState")]) {
        curState = ((unsigned int (*)(id, SEL))objc_msgSend)(sm, NSSelectorFromString(@"currentState"));
    }
    if ([AgarParityConfig shared].blockRealServers || curState == 129) {
        AgarForceExitOfflineArenaToMainMenu(self);
        return;
    }
    if (gOrigMenuPauseLeaveLobby) {
        ((void (*)(id, SEL))gOrigMenuPauseLeaveLobby)(self, _cmd);
    }
}

static void Agar_menuPauseLeaveOffline(id self, SEL _cmd) {
    if (gOrigMenuPauseLeaveOffline) {
        ((void (*)(id, SEL))gOrigMenuPauseLeaveOffline)(self, _cmd);
    }
    AgarForceExitOfflineArenaToMainMenu(nil);
}

static void Agar_baseArenaLeaveArena(id self, SEL _cmd) {
    if (gOrigBaseArenaLeave) {
        ((void (*)(id, SEL))gOrigBaseArenaLeave)(self, _cmd);
    }
    id sm = GetStateMachine();
    if (sm && [sm respondsToSelector:NSSelectorFromString(@"currentState")]) {
        unsigned int curState = ((unsigned int (*)(id, SEL))objc_msgSend)(sm, NSSelectorFromString(@"currentState"));
        if (curState == 129) {
            AgarForceExitOfflineArenaToMainMenu(nil);
        }
    }
}

static void AgarSetIntIvarIfBelow(id obj, const char *name, int minVal) {
    if (!obj || !name) return;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return;
    int *ptr = (int *)((uint8_t *)(__bridge void *)obj + ivar_getOffset(ivar));
    if (*ptr < minVal) *ptr = minVal;
}

static void AgarSetBoolIvar(id obj, const char *name, BOOL val) {
    if (!obj || !name) return;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return;
    *((BOOL *)((uint8_t *)(__bridge void *)obj + ivar_getOffset(ivar))) = val;
}

static void AgarSyncUserInfoIvars(id userInfo) {
    if (!userInfo) return;
    int targetLevel = (int)MAX(10, [AgarParityConfig shared].playerLevel);
    AgarSetIntIvarIfBelow(userInfo, "_level", targetLevel);
    AgarSetIntIvarIfBelow(userInfo, "_gameJoinedLevel", targetLevel);
    AgarSetIntIvarIfBelow(userInfo, "_xp_in_level", 250000);
    AgarSetBoolIvar(userInfo, "_isNewUser", NO);
    AgarSetBoolIvar(userInfo, "_paying_user", YES);
}

extern "C" void AgarApplyLiveCppConfig(void);

static void AgarReloadGameplaySettings(void) {
    AgarApplyLiveCppConfig();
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

static void AgarSyncUserInfoFromApp(void) {
    id app = GetSharedApplication();
    if (!app) return;
    SEL udSel = NSSelectorFromString(@"userData");
    SEL infoSel = NSSelectorFromString(@"info");
    if ([app respondsToSelector:udSel]) {
        id ud = ((id (*)(id, SEL))objc_msgSend)(app, udSel);
        if (ud && [ud respondsToSelector:infoSel]) {
            id info = ((id (*)(id, SEL))objc_msgSend)(ud, infoSel);
            AgarSyncUserInfoIvars(info);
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
        AgarSyncUserInfoFromApp();
        AgarReloadGameplaySettings();
    });
    AgarSyncUserInfoFromApp();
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
    AgarSetBoolIvar(mm, "_enablePlayButtons", YES);

    id view = AgarSafeObjectIvar(mm, "_menuMainView");
    BOOL wasHidden = NO;
    if (view) {
        SEL isVisSel = NSSelectorFromString(@"visible");
        if ([view respondsToSelector:isVisSel]) {
            wasHidden = !((BOOL (*)(id, SEL))objc_msgSend)(view, isVisSel);
        }
        AgarForceNodeVisible(view);
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_menuMain"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_inputBox"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_staticPlayButtonsContainer"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_playButtonsScrollNode"));
        if (wasHidden) {
            SEL viewEnterSel = NSSelectorFromString(@"enterAnimation");
            if ([view respondsToSelector:viewEnterSel]) {
                ((double (*)(id, SEL))objc_msgSend)(view, viewEnterSel);
            }
        }
    }

    SEL updProfileSel = NSSelectorFromString(@"updateProfileInfo");
    if ([mm respondsToSelector:updProfileSel]) {
        ((void (*)(id, SEL))objc_msgSend)(mm, updProfileSel);
    }
    SEL updBoostSel = NSSelectorFromString(@"updateBoostButtons");
    if ([mm respondsToSelector:updBoostSel]) {
        ((void (*)(id, SEL))objc_msgSend)(mm, updBoostSel);
    }
    SEL enableInputSel = NSSelectorFromString(@"enableInput");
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
}

static double Agar_menuMainEnter(id self, SEL _cmd, unsigned long long prevState, BOOL fromStack) {
    AgarEnsurePostLoginServices();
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
    // Redirect MenuLogin (4) and ad-revive ContinueGame (116) -> MenuMain (1) offline
    if (stateId == 4 || (stateId == 116 && [AgarParityConfig shared].blockRealServers)) {
        stateId = 1;
    }
    if (gOrigGoToState) ((void (*)(id, SEL, unsigned int))gOrigGoToState)(self, _cmd, stateId);
}

static void Agar_goToApplicationStateCond(id self, SEL _cmd, unsigned int stateId, id block) {
    if (stateId == 4 || (stateId == 116 && [AgarParityConfig shared].blockRealServers)) {
        stateId = 1;
    }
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
    AgarEnsurePostLoginServices();
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.customServerEnabled) {
        [[AgarMacroServerClient shared] connectToHost:cfg.customServerHost
                                                 port:(uint16_t)cfg.customServerPort
                                             nickname:cfg.playerNickname
                                                 skin:@""];
    }
    if (cfg.blockRealServers) {
        AgarReloadGameplaySettings();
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

static void Agar_offlineOnGameOver(id self, SEL _cmd, const void *gameOverData) {
    if (gOrigOfflineOnGameOver) {
        ((void (*)(id, SEL, const void *))gOrigOfflineOnGameOver)(self, _cmd, gameOverData);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id sm = GetStateMachine();
        if (!sm) return;
        SEL curSel = NSSelectorFromString(@"currentState");
        if ([sm respondsToSelector:curSel]) {
            unsigned int curState = ((unsigned int (*)(id, SEL))objc_msgSend)(sm, curSel);
            if (curState == 129 || curState == 116) {
                AgarDismissLoadingIfPresent(sm);
                SEL goSel = NSSelectorFromString(@"goToApplicationState:");
                if ([sm respondsToSelector:goSel]) {
                    ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, goSel, 1);
                }
            }
        }
    });
}

// MARK: - MenuMain mode unlocks & ad polling disable

static void Agar_noopVoid(id self, SEL _cmd) { (void)self; (void)_cmd; }
static void Agar_noopArg1(id self, SEL _cmd, unsigned long long arg) { (void)self; (void)_cmd; (void)arg; }
static BOOL Agar_alwaysYES(id self, SEL _cmd) { (void)self; (void)_cmd; return YES; }
static BOOL Agar_alwaysNO(id self, SEL _cmd) { (void)self; (void)_cmd; return NO; }
static BOOL Agar_alwaysNOArg1(id self, SEL _cmd, const void *arg) { (void)self; (void)_cmd; (void)arg; return NO; }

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
static IMP gOrigUserInfoXpInLevel = NULL;
static IMP gOrigUserInfoJoinedLevel = NULL;
static IMP gOrigUserInfoHasActiveBoost = NULL;
static IMP gOrigUserInfoBoostMultiplier = NULL;
static IMP gOrigUserSettingsShowEmoji = NULL;
static IMP gOrigUserSettingsShowSkins = NULL;
static IMP gOrigHudSetupOffline = NULL;
static IMP gOrigHudSetupOfflineSolo = NULL;

static void Agar_hudSetupOffline(id self, SEL _cmd) {
    if (gOrigHudSetupOffline) ((void (*)(id, SEL))gOrigHudSetupOffline)(self, _cmd);
    SEL addEmojiSel = NSSelectorFromString(@"addEmojiWidget");
    if ([self respondsToSelector:addEmojiSel]) {
        ((void (*)(id, SEL))objc_msgSend)(self, addEmojiSel);
    }
}

static void Agar_hudSetupOfflineSolo(id self, SEL _cmd) {
    if (gOrigHudSetupOfflineSolo) ((void (*)(id, SEL))gOrigHudSetupOfflineSolo)(self, _cmd);
    SEL addEmojiSel = NSSelectorFromString(@"addEmojiWidget");
    if ([self respondsToSelector:addEmojiSel]) {
        ((void (*)(id, SEL))objc_msgSend)(self, addEmojiSel);
    }
}

static BOOL Agar_userSettingsShowSkins(id self, SEL _cmd) {
    if ([AgarParityConfig shared].unlockAllSkins) return YES;
    return gOrigUserSettingsShowSkins ? ((BOOL (*)(id, SEL))gOrigUserSettingsShowSkins)(self, _cmd) : YES;
}

static int Agar_userInfoLevel(id self, SEL _cmd) {
    AgarSyncUserInfoIvars(self);
    int orig = gOrigUserInfoLevel ? ((int (*)(id, SEL))gOrigUserInfoLevel)(self, _cmd) : 1;
    int target = (int)MAX(10, [AgarParityConfig shared].playerLevel);
    return MAX(orig, target);
}

static int Agar_userInfoXpInLevel(id self, SEL _cmd) {
    AgarSyncUserInfoIvars(self);
    int orig = gOrigUserInfoXpInLevel ? ((int (*)(id, SEL))gOrigUserInfoXpInLevel)(self, _cmd) : 0;
    return MAX(orig, 250000);
}

static int Agar_userInfoJoinedLevel(id self, SEL _cmd) {
    AgarSyncUserInfoIvars(self);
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

static int Agar_userInfoBoostMultiplier(id self, SEL _cmd, int boostType) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if ((boostType == 1 && cfg.xpBoostActive) || (boostType == 2 && cfg.massBoostActive)) {
        return 3;
    }
    return gOrigUserInfoBoostMultiplier ? ((int (*)(id, SEL, int))gOrigUserInfoBoostMultiplier)(self, _cmd, boostType) : 1;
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
    AgarReloadGameplaySettings();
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

static IMP gOrigPartyCreate = NULL;
static IMP gOrigPartyJoin = NULL;

static void AgarEnsurePartyCodeAndConnect(BOOL forceNew) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (forceNew || cfg.partyCode.length == 0) {
        static NSString * const alphabet = @"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        NSMutableString *code = [NSMutableString stringWithCapacity:6];
        for (int i = 0; i < 6; i++) {
            [code appendFormat:@"%C", [alphabet characterAtIndex:arc4random_uniform((uint32_t)alphabet.length)]];
        }
        cfg.partyCode = code;
        [cfg save];
    }
    if (cfg.customServerEnabled) {
        [[AgarMacroServerClient shared] connectToHost:cfg.customServerHost
                                                 port:(uint16_t)cfg.customServerPort
                                             nickname:cfg.playerNickname
                                                 skin:@""];
    }
}

static void Agar_partyModeCreate(id self, SEL _cmd) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers) {
        AgarEnsurePartyCodeAndConnect(YES);
        id sm = GetStateMachine();
        SEL playSel = NSSelectorFromString(@"playAppropriateClassicGameMode");
        if (sm && [sm respondsToSelector:playSel]) {
            ((void (*)(id, SEL))objc_msgSend)(sm, playSel);
            return;
        }
    }
    if (gOrigPartyCreate) ((void (*)(id, SEL))gOrigPartyCreate)(self, _cmd);
}

static void Agar_partyModeJoin(id self, SEL _cmd) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers) {
        AgarEnsurePartyCodeAndConnect(NO);
        id sm = GetStateMachine();
        SEL playSel = NSSelectorFromString(@"playAppropriateClassicGameMode");
        if (sm && [sm respondsToSelector:playSel]) {
            ((void (*)(id, SEL))objc_msgSend)(sm, playSel);
            return;
        }
    }
    if (gOrigPartyJoin) ((void (*)(id, SEL))gOrigPartyJoin)(self, _cmd);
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
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"xpInLevel"), (IMP)Agar_userInfoXpInLevel, &gOrigUserInfoXpInLevel);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"gameJoinedLevel"), (IMP)Agar_userInfoJoinedLevel, &gOrigUserInfoJoinedLevel);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"isPayingUser"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"isVIP"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"isNewUser"), (IMP)Agar_alwaysNO, NULL);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"hasActiveBoostWithType:"), (IMP)Agar_userInfoHasActiveBoost, &gOrigUserInfoHasActiveBoost);
        AgarSwizzleInstance(userInfoCls, NSSelectorFromString(@"boostMultiplierWithType:"), (IMP)Agar_userInfoBoostMultiplier, &gOrigUserInfoBoostMultiplier);
    }

    Class userSettingsCls = NSClassFromString(@"UserSettings");
    if (userSettingsCls) {
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"maybeUpdateSettingsOnServer"), (IMP)Agar_userSettingsMaybeUpdateServer, NULL);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"unknownSkinFallbackEquip"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"showEmojiWidget"), (IMP)Agar_userSettingsShowEmoji, &gOrigUserSettingsShowEmoji);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"showSkins"), (IMP)Agar_userSettingsShowSkins, &gOrigUserSettingsShowSkins);
    }

    Class hudCls = NSClassFromString(@"Hud");
    if (hudCls) {
        AgarSwizzleInstance(hudCls, NSSelectorFromString(@"setupOfflineHud"), (IMP)Agar_hudSetupOffline, &gOrigHudSetupOffline);
        AgarSwizzleInstance(hudCls, NSSelectorFromString(@"setupOfflineSoloLevellingHud"), (IMP)Agar_hudSetupOfflineSolo, &gOrigHudSetupOfflineSolo);
    }

    Class offlineStateCls = NSClassFromString(@"OfflineModeArenaState");
    if (offlineStateCls) {
        AgarSwizzleInstance(offlineStateCls, NSSelectorFromString(@"handleParameters:"), (IMP)Agar_offlineHandleParams, &gOrigOfflineHandleParams);
        AgarSwizzleInstance(offlineStateCls, NSSelectorFromString(@"maybeSetupSoloLevelling"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(offlineStateCls, NSSelectorFromString(@"shouldShowBattleResultsPopup:"), (IMP)Agar_alwaysNOArg1, NULL);
        AgarSwizzleInstance(offlineStateCls, NSSelectorFromString(@"canMarkToShowAd"), (IMP)Agar_alwaysNO, NULL);
        AgarSwizzleInstance(offlineStateCls, NSSelectorFromString(@"maybeMarkToShowAd"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(offlineStateCls, NSSelectorFromString(@"onGameOver:"), (IMP)Agar_offlineOnGameOver, &gOrigOfflineOnGameOver);
    }

    Class menuShopCls = NSClassFromString(@"MenuShop");
    if (menuShopCls) {
        AgarSwizzleInstance(menuShopCls, NSSelectorFromString(@"massButtonCallback"), (IMP)Agar_menuMassButtonCallback, NULL);
        AgarSwizzleInstance(menuShopCls, NSSelectorFromString(@"xpButtonCallback"), (IMP)Agar_menuXpButtonCallback, NULL);
    }

    Class menuPartyCls = NSClassFromString(@"MenuPartyMode");
    if (menuPartyCls) {
        AgarSwizzleInstance(menuPartyCls, NSSelectorFromString(@"partyMode"), (IMP)Agar_partyModeCreate, &gOrigPartyCreate);
        AgarSwizzleInstance(menuPartyCls, NSSelectorFromString(@"joinParty"), (IMP)Agar_partyModeJoin, &gOrigPartyJoin);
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

    Class pauseCls = NSClassFromString(@"MenuPause");
    if (pauseCls) {
        AgarSwizzleInstance(pauseCls, NSSelectorFromString(@"leaveLobbyOrMatch"), (IMP)Agar_menuPauseLeaveLobby, &gOrigMenuPauseLeaveLobby);
        AgarSwizzleInstance(pauseCls, NSSelectorFromString(@"leaveOfflineMode"), (IMP)Agar_menuPauseLeaveOffline, &gOrigMenuPauseLeaveOffline);
    }

    Class baseArenaCls = NSClassFromString(@"BaseArenaState");
    if (baseArenaCls) {
        AgarSwizzleInstance(baseArenaCls, NSSelectorFromString(@"leaveArena"), (IMP)Agar_baseArenaLeaveArena, &gOrigBaseArenaLeave);
    }
}
