#ifndef BX_MEDIA_RENDITION_H
#define BX_MEDIA_RENDITION_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxRenditionPending = -1,
    kBxRenditionSucceeded = 0,
    kBxRenditionUnreadable = 1,
    kBxRenditionUnsupported = 2,
    kBxRenditionDamaged = 3,
    kBxRenditionUnwritable = 4,
    kBxRenditionFailed = 5,
    kBxRenditionInvalid = 6,
    kBxRenditionCancelled = 7,
};

enum {
    kBxRenditionJPEG = 1,
    kBxRenditionHEIC = 2,
};

enum {
    kBxRenditionHEVC = 1,
    kBxRenditionH264 = 2,
};

extern "C" void* brixImageRenditionWrite(
    const char* source,
    const char* destination,
    int32_t maxEdge,
    int32_t format,
    double quality
);
extern "C" void* brixVideoPosterWrite(
    const char* source,
    const char* destination,
    int64_t time,
    int32_t maxEdge,
    int32_t format,
    double quality
);

extern "C" void* brixVideoRenditionCreate(
    const char* source,
    const char* destination,
    int32_t shortEdge,
    int32_t codec,
    int64_t bitRate,
    double keyframeSeconds,
    double maxFrameRate,
    bool keepsHDR
);
extern "C" int32_t brixVideoRenditionStart(void* rendition);
extern "C" int32_t brixVideoRenditionContinue(void* rendition, int32_t descriptor);
extern "C" void brixVideoRenditionCancel(void* rendition);
extern "C" BRIX_WITHOUT_GC double brixVideoRenditionGetProgress(void* rendition);

extern "C" void brixRenditionRelease(void* rendition);
extern "C" BRIX_WITHOUT_GC int32_t brixRenditionGetStatus(void* rendition);
extern "C" const char* brixRenditionGetMessage(void* rendition);
extern "C" BRIX_WITHOUT_GC int32_t brixRenditionGetPixelWidth(void* rendition);
extern "C" BRIX_WITHOUT_GC int32_t brixRenditionGetPixelHeight(void* rendition);
extern "C" BRIX_WITHOUT_GC int64_t brixRenditionGetByteCount(void* rendition);
extern "C" BRIX_WITHOUT_GC int64_t brixRenditionGetDuration(void* rendition);
extern "C" BRIX_WITHOUT_GC bool brixRenditionHasAudio(void* rendition);

#endif
