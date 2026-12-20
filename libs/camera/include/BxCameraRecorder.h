#ifndef BX_CAMERA_RECORDER_H
#define BX_CAMERA_RECORDER_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxMovieCodecHEVC = 0,
    kBxMovieCodecH264 = 1,
    kBxMovieCodecProRes422 = 2,
    kBxMovieCodecProRes422HQ = 3,
    kBxMovieCodecProRes422LT = 4,
    kBxMovieCodecProRes422Proxy = 5,
};

enum {
    kBxMovieFileMOV = 0,
    kBxMovieFileMP4 = 1,
};

enum {
    kBxMovieStabilizationInherit = -2,
};

enum {
    kBxRecordingIdle = 0,
    kBxRecordingStarting = 1,
    kBxRecordingActive = 2,
    kBxRecordingPaused = 3,
    kBxRecordingFinishing = 4,
    kBxRecordingFinished = 5,
    kBxRecordingFailed = 6,
};

enum {
    kBxRecorderChangeState = 1,
    kBxRecorderChangeProgress = 2,
    kBxRecorderChangeMeter = 4,
    kBxRecorderChangeError = 8,
};

enum {
    kBxMovieErrorUnsupported = 1,
    kBxMovieErrorWriter = 2,
    kBxMovieErrorNoFrames = 3,
    kBxMovieErrorBusy = 4,
    kBxMovieErrorMicrophoneDenied = 5,
    kBxMovieErrorMicrophoneUnavailable = 6,
};

enum {
    kBxAudioMeterPeak = 0,
    kBxAudioMeterRMS = 1,
    kBxAudioMeterChannels = 2,
    kBxAudioMeterCount = 3,
};

extern "C" void brixCameraSessionConfigureMovie(void* session, bool enabled, bool audio, bool dual, int32_t stabilization);
extern "C" void brixCameraSessionStartRecording(
    void* session,
    const char* path,
    int32_t codec,
    int32_t color,
    int32_t fileType,
    double fragment,
    bool located,
    double latitude,
    double longitude,
    double altitude
);
extern "C" int32_t brixCameraSessionStopRecording(void* session);
extern "C" void brixCameraSessionPauseRecording(void* session);
extern "C" void brixCameraSessionResumeRecording(void* session);

extern "C" int32_t brixCameraSessionTakeRecorderDescriptor(void* session);
extern "C" BRIX_WITHOUT_GC uint32_t brixCameraSessionTakeRecorderChanges(void* session);
extern "C" BRIX_WITHOUT_GC bool brixCameraSessionNextRecorderError(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetRecorderErrorKind(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetRecorderErrorMessage(void* session);

extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetRecordingState(void* session);
extern "C" BRIX_WITHOUT_GC int64_t brixCameraSessionGetRecordingDuration(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionGetRecordingDroppedFrames(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionPeekAudioMeter(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetAudioMeter(void* session, int32_t key);

#endif
