#import "AgarParityConfig.h"
#import "AgarSwizzle.h"
#import "AgarMacroServerClient.h"
#import "AgarAudioEngine.h"
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <mach-o/dyld.h>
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

extern "C" void AgarKickMenuMainVisibleObj(id mm);
static IMP gOrigOfflineOnGameOver = NULL;
static IMP gOrigMenuPauseLeaveLobby = NULL;
static IMP gOrigMenuPauseLeaveOffline = NULL;
static IMP gOrigBaseArenaLeave = NULL;
static IMP gOrigMenuRushGameOverBack = NULL;

static void AgarStopOfflineModeEngine(void) {
    @try {
        intptr_t slide = _dyld_get_image_vmaddr_slide(0);
        auto getSingleton = (void *(*)(void))(uintptr_t)(0x100004620ULL + slide);
        auto stopOffline = (void (*)(void *))(uintptr_t)(0x10003d468ULL + slide);
        void *singleton = getSingleton();
        if (singleton) {
            void *mgr = *(void **)((uint8_t *)singleton + 0x48);
            if (mgr) {
                stopOffline(mgr);
            }
        }
    } @catch (...) {
    }
}

static void AgarForceExitOfflineArenaToMainMenu(id pauseSelf) {
    AgarStopOfflineModeEngine();
    if (pauseSelf && gOrigMenuPauseLeaveOffline) {
        ((void (*)(id, SEL))gOrigMenuPauseLeaveOffline)(pauseSelf, NSSelectorFromString(@"leaveOfflineMode"));
    } else if (pauseSelf && [pauseSelf respondsToSelector:NSSelectorFromString(@"leaveOfflineMode")]) {
        ((void (*)(id, SEL))objc_msgSend)(pauseSelf, NSSelectorFromString(@"leaveOfflineMode"));
    }
    id sm = GetStateMachine();
    if (!sm) return;
    SEL onStackSel = NSSelectorFromString(@"isStateOnStack:");
    SEL leaveTopSel = NSSelectorFromString(@"leaveApplicationStateFromTop:");
    if ([sm respondsToSelector:leaveTopSel]) {
        unsigned int popStates[] = {181, 45, 116, 129, 130};
        for (unsigned int s : popStates) {
            BOOL onStack = ![sm respondsToSelector:onStackSel] ||
                           ((BOOL (*)(id, SEL, unsigned int))objc_msgSend)(sm, onStackSel, s);
            if (onStack) {
                ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, leaveTopSel, s);
            }
        }
    }
    AgarDismissLoadingIfPresent(sm);
    SEL goSel = NSSelectorFromString(@"goToApplicationState:");
    if ([sm respondsToSelector:goSel]) {
        ((void (*)(id, SEL, unsigned int))objc_msgSend)(sm, goSel, 1);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id curSm = GetStateMachine();
        if (!curSm) return;
        SEL curSel = NSSelectorFromString(@"currentState");
        if ([curSm respondsToSelector:curSel]) {
            unsigned int st = ((unsigned int (*)(id, SEL))objc_msgSend)(curSm, curSel);
            if (st != 1) {
                AgarDismissLoadingIfPresent(curSm);
                if ([curSm respondsToSelector:goSel]) {
                    ((void (*)(id, SEL, unsigned int))objc_msgSend)(curSm, goSel, 1);
                }
            } else {
                SEL instSel = NSSelectorFromString(@"instanceOfState:");
                if ([curSm respondsToSelector:instSel]) {
                    id mm = ((id (*)(id, SEL, unsigned int))objc_msgSend)(curSm, instSel, 1);
                    if (mm) AgarKickMenuMainVisibleObj(mm);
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

extern "C" void AgarArmPauseNoCenterFeed(void);
static IMP gOrigMenuPauseQuitCancel = NULL;
static IMP gOrigMenuPauseDismiss = NULL;
static IMP gOrigMenuMainUpdateProfile = NULL;

static void Agar_menuPauseQuitCancel(id self, SEL _cmd) {
    if (gOrigMenuPauseQuitCancel) {
        ((void (*)(id, SEL))gOrigMenuPauseQuitCancel)(self, _cmd);
    }
    AgarArmPauseNoCenterFeed();
}

static void Agar_menuPauseDismiss(id self, SEL _cmd) {
    if (gOrigMenuPauseDismiss) {
        ((void (*)(id, SEL))gOrigMenuPauseDismiss)(self, _cmd);
    }
    AgarArmPauseNoCenterFeed();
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

static void AgarSetIntIvar(id obj, const char *name, int val) {
    if (!obj || !name) return;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return;
    int *ptr = (int *)((uint8_t *)(__bridge void *)obj + ivar_getOffset(ivar));
    *ptr = val;
}

static void AgarSetBoolIvar(id obj, const char *name, BOOL val) {
    if (!obj || !name) return;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return;
    *((BOOL *)((uint8_t *)(__bridge void *)obj + ivar_getOffset(ivar))) = val;
}

static NSString *AgarLeagueNameForLevel(int level) {
    if (level >= 80) return @"Kraken";
    if (level >= 65) return @"Mammoth";
    if (level >= 55) return @"Panther";
    if (level >= 45) return @"Bear";
    if (level >= 35) return @"Crocodile";
    if (level >= 25) return @"Hunter";
    if (level >= 18) return @"Fox";
    if (level >= 12) return @"Bat";
    if (level >= 6) return @"Wasp";
    return @"Fly";
}

static void AgarSyncUserInfoIvars(id userInfo) {
    if (!userInfo) return;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    int targetLevel = (int)MAX(1, cfg.playerLevel);
    AgarSetIntIvar(userInfo, "_level", targetLevel);
    AgarSetIntIvar(userInfo, "_gameJoinedLevel", targetLevel);
    AgarSetIntIvar(userInfo, "_xp_in_level", (int)MAX(0, cfg.playerXP));
    AgarSetBoolIvar(userInfo, "_isNewUser", NO);
    AgarSetBoolIvar(userInfo, "_paying_user", YES);

    SEL setLeagueSel = NSSelectorFromString(@"setLeagueName:");
    if ([userInfo respondsToSelector:setLeagueSel]) {
        std::string lg(AgarLeagueNameForLevel(targetLevel).UTF8String ?: "Fly");
        ((void (*)(id, SEL, const std::string *))objc_msgSend)(userInfo, setLeagueSel, &lg);
    }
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

static IMP gOrigUsLoadDefaultSettings = NULL;
static IMP gOrigUsSetShowArrow = NULL;
static IMP gOrigUsSetShowMass = NULL;
static IMP gOrigUsSetDirectionOnTouch = NULL;
static IMP gOrigUsSetMenuSfx = NULL;
static IMP gOrigUsSetArenaSfx = NULL;
static IMP gOrigUsSetShowPlayerLevel = NULL;
static IMP gOrigUsSetShowNicknames = NULL;
static IMP gOrigUsSetShowSkins = NULL;
static IMP gOrigUsSetShowEmojiWidget = NULL;
static IMP gOrigUsSetControlType = NULL;
static IMP gOrigUsSetDarkTheme = NULL;
static BOOL gSuppressUsSave = NO;

static void AgarSaveUserSettingBool(NSString *key, BOOL val) {
    if (gSuppressUsSave) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:val forKey:key];
    [ud synchronize];
}

static void AgarSaveUserSettingInt(NSString *key, int val) {
    if (gSuppressUsSave) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:val forKey:key];
    [ud synchronize];
}

static void AgarSeedAndApplySavedUserSettings(id us) {
    if (!us) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (![ud boolForKey:@"agar_mod_defaults_v3"]) {
        if ([ud objectForKey:@"agar_us_menuSfx"] == nil) [ud setBool:YES forKey:@"agar_us_menuSfx"];
        if ([ud objectForKey:@"agar_us_arenaSfx"] == nil) [ud setBool:YES forKey:@"agar_us_arenaSfx"];
        if ([ud objectForKey:@"agar_us_showMass"] == nil) [ud setBool:YES forKey:@"agar_us_showMass"];
        if ([ud objectForKey:@"agar_us_showArrow"] == nil) [ud setBool:YES forKey:@"agar_us_showArrow"];
        if ([ud objectForKey:@"agar_us_controlType"] == nil) [ud setInteger:1 forKey:@"agar_us_controlType"]; // RIGHT
        if ([ud objectForKey:@"agar_us_directionOnTouch"] == nil) [ud setBool:YES forKey:@"agar_us_directionOnTouch"];
        if ([ud objectForKey:@"agar_us_showPlayerLevel"] == nil) [ud setBool:YES forKey:@"agar_us_showPlayerLevel"];
        if ([ud objectForKey:@"agar_us_showSkins"] == nil) [ud setBool:YES forKey:@"agar_us_showSkins"];
        if ([ud objectForKey:@"agar_us_showNicknames"] == nil) [ud setBool:YES forKey:@"agar_us_showNicknames"];
        if ([ud objectForKey:@"agar_us_showEmojiWidget"] == nil) [ud setBool:YES forKey:@"agar_us_showEmojiWidget"];
        [ud setBool:YES forKey:@"agar_mod_defaults_v3"];
        [ud synchronize];
    }

    gSuppressUsSave = YES;
    @try {
        struct BoolMap { NSString *k; NSString *sel; BOOL defVal; };
        BoolMap bmap[] = {
            {@"agar_us_menuSfx", @"setMenuSfx:", YES},
            {@"agar_us_arenaSfx", @"setArenaSfx:", YES},
            {@"agar_us_showMass", @"setShowMass:", YES},
            {@"agar_us_showArrow", @"setShowArrow:", YES},
            {@"agar_us_directionOnTouch", @"setDirectionOnTouch:", YES},
            {@"agar_us_showPlayerLevel", @"setShowPlayerLevel:", YES},
            {@"agar_us_showSkins", @"setShowSkins:", YES},
            {@"agar_us_showNicknames", @"setShowNicknames:", YES},
            {@"agar_us_showEmojiWidget", @"setShowEmojiWidget:", YES},
        };
        for (size_t i = 0; i < sizeof(bmap) / sizeof(bmap[0]); ++i) {
            id obj = [ud objectForKey:bmap[i].k];
            BOOL v = obj ? [ud boolForKey:bmap[i].k] : bmap[i].defVal;
            SEL s = NSSelectorFromString(bmap[i].sel);
            if ([us respondsToSelector:s]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(us, s, v);
            }
        }
        id ctObj = [ud objectForKey:@"agar_us_controlType"];
        int ct = ctObj ? (int)[ud integerForKey:@"agar_us_controlType"] : 1; // default RIGHT
        SEL setCtSel = NSSelectorFromString(@"setControlType:");
        if ([us respondsToSelector:setCtSel]) {
            ((void (*)(id, SEL, int))objc_msgSend)(us, setCtSel, ct);
        }
        if ([ud objectForKey:@"agar_us_darkTheme"] != nil) {
            BOOL dt = [ud boolForKey:@"agar_us_darkTheme"];
            SEL setDtSel = NSSelectorFromString(@"setDarkTheme:");
            if ([us respondsToSelector:setDtSel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(us, setDtSel, dt);
            }
        }
    } @catch (...) {
    }
    gSuppressUsSave = NO;
}

#define AGAR_US_BOOL_HOOK(FN_NAME, ORIG_VAR, KEY_STR) \
static void FN_NAME(id self, SEL _cmd, BOOL val) { \
    if (ORIG_VAR) ((void (*)(id, SEL, BOOL))ORIG_VAR)(self, _cmd, val); \
    AgarSaveUserSettingBool(KEY_STR, val); \
}

AGAR_US_BOOL_HOOK(Agar_usSetShowArrow, gOrigUsSetShowArrow, @"agar_us_showArrow")
AGAR_US_BOOL_HOOK(Agar_usSetShowMass, gOrigUsSetShowMass, @"agar_us_showMass")
AGAR_US_BOOL_HOOK(Agar_usSetDirectionOnTouch, gOrigUsSetDirectionOnTouch, @"agar_us_directionOnTouch")
AGAR_US_BOOL_HOOK(Agar_usSetMenuSfx, gOrigUsSetMenuSfx, @"agar_us_menuSfx")
AGAR_US_BOOL_HOOK(Agar_usSetArenaSfx, gOrigUsSetArenaSfx, @"agar_us_arenaSfx")
AGAR_US_BOOL_HOOK(Agar_usSetShowPlayerLevel, gOrigUsSetShowPlayerLevel, @"agar_us_showPlayerLevel")
AGAR_US_BOOL_HOOK(Agar_usSetShowNicknames, gOrigUsSetShowNicknames, @"agar_us_showNicknames")
AGAR_US_BOOL_HOOK(Agar_usSetShowSkins, gOrigUsSetShowSkins, @"agar_us_showSkins")
AGAR_US_BOOL_HOOK(Agar_usSetShowEmojiWidget, gOrigUsSetShowEmojiWidget, @"agar_us_showEmojiWidget")
AGAR_US_BOOL_HOOK(Agar_usSetDarkTheme, gOrigUsSetDarkTheme, @"agar_us_darkTheme")

static void Agar_usSetControlType(id self, SEL _cmd, int ct) {
    if (gOrigUsSetControlType) ((void (*)(id, SEL, int))gOrigUsSetControlType)(self, _cmd, ct);
    AgarSaveUserSettingInt(@"agar_us_controlType", ct);
}

static IMP gOrigUsInit = NULL;

static id Agar_usInit(id self, SEL _cmd) {
    id obj = gOrigUsInit ? ((id (*)(id, SEL))gOrigUsInit)(self, _cmd) : self;
    if (obj) {
        AgarSeedAndApplySavedUserSettings(obj);
    }
    return obj;
}

static void Agar_usLoadDefaultSettings(id self, SEL _cmd, BOOL overwrite) {
    if (gOrigUsLoadDefaultSettings) {
        ((void (*)(id, SEL, BOOL))gOrigUsLoadDefaultSettings)(self, _cmd, overwrite);
    }
    if (!overwrite && [[NSUserDefaults standardUserDefaults] boolForKey:@"agar_mod_defaults_v3"]) {
        AgarSeedAndApplySavedUserSettings(self);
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
                AgarSeedAndApplySavedUserSettings(us);
            }
        }
        SEL udSel = NSSelectorFromString(@"userData");
        SEL settingsSel = NSSelectorFromString(@"settings");
        if (app && [app respondsToSelector:udSel]) {
            id ud = ((id (*)(id, SEL))objc_msgSend)(app, udSel);
            if (ud && [ud respondsToSelector:settingsSel]) {
                id udSettings = ((id (*)(id, SEL))objc_msgSend)(ud, settingsSel);
                if (udSettings) {
                    AgarSeedAndApplySavedUserSettings(udSettings);
                }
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
    if (view) {
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_leagueBadgeRootNode"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_xpBarFill"));
        SEL setupBadgeSel = NSSelectorFromString(@"setupProfileLeagueBadge");
        if ([view respondsToSelector:setupBadgeSel]) {
            ((void (*)(id, SEL))objc_msgSend)(view, setupBadgeSel);
        }
        SEL setXpSel = NSSelectorFromString(@"setProfileXPAnimated:");
        if ([view respondsToSelector:setXpSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(view, setXpSel, NO);
        }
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

static IMP gOrigOfflineContinueEnter = NULL;

static BOOL Agar_offlineContinueEnter(id self, SEL _cmd, id prevState, BOOL fromStack) {
    (void)_cmd; (void)prevState; (void)fromStack;
    if ([AgarParityConfig shared].blockRealServers) {
        AgarPlaySoundFile("AGAR.IO_sfx_INGAME_gameOver.mp3", 1.0f, 1.0f);
        [[AgarParityConfig shared] awardOfflineMatchXP:85];
        AgarSyncUserInfoFromApp();
        SEL cancelSel = NSSelectorFromString(@"cancelGame");
        if (gOrigOfflineContinueEnter) {
            // Skip presenting OfflineContinueGame UI; return immediately to Main Menu
        }
        (void)cancelSel;
        dispatch_async(dispatch_get_main_queue(), ^{
            AgarForceExitOfflineArenaToMainMenu(nil);
        });
        return NO;
    }
    if (gOrigOfflineContinueEnter) {
        return ((BOOL (*)(id, SEL, id, BOOL))gOrigOfflineContinueEnter)(self, _cmd, prevState, fromStack);
    }
    return NO;
}

static void Agar_goToApplicationState(id self, SEL _cmd, unsigned int stateId) {
    // Redirect MenuLogin (4), online ContinueGame (116), and OfflineContinueGame (181) -> MenuMain (1) offline
    if (stateId == 4 || ((stateId == 116 || stateId == 181) && [AgarParityConfig shared].blockRealServers)) {
        if (stateId == 181) {
            AgarPlaySoundFile("AGAR.IO_sfx_INGAME_gameOver.mp3", 1.0f, 1.0f);
            dispatch_async(dispatch_get_main_queue(), ^{
                AgarForceExitOfflineArenaToMainMenu(nil);
            });
            return;
        }
        stateId = 1;
    }
    if (gOrigGoToState) ((void (*)(id, SEL, unsigned int))gOrigGoToState)(self, _cmd, stateId);
}

static void Agar_goToApplicationStateCond(id self, SEL _cmd, unsigned int stateId, id block) {
    if (stateId == 4 || ((stateId == 116 || stateId == 181) && [AgarParityConfig shared].blockRealServers)) {
        if (stateId == 181) {
            AgarPlaySoundFile("AGAR.IO_sfx_INGAME_gameOver.mp3", 1.0f, 1.0f);
            dispatch_async(dispatch_get_main_queue(), ^{
                AgarForceExitOfflineArenaToMainMenu(nil);
            });
            return;
        }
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

static IMP gOrigPlayBurst = NULL;

static void Agar_playBurstModeGame(id self, SEL _cmd) {
    AgarEnsurePostLoginServices();
    AgarParityConfig *cfg = [AgarParityConfig shared];
    cfg.burstModeActive = YES;
    [cfg save];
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
    if (gOrigPlayBurst) ((void (*)(id, SEL))gOrigPlayBurst)(self, _cmd);
}

static void Agar_offlineOnGameOver(id self, SEL _cmd, const void *gameOverData) {
    AgarPlaySoundFile("AGAR.IO_sfx_INGAME_gameOver.mp3", 1.0f, 1.0f);
    [[AgarParityConfig shared] awardOfflineMatchXP:85];
    AgarSyncUserInfoFromApp();
    if (gOrigOfflineOnGameOver) {
        ((void (*)(id, SEL, const void *))gOrigOfflineOnGameOver)(self, _cmd, gameOverData);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id sm = GetStateMachine();
        if (!sm) {
            AgarForceExitOfflineArenaToMainMenu(nil);
            return;
        }
        SEL curSel = NSSelectorFromString(@"currentState");
        unsigned int curState = [sm respondsToSelector:curSel]
            ? ((unsigned int (*)(id, SEL))objc_msgSend)(sm, curSel)
            : 0;
        if (curState != 1 || [AgarParityConfig shared].blockRealServers) {
            AgarForceExitOfflineArenaToMainMenu(nil);
        }
    });
}

static void Agar_menuRushGameOverBack(id self, SEL _cmd) {
    if ([AgarParityConfig shared].blockRealServers) {
        AgarForceExitOfflineArenaToMainMenu(nil);
        return;
    }
    if (gOrigMenuRushGameOverBack) {
        ((void (*)(id, SEL))gOrigMenuRushGameOverBack)(self, _cmd);
    }
}

// MARK: - MenuMain mode unlocks & ad polling disable

static void Agar_noopVoid(id self, SEL _cmd) { (void)self; (void)_cmd; }
static void Agar_noopArg1(id self, SEL _cmd, unsigned long long arg) { (void)self; (void)_cmd; (void)arg; }
static BOOL Agar_alwaysYES(id self, SEL _cmd) { (void)self; (void)_cmd; return YES; }
static BOOL Agar_alwaysNO(id self, SEL _cmd) { (void)self; (void)_cmd; return NO; }
static BOOL Agar_alwaysNOArg1(id self, SEL _cmd, const void *arg) { (void)self; (void)_cmd; (void)arg; return NO; }

static void Agar_playButtonCallback(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    cfg.burstModeActive = NO;
    [cfg save];
    id sm = GetStateMachine();
    if (sm) {
        SEL playSel = NSSelectorFromString(@"playAppropriateClassicGameMode");
        if ([sm respondsToSelector:playSel]) {
            ((void (*)(id, SEL))objc_msgSend)(sm, playSel);
        }
    }
}

static void Agar_burstPlayButtonCallback(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    id sm = GetStateMachine();
    if (sm) {
        SEL burstSel = NSSelectorFromString(@"playBurstModeGame");
        if ([sm respondsToSelector:burstSel]) {
            ((void (*)(id, SEL))objc_msgSend)(sm, burstSel);
        }
    }
}

static void Agar_menuMainViewLockBurst(id self, SEL _cmd, int unlockLevel) {
    (void)_cmd; (void)unlockLevel;
    SEL unlockSel = NSSelectorFromString(@"unlockBurstButtonWithAnimation");
    if (self && [self respondsToSelector:unlockSel]) {
        ((void (*)(id, SEL))objc_msgSend)(self, unlockSel);
    }
}

static int Agar_menuMainPreGameLevel(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return (int)MAX(1, [AgarParityConfig shared].playerLevel);
}

static int Agar_menuMainPreGameXP(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return (int)MAX(0, [AgarParityConfig shared].playerXP);
}

static void Agar_menuMainUpdateProfileInfo(id self, SEL _cmd) {
    AgarSyncUserInfoFromApp();
    if (gOrigMenuMainUpdateProfile) {
        ((void (*)(id, SEL))gOrigMenuMainUpdateProfile)(self, _cmd);
    }
    id view = AgarSafeObjectIvar(self, "_menuMainView");
    if (view) {
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_leagueBadgeRootNode"));
        AgarForceNodeVisible(AgarSafeObjectIvar(view, "_xpBarFill"));
        SEL setupBadgeSel = NSSelectorFromString(@"setupProfileLeagueBadge");
        if ([view respondsToSelector:setupBadgeSel]) {
            ((void (*)(id, SEL))objc_msgSend)(view, setupBadgeSel);
        }
        SEL setXpSel = NSSelectorFromString(@"setProfileXPAnimated:");
        if ([view respondsToSelector:setXpSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(view, setXpSel, NO);
        }
    }
}

// MARK: - UserInfo Level / FTUE / Boosts & UserSettings offline hooks

static IMP gOrigUserInfoLevel = NULL;
static IMP gOrigUserInfoXpInLevel = NULL;
static IMP gOrigUserInfoJoinedLevel = NULL;
static IMP gOrigUserInfoHasActiveBoost = NULL;
static IMP gOrigEmojiWidgetSetupEmojis = NULL;
static IMP gOrigUserInfoBoostMultiplier = NULL;
static IMP gOrigUserSettingsShowEmoji = NULL;
static IMP gOrigUserSettingsShowSkins = NULL;
static IMP gOrigHudSetupOffline = NULL;
static IMP gOrigHudSetupOfflineSolo = NULL;

static IMP gOrigEmojiWidgetDidLoad = NULL;
static IMP gOrigEmojiWidgetOnToggle = NULL;

static IMP gOrigEmojiWidgetToggleSel = NULL;

static void AgarBrightenEmojiWidgetToggle(id self) {
    if (!self) return;
    @try {
        Ivar reqTimeIv = class_getInstanceVariable([self class], "_displayEmojiRequestCooldownTime");
        if (reqTimeIv) {
            *((int32_t *)((uint8_t *)(__bridge void *)self + ivar_getOffset(reqTimeIv))) = 0;
        }
        Ivar visTimeIv = class_getInstanceVariable([self class], "_displayEmojiVisualCooldownTime");
        if (visTimeIv) {
            *((int32_t *)((uint8_t *)(__bridge void *)self + ivar_getOffset(visTimeIv))) = 0;
        }
        Ivar cdIv = class_getInstanceVariable([self class], "_displayEmojiRequestCooldown");
        if (cdIv) {
            uint8_t *cdPtr = (uint8_t *)(__bridge void *)self + ivar_getOffset(cdIv);
            cdPtr[0] = 0;
            *((int32_t *)(cdPtr + 4)) = 0;
        }

        Ivar selIvar = class_getInstanceVariable([self class], "_selector");
        id selectorObj = selIvar ? object_getIvar(self, selIvar) : nil;
        Ivar areaIvar = class_getInstanceVariable([self class], "_selectorArea");
        id areaObj = areaIvar ? object_getIvar(self, areaIvar) : nil;
        Ivar frameIvar = class_getInstanceVariable([self class], "_selectorFrame");
        id frameObj = frameIvar ? object_getIvar(self, frameIvar) : nil;
        Ivar bubbleIvar = class_getInstanceVariable([self class], "_emojiSpeechBubble");
        id bubbleObj = bubbleIvar ? object_getIvar(self, bubbleIvar) : nil;

        struct AgarCC3B { uint8_t r, g, b; };
        AgarCC3B whiteColor = {255, 255, 255};
        SEL childrenSel = NSSelectorFromString(@"children");
        SEL opSel = NSSelectorFromString(@"setOpacity:");
        SEL colSel = NSSelectorFromString(@"setColor:");
        SEL enSel = NSSelectorFromString(@"setIsEnabled:");
        SEL gsSel = NSSelectorFromString(@"setIsGrayscale:");
        SEL countSel = NSSelectorFromString(@"count");
        SEL objAtSel = NSSelectorFromString(@"objectAtIndex:");

        if ([self respondsToSelector:opSel]) ((void (*)(id, SEL, uint8_t))objc_msgSend)(self, opSel, 255);
        if ([self respondsToSelector:colSel]) ((void (*)(id, SEL, AgarCC3B))objc_msgSend)(self, colSel, whiteColor);

        NSMutableArray *queue = [NSMutableArray arrayWithObject:self];
        NSMutableSet *visited = [NSMutableSet setWithObject:[NSValue valueWithPointer:(__bridge void *)self]];
        NSUInteger cursor = 0;
        while (cursor < queue.count && cursor < 128) {
            id node = queue[cursor++];
            if (node == selectorObj || node == areaObj || node == frameObj || node == bubbleObj) continue;
            if (node != self) {
                if ([node respondsToSelector:enSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(node, enSel, YES);
                if ([node respondsToSelector:gsSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(node, gsSel, NO);
                if ([node respondsToSelector:opSel]) ((void (*)(id, SEL, uint8_t))objc_msgSend)(node, opSel, 255);
                if ([node respondsToSelector:colSel]) ((void (*)(id, SEL, AgarCC3B))objc_msgSend)(node, colSel, whiteColor);
            }
            for (NSString *imgProp in @[@"normalImage", @"selectedImage", @"disabledImage"]) {
                SEL ps = NSSelectorFromString(imgProp);
                if ([node respondsToSelector:ps]) {
                    id imgNode = ((id (*)(id, SEL))objc_msgSend)(node, ps);
                    if (imgNode && imgNode != selectorObj && imgNode != areaObj && imgNode != frameObj && imgNode != bubbleObj) {
                        NSValue *ptrVal = [NSValue valueWithPointer:(__bridge void *)imgNode];
                        if (![visited containsObject:ptrVal]) {
                            [visited addObject:ptrVal];
                            [queue addObject:imgNode];
                        }
                    }
                }
            }
            if ([node respondsToSelector:childrenSel]) {
                id kids = ((id (*)(id, SEL))objc_msgSend)(node, childrenSel);
                // Cocos2d [CCNode children] returns CCArray (not NSArray) — check count & objectAtIndex:
                if (kids && [kids respondsToSelector:countSel] && [kids respondsToSelector:objAtSel]) {
                    NSUInteger nKids = ((NSUInteger (*)(id, SEL))objc_msgSend)(kids, countSel);
                    if (nKids > 256) nKids = 256;
                    for (NSUInteger i = 0; i < nKids; ++i) {
                        id k = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(kids, objAtSel, i);
                        if (k && k != selectorObj && k != areaObj && k != frameObj && k != bubbleObj) {
                            NSValue *ptrVal = [NSValue valueWithPointer:(__bridge void *)k];
                            if (![visited containsObject:ptrVal]) {
                                [visited addObject:ptrVal];
                                [queue addObject:k];
                            }
                        }
                    }
                }
            }
        }
    } @catch (...) {
    }
}

static void Agar_emojiWidgetDidLoad(id self, SEL _cmd) {
    if (gOrigEmojiWidgetDidLoad) {
        ((void (*)(id, SEL))gOrigEmojiWidgetDidLoad)(self, _cmd);
    }
    AgarBrightenEmojiWidgetToggle(self);
}

static void Agar_emojiWidgetOnToggle(id self, SEL _cmd) {
    if (gOrigEmojiWidgetOnToggle) {
        ((void (*)(id, SEL))gOrigEmojiWidgetOnToggle)(self, _cmd);
    }
    AgarBrightenEmojiWidgetToggle(self);
}

static void Agar_emojiWidgetToggleSelector(id self, SEL _cmd, BOOL show) {
    if (gOrigEmojiWidgetToggleSel) {
        ((void (*)(id, SEL, BOOL))gOrigEmojiWidgetToggleSel)(self, _cmd, show);
    }
    AgarBrightenEmojiWidgetToggle(self);
}

static void AgarActivateOfflineHudWidgets(id hud) {
    if (!hud) return;
    SEL addEmojiSel = NSSelectorFromString(@"addEmojiWidget");
    if ([hud respondsToSelector:addEmojiSel]) {
        ((void (*)(id, SEL))objc_msgSend)(hud, addEmojiSel);
    }
    SEL addCollectiblesSel = NSSelectorFromString(@"addCollectiblesCounter");
    if ([hud respondsToSelector:addCollectiblesSel]) {
        ((void (*)(id, SEL))objc_msgSend)(hud, addCollectiblesSel);
    }
    if ([AgarParityConfig shared].offlinePartyActive) {
        SEL addFriendTrackerSel = NSSelectorFromString(@"addFriendTrackerWidget");
        if ([hud respondsToSelector:addFriendTrackerSel]) {
            ((void (*)(id, SEL))objc_msgSend)(hud, addFriendTrackerSel);
            // Native Hud::addFriendTrackerWidget does NOT call startTracker! Find it in children CCArray & start it.
            Class ftCls = NSClassFromString(@"FriendTrackerWidget");
            SEL chSel = NSSelectorFromString(@"children");
            SEL countSel = NSSelectorFromString(@"count");
            SEL objAtSel = NSSelectorFromString(@"objectAtIndex:");
            if (ftCls && [hud respondsToSelector:chSel]) {
                id kids = ((id (*)(id, SEL))objc_msgSend)(hud, chSel);
                if (kids && [kids respondsToSelector:countSel] && [kids respondsToSelector:objAtSel]) {
                    NSUInteger n = ((NSUInteger (*)(id, SEL))objc_msgSend)(kids, countSel);
                    for (NSUInteger i = 0; i < n && i < 64; ++i) {
                        id k = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(kids, objAtSel, i);
                        if ([k isKindOfClass:ftCls]) {
                            SEL stSel = NSSelectorFromString(@"startTracker");
                            if ([k respondsToSelector:stSel]) {
                                ((void (*)(id, SEL))objc_msgSend)(k, stSel);
                            }
                            SEL visSel = NSSelectorFromString(@"setVisible:");
                            if ([k respondsToSelector:visSel]) {
                                ((void (*)(id, SEL, BOOL))objc_msgSend)(k, visSel, YES);
                            }
                            SEL opSel = NSSelectorFromString(@"setOpacity:");
                            if ([k respondsToSelector:opSel]) {
                                ((void (*)(id, SEL, uint8_t))objc_msgSend)(k, opSel, 255);
                            }
                        }
                    }
                }
            }
        }
    }
}

static void Agar_hudSetupOffline(id self, SEL _cmd) {
    if ([AgarParityConfig shared].burstModeActive &&
        [self respondsToSelector:NSSelectorFromString(@"setupFreeForAllBurstHud")]) {
        ((void (*)(id, SEL))objc_msgSend)(self, NSSelectorFromString(@"setupFreeForAllBurstHud"));
    } else if (gOrigHudSetupOffline) {
        ((void (*)(id, SEL))gOrigHudSetupOffline)(self, _cmd);
    }
    AgarActivateOfflineHudWidgets(self);
}

static void Agar_hudSetupOfflineSolo(id self, SEL _cmd) {
    if (gOrigHudSetupOfflineSolo) ((void (*)(id, SEL))gOrigHudSetupOfflineSolo)(self, _cmd);
    AgarActivateOfflineHudWidgets(self);
}

struct AgarEmojiInfo {
    std::string id;
    std::string visualSource;
    uint64_t order;
};
static_assert(sizeof(AgarEmojiInfo) == 0x38, "EmojiInfo ABI size mismatch");

static void Agar_emojiWidgetSetupEmojis(id self, SEL _cmd) {
    if (gOrigEmojiWidgetSetupEmojis) {
        ((void (*)(id, SEL))gOrigEmojiWidgetSetupEmojis)(self, _cmd);
    }
    if (!self || ![AgarParityConfig shared].unlockAllEmojis) {
        AgarBrightenEmojiWidgetToggle(self);
        return;
    }

    @try {
        NSString *plistPath = [[NSBundle mainBundle] pathForResource:@"AgarAllEmojis" ofType:@"plist"];
        NSArray *allEmojis = plistPath.length ? [NSArray arrayWithContentsOfFile:plistPath] : nil;
        if (![allEmojis isKindOfClass:[NSArray class]] || allEmojis.count == 0) return;

        SEL createSel = NSSelectorFromString(@"createEmojiSelectorButton:");
        if (![self respondsToSelector:createSel]) return;

        for (id item in allEmojis) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *eid = item[@"id"];
            NSString *vis = item[@"visualSource"];
            NSNumber *ord = item[@"order"];
            if (![eid isKindOfClass:[NSString class]] || !eid.length) continue;
            if ([eid isEqualToString:@"emoji_default"] || [eid isEqualToString:@"emoji_scared"]) continue;
            if (![vis isKindOfClass:[NSString class]] || !vis.length) {
                vis = [eid stringByAppendingString:@".png"];
            }
            AgarEmojiInfo info;
            info.id = std::string(eid.UTF8String ?: "");
            info.visualSource = std::string(vis.UTF8String ?: "");
            info.order = ord ? ord.unsignedLongLongValue : 100ULL;
            ((void (*)(id, SEL, const AgarEmojiInfo *))objc_msgSend)(self, createSel, &info);
        }

        Ivar selIvar = class_getInstanceVariable([self class], "_selector");
        if (selIvar) {
            id scrollList = object_getIvar(self, selIvar);
            SEL alignSel = NSSelectorFromString(@"align");
            if (scrollList && [scrollList respondsToSelector:alignSel]) {
                ((void (*)(id, SEL))objc_msgSend)(scrollList, alignSel);
            }
        }
        AgarBrightenEmojiWidgetToggle(self);
    } @catch (...) {
    }
}

static BOOL Agar_userSettingsShowSkins(id self, SEL _cmd) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:@"agar_us_showSkins"] != nil) {
        return [ud boolForKey:@"agar_us_showSkins"];
    }
    if ([AgarParityConfig shared].unlockAllSkins) return YES;
    return gOrigUserSettingsShowSkins ? ((BOOL (*)(id, SEL))gOrigUserSettingsShowSkins)(self, _cmd) : YES;
}

static int Agar_userInfoLevel(id self, SEL _cmd) {
    AgarSyncUserInfoIvars(self);
    (void)_cmd;
    return (int)MAX(1, [AgarParityConfig shared].playerLevel);
}

static int Agar_userInfoXpInLevel(id self, SEL _cmd) {
    AgarSyncUserInfoIvars(self);
    (void)_cmd;
    return (int)MAX(0, [AgarParityConfig shared].playerXP);
}

static int Agar_userInfoJoinedLevel(id self, SEL _cmd) {
    AgarSyncUserInfoIvars(self);
    (void)_cmd;
    return (int)MAX(1, [AgarParityConfig shared].playerLevel);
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
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:@"agar_us_showEmojiWidget"] != nil) {
        return [ud boolForKey:@"agar_us_showEmojiWidget"];
    }
    if ([AgarParityConfig shared].unlockAllEmojis) return YES;
    return gOrigUserSettingsShowEmoji ? ((BOOL (*)(id, SEL))gOrigUserSettingsShowEmoji)(self, _cmd) : YES;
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

static IMP gOrigContentPartyCreate = NULL;
static IMP gOrigContentPartyJoin = NULL;
static IMP gOrigContentPartyCreatedPlay = NULL;
static IMP gOrigContentPartyCreatedLeave = NULL;
static IMP gOrigContentMyPartyNumCells = NULL;
static IMP gOrigContentMyPartyCellAt = NULL;
static IMP gOrigContentMyPartyRefreshCell = NULL;
static IMP gOrigContentMyPartyPlay = NULL;
static __weak id gActiveContentMyParty = nil;

extern "C" void AgarSetNativePartyCode(NSString *code) {
    @try {
        intptr_t slide = _dyld_get_image_vmaddr_slide(0);
        auto getSingleton = (void *(*)(void))(uintptr_t)(0x100004620ULL + slide);
        void *singleton = getSingleton();
        if (!singleton) return;
        uint8_t *partyMgr = *(uint8_t **)((uint8_t *)singleton + 8);
        if (!partyMgr) return;
        std::string *codeStr = (std::string *)(partyMgr + 8);
        *codeStr = code.length ? std::string(code.UTF8String) : std::string();
    } @catch (...) {
    }
}

extern "C" void AgarRefreshActiveMyPartyView(void) {
    id mp = gActiveContentMyParty;
    if (!mp) return;
    SEL refreshSel = NSSelectorFromString(@"refresh");
    if ([mp respondsToSelector:refreshSel]) {
        ((void (*)(id, SEL))objc_msgSend)(mp, refreshSel);
    }
    SEL contentSel = NSSelectorFromString(@"content");
    if ([mp respondsToSelector:contentSel]) {
        id contentView = ((id (*)(id, SEL))objc_msgSend)(mp, contentSel);
        SEL tvSel = NSSelectorFromString(@"tableView");
        if (contentView && [contentView respondsToSelector:tvSel]) {
            id tv = ((id (*)(id, SEL))objc_msgSend)(contentView, tvSel);
            SEL reloadSel = NSSelectorFromString(@"reloadData");
            if (tv && [tv respondsToSelector:reloadSel]) {
                ((void (*)(id, SEL))objc_msgSend)(tv, reloadSel);
            }
        }
    }
}

static id AgarActiveMenuPartyModeController(void) {
    id sm = GetStateMachine();
    if (!sm) return nil;
    SEL topSel = NSSelectorFromString(@"currentStateInstance");
    id inst = [sm respondsToSelector:topSel] ? ((id (*)(id, SEL))objc_msgSend)(sm, topSel) : nil;
    if (inst && [inst isKindOfClass:NSClassFromString(@"MenuPartyMode")]) return inst;
    SEL instSel = NSSelectorFromString(@"instanceOfState:");
    if ([sm respondsToSelector:instSel]) {
        for (unsigned int sid = 85; sid <= 105; sid++) {
            id candidate = ((id (*)(id, SEL, unsigned int))objc_msgSend)(sm, instSel, sid);
            if (candidate && [candidate isKindOfClass:NSClassFromString(@"MenuPartyMode")]) {
                return candidate;
            }
        }
    }
    return nil;
}

static NSString *AgarGeneratePartyCode(void) {
    static NSString * const alphabet = @"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    NSMutableString *code = [NSMutableString stringWithCapacity:6];
    for (int i = 0; i < 6; i++) {
        [code appendFormat:@"%C", [alphabet characterAtIndex:arc4random_uniform((uint32_t)alphabet.length)]];
    }
    return code;
}

static void Agar_contentPartyCreateCallback(id self, SEL _cmd) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers) {
        NSString *code = AgarGeneratePartyCode();
        cfg.partyCode = code;
        cfg.offlinePartyActive = YES;
        [cfg save];
        AgarSetNativePartyCode(code);

        id menuParty = AgarActiveMenuPartyModeController();
        if (menuParty) {
            SEL createdSel = NSSelectorFromString(@"partyCreated");
            SEL addMySel = NSSelectorFromString(@"addMyParty");
            if ([menuParty respondsToSelector:createdSel]) {
                ((void (*)(id, SEL))objc_msgSend)(menuParty, createdSel);
            }
            if ([menuParty respondsToSelector:addMySel]) {
                ((void (*)(id, SEL))objc_msgSend)(menuParty, addMySel);
            }
            return;
        }
    }
    if (gOrigContentPartyCreate) ((void (*)(id, SEL))gOrigContentPartyCreate)(self, _cmd);
}

static void Agar_contentPartyJoinCallback(id self, SEL _cmd) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers) {
        NSString *typed = nil;
        SEL contentSel = NSSelectorFromString(@"content");
        SEL inputBarSel = NSSelectorFromString(@"inputBar");
        SEL textSel = NSSelectorFromString(@"getLabelText");
        id view = [self respondsToSelector:contentSel] ? ((id (*)(id, SEL))objc_msgSend)(self, contentSel) : nil;
        id bar = (view && [view respondsToSelector:inputBarSel]) ? ((id (*)(id, SEL))objc_msgSend)(view, inputBarSel) : nil;
        if (bar && [bar respondsToSelector:textSel]) {
            const std::string &s = ((const std::string &(*)(id, SEL))objc_msgSend)(bar, textSel);
            if (!s.empty()) {
                typed = [[NSString stringWithUTF8String:s.c_str()] uppercaseString];
            }
        }
        if (typed.length != 6) {
            typed = (cfg.partyCode.length == 6) ? cfg.partyCode : AgarGeneratePartyCode();
        }
        cfg.partyCode = typed;
        cfg.offlinePartyActive = YES;
        [cfg save];
        AgarSetNativePartyCode(typed);

        id menuParty = AgarActiveMenuPartyModeController();
        if (menuParty) {
            SEL joinedSel = NSSelectorFromString(@"partyJoined");
            SEL addMySel = NSSelectorFromString(@"addMyParty");
            if ([menuParty respondsToSelector:joinedSel]) {
                ((void (*)(id, SEL))objc_msgSend)(menuParty, joinedSel);
            }
            if ([menuParty respondsToSelector:addMySel]) {
                ((void (*)(id, SEL))objc_msgSend)(menuParty, addMySel);
            }
            return;
        }
    }
    if (gOrigContentPartyJoin) ((void (*)(id, SEL))gOrigContentPartyJoin)(self, _cmd);
}

static void Agar_contentPartyCreatedLeave(id self, SEL _cmd) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers) {
        cfg.offlinePartyActive = NO;
        [cfg save];
        AgarSetNativePartyCode(@"");
        id menuParty = AgarActiveMenuPartyModeController();
        if (menuParty) {
            SEL remSel = NSSelectorFromString(@"removeMyParty");
            SEL modeSel = NSSelectorFromString(@"partyMode");
            if ([menuParty respondsToSelector:remSel]) ((void (*)(id, SEL))objc_msgSend)(menuParty, remSel);
            if ([menuParty respondsToSelector:modeSel]) ((void (*)(id, SEL))objc_msgSend)(menuParty, modeSel);
            return;
        }
    }
    if (gOrigContentPartyCreatedLeave) ((void (*)(id, SEL))gOrigContentPartyCreatedLeave)(self, _cmd);
}

static void Agar_contentPartyPlayClassic(id self, SEL _cmd) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers) {
        if (cfg.customServerEnabled) {
            [[AgarMacroServerClient shared] connectToHost:cfg.customServerHost
                                                     port:(uint16_t)cfg.customServerPort
                                                 nickname:cfg.playerNickname
                                                     skin:@""];
        }
        id sm = GetStateMachine();
        SEL playSel = NSSelectorFromString(@"playAppropriateClassicGameMode");
        if (sm && [sm respondsToSelector:playSel]) {
            ((void (*)(id, SEL))objc_msgSend)(sm, playSel);
            return;
        }
    }
    IMP orig = [self isKindOfClass:NSClassFromString(@"ContentMyParty")] ? gOrigContentMyPartyPlay : gOrigContentPartyCreatedPlay;
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static NSArray<NSString *> *AgarOfflinePartyMemberNames(void) {
    AgarParityConfig *cfg = [AgarParityConfig shared];
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    NSString *host = cfg.playerNickname.length ? cfg.playerNickname : @"Player";
    [list addObject:[NSString stringWithFormat:@"%@ (Host)", host]];
    for (NSString *botName in cfg.partyBotNames) {
        if (botName.length) [list addObject:botName];
    }
    return list;
}

static NSUInteger Agar_contentMyPartyNumCells(id self, SEL _cmd, id tableView) {
    gActiveContentMyParty = self;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers && cfg.offlinePartyActive) {
        return AgarOfflinePartyMemberNames().count;
    }
    return gOrigContentMyPartyNumCells
        ? ((NSUInteger (*)(id, SEL, id))gOrigContentMyPartyNumCells)(self, _cmd, tableView)
        : 0;
}

static id Agar_contentMyPartyCellAt(id self, SEL _cmd, id tableView, NSUInteger index, CGSize parentSize) {
    gActiveContentMyParty = self;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers && cfg.offlinePartyActive) {
        id cell = nil;
        SEL deqSel = NSSelectorFromString(@"dequeueReusableCellView");
        if (tableView && [tableView respondsToSelector:deqSel]) {
            cell = ((id (*)(id, SEL))objc_msgSend)(tableView, deqSel);
        }
        if (!cell) {
            Class fcCls = NSClassFromString(@"FriendCellView");
            SEL makeSel = NSSelectorFromString(@"reusableCellViewWithParentSize:");
            if (fcCls && [fcCls respondsToSelector:makeSel]) {
                cell = ((id (*)(Class, SEL, CGSize))objc_msgSend)(fcCls, makeSel, parentSize);
            }
        }
        NSArray<NSString *> *members = AgarOfflinePartyMemberNames();
        NSString *uname = (index < members.count) ? members[index] : @"Bot";
        if (cell) {
            SEL setupSel = NSSelectorFromString(@"setupWithUserPictureURL:username:index:isOnline:");
            if ([cell respondsToSelector:setupSel]) {
                ((void (*)(id, SEL, id, id, NSUInteger, BOOL))objc_msgSend)(cell, setupSel, @"", uname, index, YES);
            }
            SEL delSel = NSSelectorFromString(@"setDelegate:");
            if ([cell respondsToSelector:delSel]) {
                ((void (*)(id, SEL, id))objc_msgSend)(cell, delSel, self);
            }
        }
        return cell;
    }
    return gOrigContentMyPartyCellAt
        ? ((id (*)(id, SEL, id, NSUInteger, CGSize))gOrigContentMyPartyCellAt)(self, _cmd, tableView, index, parentSize)
        : nil;
}

static void Agar_contentMyPartyRefreshCell(id self, SEL _cmd, id tableView, id cellView, NSUInteger index) {
    gActiveContentMyParty = self;
    AgarParityConfig *cfg = [AgarParityConfig shared];
    if (cfg.blockRealServers && cfg.offlinePartyActive && cellView) {
        NSArray<NSString *> *members = AgarOfflinePartyMemberNames();
        NSString *uname = (index < members.count) ? members[index] : @"Bot";
        SEL setupSel = NSSelectorFromString(@"setupWithUserPictureURL:username:index:isOnline:");
        if ([cellView respondsToSelector:setupSel]) {
            ((void (*)(id, SEL, id, id, NSUInteger, BOOL))objc_msgSend)(cellView, setupSel, @"", uname, index, YES);
        }
        return;
    }
    if (gOrigContentMyPartyRefreshCell) {
        ((void (*)(id, SEL, id, id, NSUInteger))gOrigContentMyPartyRefreshCell)(self, _cmd, tableView, cellView, index);
    }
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
        AgarSwizzleInstance(smCls, NSSelectorFromString(@"playBurstModeGame"), (IMP)Agar_playBurstModeGame, &gOrigPlayBurst);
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
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"maybeLockBurstButton"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"startAdsPolling"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"canPlayBattleRoyale"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"canPlayRush"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"canPlayBurst"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"getPreGameLevel"), (IMP)Agar_menuMainPreGameLevel, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"getPreGameXP"), (IMP)Agar_menuMainPreGameXP, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"updateProfileInfo"), (IMP)Agar_menuMainUpdateProfileInfo, &gOrigMenuMainUpdateProfile);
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
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"burstPlayButtonCallback"), (IMP)Agar_burstPlayButtonCallback, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"massButtonCallback"), (IMP)Agar_menuMassButtonCallback, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"xpButtonCallback"), (IMP)Agar_menuXpButtonCallback, NULL);
        AgarSwizzleInstance(menuMainCls, NSSelectorFromString(@"enterWithPreviousState:fromStack:"), (IMP)Agar_menuMainEnter, &gOrigMenuMainEnter);
    }

    Class menuMainViewCls = NSClassFromString(@"MenuMainView");
    if (menuMainViewCls) {
        AgarSwizzleInstance(menuMainViewCls, NSSelectorFromString(@"lockBurstButtonWithLevel:"), (IMP)Agar_menuMainViewLockBurst, NULL);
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
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"init"), (IMP)Agar_usInit, &gOrigUsInit);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"maybeUpdateSettingsOnServer"), (IMP)Agar_userSettingsMaybeUpdateServer, NULL);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"unknownSkinFallbackEquip"), (IMP)Agar_noopVoid, NULL);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"showEmojiWidget"), (IMP)Agar_userSettingsShowEmoji, &gOrigUserSettingsShowEmoji);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"showSkins"), (IMP)Agar_userSettingsShowSkins, &gOrigUserSettingsShowSkins);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"loadDefaultSettings:"), (IMP)Agar_usLoadDefaultSettings, &gOrigUsLoadDefaultSettings);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setShowArrow:"), (IMP)Agar_usSetShowArrow, &gOrigUsSetShowArrow);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setShowMass:"), (IMP)Agar_usSetShowMass, &gOrigUsSetShowMass);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setDirectionOnTouch:"), (IMP)Agar_usSetDirectionOnTouch, &gOrigUsSetDirectionOnTouch);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setMenuSfx:"), (IMP)Agar_usSetMenuSfx, &gOrigUsSetMenuSfx);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setArenaSfx:"), (IMP)Agar_usSetArenaSfx, &gOrigUsSetArenaSfx);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setShowPlayerLevel:"), (IMP)Agar_usSetShowPlayerLevel, &gOrigUsSetShowPlayerLevel);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setShowNicknames:"), (IMP)Agar_usSetShowNicknames, &gOrigUsSetShowNicknames);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setShowSkins:"), (IMP)Agar_usSetShowSkins, &gOrigUsSetShowSkins);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setShowEmojiWidget:"), (IMP)Agar_usSetShowEmojiWidget, &gOrigUsSetShowEmojiWidget);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setControlType:"), (IMP)Agar_usSetControlType, &gOrigUsSetControlType);
        AgarSwizzleInstance(userSettingsCls, NSSelectorFromString(@"setDarkTheme:"), (IMP)Agar_usSetDarkTheme, &gOrigUsSetDarkTheme);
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

    Class offlineContCls = NSClassFromString(@"OfflineContinueGame");
    if (offlineContCls) {
        AgarSwizzleInstance(offlineContCls,
                            NSSelectorFromString(@"enterWithPreviousState:fromStack:"),
                            (IMP)Agar_offlineContinueEnter,
                            &gOrigOfflineContinueEnter);
    }

    Class menuShopCls = NSClassFromString(@"MenuShop");
    if (menuShopCls) {
        AgarSwizzleInstance(menuShopCls, NSSelectorFromString(@"massButtonCallback"), (IMP)Agar_menuMassButtonCallback, NULL);
        AgarSwizzleInstance(menuShopCls, NSSelectorFromString(@"xpButtonCallback"), (IMP)Agar_menuXpButtonCallback, NULL);
    }

    Class rushGameOverCls = NSClassFromString(@"MenuRushGameOver");
    if (rushGameOverCls) {
        AgarSwizzleInstance(rushGameOverCls, NSSelectorFromString(@"backButtonCallback"), (IMP)Agar_menuRushGameOverBack, &gOrigMenuRushGameOverBack);
    }

    Class contentPartyModeCls = NSClassFromString(@"ContentPartyMode");
    if (contentPartyModeCls) {
        AgarSwizzleInstance(contentPartyModeCls, NSSelectorFromString(@"createPartyButtonCallback"), (IMP)Agar_contentPartyCreateCallback, &gOrigContentPartyCreate);
    }

    Class contentPartyJoinCls = NSClassFromString(@"ContentPartyJoin");
    if (contentPartyJoinCls) {
        AgarSwizzleInstance(contentPartyJoinCls, NSSelectorFromString(@"joinPartyButtonCallback"), (IMP)Agar_contentPartyJoinCallback, &gOrigContentPartyJoin);
    }

    Class contentCreatedOrJoinedCls = NSClassFromString(@"ContentPartyCreatedOrJoined");
    if (contentCreatedOrJoinedCls) {
        AgarSwizzleInstance(contentCreatedOrJoinedCls, NSSelectorFromString(@"playClassicButtonCallback"), (IMP)Agar_contentPartyPlayClassic, &gOrigContentPartyCreatedPlay);
        AgarSwizzleInstance(contentCreatedOrJoinedCls, NSSelectorFromString(@"leavePartyButtonCallback"), (IMP)Agar_contentPartyCreatedLeave, &gOrigContentPartyCreatedLeave);
    }

    Class contentMyPartyCls = NSClassFromString(@"ContentMyParty");
    if (contentMyPartyCls) {
        AgarSwizzleInstance(contentMyPartyCls, NSSelectorFromString(@"numberOfCellsInTableView:"), (IMP)Agar_contentMyPartyNumCells, &gOrigContentMyPartyNumCells);
        AgarSwizzleInstance(contentMyPartyCls, NSSelectorFromString(@"tableView:cellViewAtIndex:parentSize:"), (IMP)Agar_contentMyPartyCellAt, &gOrigContentMyPartyCellAt);
        AgarSwizzleInstance(contentMyPartyCls, NSSelectorFromString(@"tableView:refreshCellView:atIndex:"), (IMP)Agar_contentMyPartyRefreshCell, &gOrigContentMyPartyRefreshCell);
        AgarSwizzleInstance(contentMyPartyCls, NSSelectorFromString(@"playClassicButtonCallback"), (IMP)Agar_contentPartyPlayClassic, &gOrigContentMyPartyPlay);
    }

    if ([AgarParityConfig shared].offlinePartyActive && [AgarParityConfig shared].partyCode.length > 0) {
        AgarSetNativePartyCode([AgarParityConfig shared].partyCode);
    }

    Class emojiCls = NSClassFromString(@"EmojiWidget");
    if (emojiCls) {
        AgarSwizzleClass(emojiCls, NSSelectorFromString(@"shouldShowEmojiWidget"), (IMP)Agar_alwaysYES, NULL);
        AgarSwizzleInstance(emojiCls, NSSelectorFromString(@"didLoadFromCCBAfterChildren"), (IMP)Agar_emojiWidgetDidLoad, &gOrigEmojiWidgetDidLoad);
        AgarSwizzleInstance(emojiCls, NSSelectorFromString(@"setupEmojis"), (IMP)Agar_emojiWidgetSetupEmojis, &gOrigEmojiWidgetSetupEmojis);
        AgarSwizzleInstance(emojiCls, NSSelectorFromString(@"onToggle"), (IMP)Agar_emojiWidgetOnToggle, &gOrigEmojiWidgetOnToggle);
        AgarSwizzleInstance(emojiCls, NSSelectorFromString(@"toggleSelector:"), (IMP)Agar_emojiWidgetToggleSelector, &gOrigEmojiWidgetToggleSel);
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
        AgarSwizzleInstance(pauseCls, NSSelectorFromString(@"quitCancelButtonCallback"), (IMP)Agar_menuPauseQuitCancel, &gOrigMenuPauseQuitCancel);
        AgarSwizzleInstance(pauseCls, NSSelectorFromString(@"dismissPopupCallback"), (IMP)Agar_menuPauseDismiss, &gOrigMenuPauseDismiss);
    }

    Class baseArenaCls = NSClassFromString(@"BaseArenaState");
    if (baseArenaCls) {
        AgarSwizzleInstance(baseArenaCls, NSSelectorFromString(@"leaveArena"), (IMP)Agar_baseArenaLeaveArena, &gOrigBaseArenaLeave);
    }
}
