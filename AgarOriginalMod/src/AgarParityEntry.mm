#import <Foundation/Foundation.h>
#import "AgarAudioEngine.h"

extern void AgarInstallOfflineAndUnlockHooks(void);
extern "C" void AgarInstallGameplayAndModMenuHooks(void);

__attribute__((constructor))
static void AgarParityDylibInit(void) {
    @autoreleasepool {
        AgarInstallAudioEngineHook();
        AgarInstallOfflineAndUnlockHooks();
        AgarInstallGameplayAndModMenuHooks();
        NSLog(@"[AgarParity] libAgarParity.dylib initialized");
    }
}
