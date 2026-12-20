#ifndef BX_CAMERA_DEPTH_H
#define BX_CAMERA_DEPTH_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxCameraDepthOff = 0,
    kBxCameraDepthUnsupported = 1,
    kBxCameraDepthStreaming = 2,
    kBxCameraDepthSynchronized = 3,
};

extern "C" void brixCameraSessionConfigureDepth(void* session, bool enabled, bool filtering, bool synchronized);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetDepthState(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionGetDepthSerial(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionGetDepthDropped(void* session);
extern "C" BRIX_WITHOUT_GC void* brixCameraSessionTakeDepth(void* session);

#endif
