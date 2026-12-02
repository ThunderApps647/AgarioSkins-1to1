#import <Foundation/Foundation.h>

extern void AgarInstallOfflineAndUnlockHooks(void);
extern "C" void AgarInstallGameplayAndModMenuHooks(void);

__attribute__((constructor))
static void AgarParityDylibInit(void) {
    @autoreleasepool {
        AgarInstallOfflineAndUnlockHooks();
        AgarInstallGameplayAndModMenuHooks();
        NSLog(@"[AgarParity] libAgarParity.dylib initialized");
    }
}
