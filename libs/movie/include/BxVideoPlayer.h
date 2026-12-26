#ifndef BX_VIDEO_PLAYER_H
#define BX_VIDEO_PLAYER_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxVideoPlayerLoading = 1,
    kBxVideoPlayerPaused = 2,
    kBxVideoPlayerPlaying = 3,
    kBxVideoPlayerEnded = 4,
    kBxVideoPlayerFailed = 5,
};

enum {
    kBxVideoPlayerEventStatus = 1,
    kBxVideoPlayerEventFrame = 2,
    kBxVideoPlayerEventSeeked = 4,
    kBxVideoPlayerEventEnded = 8,
    kBxVideoPlayerEventFailed = 16,
};

extern "C" void* brixVideoPlayerCreate(
    void* asset,
    int64_t start,
    bool loops,
    double rate,
    double volume,
    bool muted,
    int64_t limit
);
extern "C" void brixVideoPlayerRelease(void* player);
extern "C" BRIX_WITHOUT_GC int32_t brixVideoPlayerGetEventDescriptor(void* player);
extern "C" int32_t brixVideoPlayerDrainEvents(int32_t descriptor);

extern "C" BRIX_WITHOUT_GC void brixVideoPlayerPlay(void* player);
extern "C" BRIX_WITHOUT_GC void brixVideoPlayerPause(void* player);
extern "C" BRIX_WITHOUT_GC void brixVideoPlayerSeek(void* player, int64_t time, bool exact);
extern "C" BRIX_WITHOUT_GC void brixVideoPlayerSetRate(void* player, double rate);
extern "C" BRIX_WITHOUT_GC void brixVideoPlayerSetLoops(void* player, bool loops);
extern "C" BRIX_WITHOUT_GC void brixVideoPlayerSetVolume(void* player, double volume);
extern "C" BRIX_WITHOUT_GC void brixVideoPlayerSetMuted(void* player, bool muted);

extern "C" BRIX_WITHOUT_GC int32_t brixVideoPlayerGetStatus(void* player);
extern "C" const char* brixVideoPlayerGetError(void* player);
extern "C" BRIX_WITHOUT_GC int64_t brixVideoPlayerGetPosition(void* player);
extern "C" BRIX_WITHOUT_GC bool brixVideoPlayerIsSeeking(void* player);
extern "C" BRIX_WITHOUT_GC bool brixVideoPlayerIsWaiting(void* player);
extern "C" BRIX_WITHOUT_GC bool brixVideoPlayerHasCurrentFrame(void* player);
extern "C" BRIX_WITHOUT_GC int64_t brixVideoPlayerGetSeekNanos(void* player);

extern "C" BRIX_WITHOUT_GC uint64_t brixVideoPlayerTakeFrame(void* player, int64_t targetNanos);
extern "C" BRIX_WITHOUT_GC int64_t brixVideoPlayerGetNextDue(void* player);
extern "C" BRIX_WITHOUT_GC void* brixVideoPlayerCopyFrame(void* player);
extern "C" BRIX_WITHOUT_GC int64_t brixVideoPlayerGetFrameTime(void* player);
extern "C" BRIX_WITHOUT_GC int64_t brixVideoPlayerGetFrameIndex(void* player);
extern "C" BRIX_WITHOUT_GC void brixVideoPlayerNotePresent(
    void* player,
    uint64_t serial,
    int64_t targetNanos,
    int64_t presentedNanos
);

extern "C" BRIX_WITHOUT_GC void brixVideoFrameRelease(void* frame);
extern "C" BRIX_WITHOUT_GC void* brixVideoFrameGetSurface(void* frame);
extern "C" BRIX_WITHOUT_GC uint32_t brixVideoFrameGetSurfaceId(void* frame);

extern "C" BRIX_WITHOUT_GC uint64_t brixVideoPlayerGetFramesCopied(void* player);
extern "C" BRIX_WITHOUT_GC uint64_t brixVideoPlayerGetFramesShown(void* player);
extern "C" BRIX_WITHOUT_GC uint64_t brixVideoPlayerGetFramesSkipped(void* player);
extern "C" BRIX_WITHOUT_GC int64_t brixVideoPlayerGetPresentLagNanos(void* player);
extern "C" BRIX_WITHOUT_GC int64_t brixVideoPlayerGetSyncOffsetNanos(void* player);

#endif
