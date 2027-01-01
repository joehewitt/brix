#ifndef BX_AUDIO_RECORDER_H
#define BX_AUDIO_RECORDER_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxMicrophoneAccessNotDetermined = 0,
    kBxMicrophoneAccessAuthorized = 1,
    kBxMicrophoneAccessDenied = 2,
    kBxMicrophoneAccessRestricted = 3,
};

enum {
    kBxAudioFormatAAC = 0,
    kBxAudioFormatAACStream = 1,
    kBxAudioFormatLossless = 2,
    kBxAudioFormatWave = 3,
};

enum {
    kBxAudioRecorderIdle = 0,
    kBxAudioRecorderStarting = 1,
    kBxAudioRecorderActive = 2,
    kBxAudioRecorderPaused = 3,
    kBxAudioRecorderInterrupted = 4,
    kBxAudioRecorderFinished = 5,
    kBxAudioRecorderFailed = 6,
};

enum {
    kBxAudioRecorderErrorAccessDenied = 1,
    kBxAudioRecorderErrorAccessRestricted = 2,
    kBxAudioRecorderErrorNoMicrophone = 3,
    kBxAudioRecorderErrorSettings = 4,
    kBxAudioRecorderErrorFile = 5,
    kBxAudioRecorderErrorNoAudio = 6,
    kBxAudioRecorderErrorRuntime = 7,
};

enum {
    kBxAudioRecorderEventState = 1,
    kBxAudioRecorderEventLevel = 2,
    kBxAudioRecorderEventError = 3,
    kBxAudioRecorderEventClipOpened = 4,
    kBxAudioRecorderEventClipClosed = 5,
    kBxAudioRecorderEventSpeech = 6,
};

enum {
    kBxAudioRecorderLevelPlain = 0,
    kBxAudioRecorderLevelInClip = 1,
    kBxAudioRecorderLevelReplayed = 2,
};

enum {
    kBxAudioRecorderClipDropped = 0,
    kBxAudioRecorderClipKept = 1,
};

enum {
    kBxAudioRecorderSimulateInterruption = 1,
    kBxAudioRecorderSimulateResume = 2,
};

extern "C" int32_t brixMicrophoneGetAccess(void);
extern "C" int32_t brixMicrophoneRequestAccess(void);
extern "C" int32_t brixMicrophoneFinishAccessRequest(int32_t descriptor);

extern "C" void* brixAudioRecorderCreate(bool synthetic);
extern "C" void brixAudioRecorderRelease(void* recorder);
extern "C" void brixAudioRecorderStart(
    void* recorder,
    const char* path,
    int32_t format,
    double sampleRate,
    int32_t channels,
    int32_t bitRate,
    double meterInterval,
    bool resumes,
    bool allowsHaptics
);
extern "C" void brixAudioRecorderListen(
    void* recorder,
    const char* folder,
    int32_t format,
    double sampleRate,
    int32_t channels,
    int32_t bitRate,
    double meterInterval,
    bool resumes,
    bool allowsHaptics,
    double lead,
    double hang,
    double window,
    double hop,
    double onset,
    double sureOnset,
    double release
);
extern "C" void brixAudioRecorderKeepOpen(void* recorder, bool held);
extern "C" void brixAudioRecorderRoll(void* recorder);
extern "C" void brixAudioRecorderPause(void* recorder);
extern "C" void brixAudioRecorderResume(void* recorder);
extern "C" int32_t brixAudioRecorderStop(void* recorder, bool discard);
extern "C" void brixAudioRecorderSimulate(void* recorder, int32_t kind);

extern "C" BRIX_WITHOUT_GC int32_t brixAudioRecorderGetEventDescriptor(void* recorder);
extern "C" int32_t brixAudioRecorderDrainEvents(int32_t descriptor);
extern "C" BRIX_WITHOUT_GC bool brixAudioRecorderNextEvent(void* recorder);
extern "C" BRIX_WITHOUT_GC int32_t brixAudioRecorderGetEventKind(void* recorder);
extern "C" BRIX_WITHOUT_GC int32_t brixAudioRecorderGetEventCode(void* recorder);
extern "C" BRIX_WITHOUT_GC const char* brixAudioRecorderGetEventMessage(void* recorder);
extern "C" BRIX_WITHOUT_GC double brixAudioRecorderGetEventTime(void* recorder);
extern "C" BRIX_WITHOUT_GC double brixAudioRecorderGetEventMoment(void* recorder);
extern "C" BRIX_WITHOUT_GC double brixAudioRecorderGetEventPeak(void* recorder);
extern "C" BRIX_WITHOUT_GC double brixAudioRecorderGetEventAverage(void* recorder);

#endif
