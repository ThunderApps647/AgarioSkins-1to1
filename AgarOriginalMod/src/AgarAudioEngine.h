#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

void AgarInstallAudioEngineHook(void);
uint32_t AgarPlaySoundFile(const char *filename, float volume, float pitch);

#ifdef __cplusplus
}
#endif
