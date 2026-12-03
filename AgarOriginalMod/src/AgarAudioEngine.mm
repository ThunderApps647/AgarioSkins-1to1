#import "AgarAudioEngine.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <mach-o/dyld.h>
#include <mutex>
#include <string>
#include <unordered_map>
#include <algorithm>
#include <cctype>

namespace {

static constexpr size_t kVoiceCount = 16;

struct AudioVoice {
    AVAudioPlayerNode *player = nil;
    AVAudioUnitVarispeed *varispeed = nil;
    uint32_t activeHandle = 0;
    uint32_t useOrder = 0;
    bool looping = false;
    std::string baseName;
};

static void *sPatchedVtable[24] = {};
static uint32_t (*sOrigPlayEffect)(void *, const std::string *, bool, float, float) = nullptr; // fallback unused
static void (*sOrigStopAll)(void *) = nullptr;
static void (*sOrigStopOne)(void *, uint32_t) = nullptr;

static std::mutex sAudioMutex;
static AVAudioEngine *sEngine = nil;
static AVAudioFormat *sMixerFormat = nil;
static AudioVoice sVoices[kVoiceCount];
static NSMutableDictionary<NSString *, AVAudioPCMBuffer *> *sBufferCache = nil;
static uint32_t sNextHandle = 1;
static uint32_t sUseCounter = 1;
static std::unordered_map<std::string, CFTimeInterval> sLastPlayTimes;

static std::string ExtractBasename(const std::string &in) {
    size_t slash = in.find_last_of("/\\");
    return (slash == std::string::npos) ? in : in.substr(slash + 1);
}

static double MinDebounceForSound(const std::string &base) {
    if (base == "AGAR.IO_sfx_INGAME_shoot.mp3") return 0.165;
    if (base == "AGAR.IO_sfx_INGAME_eatCell.mp3") return 0.045;
    if (base == "AGAR.IO_sfx_INGAME_eatOwnCell.mp3") return 0.045;
    if (base == "AGAR.IO_sfx_INGAME_split.mp3") return 0.040;
    if (base == "AGAR.IO_sfx_INGAME_splitBecauseVirus.mp3") return 0.055;
    if (base == "AGAR.IO_sfx_INGAME_gameOver.mp3") return 0.250;
    if (base == "AGAR.IO_sfx_MENU_click.mp3") return 0.025;
    return 0.015;
}

static bool AgarIsSoundEffectsEnabledLocked(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    // Respect explicit SFX mute preference if stored by UserSettings
    for (NSString *k in @[@"soundEffectsEnabled", @"sfxEnabled", @"isSoundEnabled", @"soundsEnabled"]) {
        id v = [ud objectForKey:k];
        if (v && [v respondsToSelector:@selector(boolValue)] && ![v boolValue]) {
            return false;
        }
    }
    return true;
}

static bool EnsureEngineStartedLocked(void) {
    if (!sEngine) {
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryAmbient error:nil];
        [session setActive:YES error:nil];

        sEngine = [[AVAudioEngine alloc] init];
        sMixerFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100.0 channels:2];
        sBufferCache = [NSMutableDictionary dictionary];

        AVAudioMixerNode *mixer = sEngine.mainMixerNode;
        for (size_t i = 0; i < kVoiceCount; i++) {
            AVAudioPlayerNode *player = [[AVAudioPlayerNode alloc] init];
            AVAudioUnitVarispeed *varispeed = [[AVAudioUnitVarispeed alloc] init];
            [sEngine attachNode:player];
            [sEngine attachNode:varispeed];
            [sEngine connect:player to:varispeed format:sMixerFormat];
            [sEngine connect:varispeed to:mixer format:sMixerFormat];
            sVoices[i].player = player;
            sVoices[i].varispeed = varispeed;
            sVoices[i].activeHandle = 0;
            sVoices[i].useOrder = 0;
            sVoices[i].looping = false;
        }
        [sEngine prepare];

        [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionInterruptionNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
            NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
            if (type && type.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded) {
                std::lock_guard<std::mutex> lock(sAudioMutex);
                if (sEngine && !sEngine.running) {
                    [[AVAudioSession sharedInstance] setActive:YES error:nil];
                    [sEngine startAndReturnError:nil];
                }
            }
        }];
    }

    if (!sEngine.running) {
        NSError *err = nil;
        [[AVAudioSession sharedInstance] setActive:YES error:nil];
        if (![sEngine startAndReturnError:&err]) {
            return false;
        }
    }
    return true;
}

static NSString *ResolveAudioPathLocked(NSString *name) {
    if (!name.length) return nil;
    NSBundle *bundle = [NSBundle mainBundle];
    if ([name isAbsolutePath] && [[NSFileManager defaultManager] fileExistsAtPath:name]) {
        return name;
    }
    NSString *base = [name lastPathComponent];
    NSString *stem = [base stringByDeletingPathExtension];
    NSString *ext = [base pathExtension];
    if (ext.length) {
        NSString *p = [bundle pathForResource:stem ofType:ext];
        if (p.length) return p;
    }
    NSString *pMp3 = [bundle pathForResource:stem ofType:@"mp3"];
    if (pMp3.length) return pMp3;
    NSString *direct = [[bundle bundlePath] stringByAppendingPathComponent:base];
    if ([[NSFileManager defaultManager] fileExistsAtPath:direct]) return direct;
    return nil;
}

static AVAudioPCMBuffer *LoadBufferLocked(const std::string &rawName) {
    NSString *key = [NSString stringWithUTF8String:rawName.c_str()];
    if (!key.length) return nil;

    AVAudioPCMBuffer *cached = sBufferCache[key];
    if (cached) return cached;

    NSString *path = ResolveAudioPathLocked(key);
    if (!path.length) return nil;

    NSURL *url = [NSURL fileURLWithPath:path];
    NSError *err = nil;
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:url error:&err];
    if (!file || err || file.length <= 0) return nil;

    AVAudioFrameCount srcFrames = (AVAudioFrameCount)file.length;
    AVAudioFormat *srcFmt = file.processingFormat;
    AVAudioPCMBuffer *srcBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:srcFmt frameCapacity:srcFrames];
    if (![file readIntoBuffer:srcBuf error:&err] || err || srcBuf.frameLength == 0) {
        return nil;
    }

    if ([srcFmt isEqual:sMixerFormat]) {
        sBufferCache[key] = srcBuf;
        return srcBuf;
    }

    AVAudioConverter *converter = [[AVAudioConverter alloc] initFromFormat:srcFmt toFormat:sMixerFormat];
    if (!converter) return nil;

    double ratio = sMixerFormat.sampleRate / std::max(1.0, srcFmt.sampleRate);
    AVAudioFrameCount dstCap = (AVAudioFrameCount)(srcBuf.frameLength * ratio) + 256;
    AVAudioPCMBuffer *dstBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:sMixerFormat frameCapacity:dstCap];

    __block BOOL provided = NO;
    AVAudioConverterInputBlock inBlock = ^AVAudioBuffer * _Nullable(AVAudioPacketCount inNumberOfPackets,
                                                                   AVAudioConverterInputStatus *outStatus) {
        (void)inNumberOfPackets;
        if (provided) {
            *outStatus = AVAudioConverterInputStatus_EndOfStream;
            return nil;
        }
        provided = YES;
        *outStatus = AVAudioConverterInputStatus_HaveData;
        return srcBuf;
    };

    err = nil;
    [converter convertToBuffer:dstBuf error:&err withInputFromBlock:inBlock];
    if (err || dstBuf.frameLength == 0) return nil;

    sBufferCache[key] = dstBuf;
    return dstBuf;
}

static uint32_t PlayEffectInternal(const std::string &filename, float volume, bool loop, float pitch) {
    if (filename.empty()) return 0;
    std::string base = ExtractBasename(filename);
    if (base.empty()) return 0;

    std::lock_guard<std::mutex> lock(sAudioMutex);
    if (!AgarIsSoundEffectsEnabledLocked()) return 0;

    CFTimeInterval now = CACurrentMediaTime();
    if (!loop) {
        double minDt = MinDebounceForSound(base);
        auto it = sLastPlayTimes.find(base);
        if (it != sLastPlayTimes.end() && (now - it->second) < minDt) {
            return 0;
        }
        sLastPlayTimes[base] = now;
    }

    if (!EnsureEngineStartedLocked()) return 0;
    AVAudioPCMBuffer *buf = LoadBufferLocked(base);
    if (!buf) {
        buf = LoadBufferLocked(filename);
        if (!buf) return 0;
    }

    // Cap concurrent shoot voices cleanly to 2 so rapid ejects decay naturally without cutting off harshly
    size_t bestIdx = SIZE_MAX;
    if (base == "AGAR.IO_sfx_INGAME_shoot.mp3") {
        size_t activeShootCount = 0;
        size_t oldestShootIdx = SIZE_MAX;
        uint32_t oldestShootOrder = UINT32_MAX;
        for (size_t i = 0; i < kVoiceCount; i++) {
            if (!sVoices[i].looping && sVoices[i].baseName == base && sVoices[i].player.playing) {
                activeShootCount++;
                if (sVoices[i].useOrder < oldestShootOrder) {
                    oldestShootOrder = sVoices[i].useOrder;
                    oldestShootIdx = i;
                }
            }
        }
        if (activeShootCount >= 2 && oldestShootIdx != SIZE_MAX) {
            bestIdx = oldestShootIdx;
        }
    }
    uint32_t bestOrder = UINT32_MAX;
    if (bestIdx == SIZE_MAX) {
        for (size_t i = 0; i < kVoiceCount; i++) {
            if (!sVoices[i].player.playing) {
                bestIdx = i;
                break;
            }
            if (!sVoices[i].looping && sVoices[i].useOrder < bestOrder) {
                bestOrder = sVoices[i].useOrder;
                bestIdx = i;
            }
        }
    }
    if (bestIdx == SIZE_MAX) {
        bestIdx = 0;
        for (size_t i = 1; i < kVoiceCount; i++) {
            if (sVoices[i].useOrder < sVoices[bestIdx].useOrder) bestIdx = i;
        }
    }

    AudioVoice &v = sVoices[bestIdx];
    [v.player stop];

    float clampedVol = std::max(0.0f, std::min(1.0f, volume));
    float clampedPitch = (pitch > 0.05f) ? std::max(0.65f, std::min(1.5f, pitch)) : 1.0f;

    uint32_t handle = sNextHandle++;
    if (handle == 0) handle = sNextHandle++;

    v.activeHandle = handle;
    v.useOrder = sUseCounter++;
    v.looping = loop;
    v.baseName = base;
    v.varispeed.rate = clampedPitch;
    v.player.volume = clampedVol;

    AVAudioPlayerNodeBufferOptions opts = loop ? AVAudioPlayerNodeBufferLoops : 0;
    [v.player scheduleBuffer:buf
                      atTime:nil
                     options:opts
           completionHandler:^{
        // Leave handle until reused or stopped
    }];
    if (sEngine.running) {
        [v.player play];
    }
    return handle;
}

// mc::Audio vtable[13] (+0x68): uint32_t playEffect(mc::Audio*, const std::string*, float volume, bool loop, float pitch)
static uint32_t HookedMcAudioPlayEffect(void *self, const std::string *filePtr, float volume, bool loop, float pitch) {
    (void)self;
    if (!filePtr) return 0;
    return PlayEffectInternal(*filePtr, volume, loop, pitch);
}

// mc::Audio vtable[14] (+0x70): void stopAllEffects(mc::Audio*)
static void HookedMcAudioStopAllEffects(void *self) {
    if (sOrigStopAll) sOrigStopAll(self);
    std::lock_guard<std::mutex> lock(sAudioMutex);
    for (size_t i = 0; i < kVoiceCount; i++) {
        if (sVoices[i].player) {
            [sVoices[i].player stop];
        }
        sVoices[i].activeHandle = 0;
        sVoices[i].looping = false;
        sVoices[i].baseName.clear();
    }
}

// mc::Audio vtable[15] (+0x78): void stopEffect(mc::Audio*, uint32_t handle)
static void HookedMcAudioStopEffect(void *self, uint32_t handle) {
    if (sOrigStopOne) sOrigStopOne(self, handle);
    if (handle == 0) return;
    std::lock_guard<std::mutex> lock(sAudioMutex);
    for (size_t i = 0; i < kVoiceCount; i++) {
        if (sVoices[i].activeHandle == handle) {
            if (sVoices[i].player) [sVoices[i].player stop];
            sVoices[i].activeHandle = 0;
            sVoices[i].looping = false;
            sVoices[i].baseName.clear();
        }
    }
}

} // namespace

extern "C" void AgarInstallAudioEngineHook(void) {
    @try {
        intptr_t slide = _dyld_get_image_vmaddr_slide(0);
        using GetAudioFn = void *(*)(void);
        auto getAudio = (GetAudioFn)(uintptr_t)(0x100b32bfcULL + slide);
        void *audioInst = getAudio();
        if (!audioInst) return;

        void **origVt = *(void ***)audioInst;
        if (!origVt) return;
        for (size_t i = 0; i < 20; i++) {
            sPatchedVtable[i] = origVt[i];
        }
        (void)sOrigPlayEffect;
        sOrigStopAll = (void (*)(void *))origVt[14];
        sOrigStopOne = (void (*)(void *, uint32_t))origVt[15];

        sPatchedVtable[13] = (void *)&HookedMcAudioPlayEffect;
        sPatchedVtable[14] = (void *)&HookedMcAudioStopAllEffects;
        sPatchedVtable[15] = (void *)&HookedMcAudioStopEffect;

        *(void ***)audioInst = sPatchedVtable;

        // Prewarm common arena SFX on background queue so first shoot/eat/split has zero decode latency
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            std::lock_guard<std::mutex> lock(sAudioMutex);
            if (!sBufferCache) {
                sMixerFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100.0 channels:2];
                sBufferCache = [NSMutableDictionary dictionary];
            }
            const char *preload[] = {
                "AGAR.IO_sfx_INGAME_shoot.mp3",
                "AGAR.IO_sfx_INGAME_split.mp3",
                "AGAR.IO_sfx_INGAME_eatCell.mp3",
                "AGAR.IO_sfx_INGAME_eatOwnCell.mp3",
                "AGAR.IO_sfx_INGAME_splitBecauseVirus.mp3",
                "AGAR.IO_sfx_INGAME_gameOver.mp3",
                "AGAR.IO_sfx_MENU_click.mp3",
            };
            for (const char *f : preload) {
                LoadBufferLocked(f);
            }
        });
    } @catch (...) {
    }
}

extern "C" uint32_t AgarPlaySoundFile(const char *filename, float volume, float pitch) {
    if (!filename || !filename[0]) return 0;
    return PlayEffectInternal(std::string(filename), volume, false, pitch);
}

extern "C" double AgarLastTimeSoundPlayed(const char *filename) {
    if (!filename || !filename[0]) return 0.0;
    std::string base = ExtractBasename(std::string(filename));
    std::lock_guard<std::mutex> lock(sAudioMutex);
    auto it = sLastPlayTimes.find(base);
    return (it != sLastPlayTimes.end()) ? (double)it->second : 0.0;
}
