#ifndef BX_AR_H
#define BX_AR_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxARStatusIdle = 0,
    kBxARStatusStarting = 1,
    kBxARStatusRunning = 2,
    kBxARStatusInterrupted = 3,
    kBxARStatusStopped = 4,
    kBxARStatusFailed = 5,
};

enum {
    kBxARTrackingNotAvailable = 0,
    kBxARTrackingLimited = 1,
    kBxARTrackingNormal = 2,
};

enum {
    kBxARTrackingReasonNone = 0,
    kBxARTrackingReasonInitializing = 1,
    kBxARTrackingReasonExcessiveMotion = 2,
    kBxARTrackingReasonInsufficientFeatures = 3,
    kBxARTrackingReasonRelocalizing = 4,
};

enum {
    kBxAREventStatus = 1,
    kBxAREventError = 2,
    kBxAREventTracking = 3,
    kBxAREventMesh = 4,
    kBxAREventInterrupted = 5,
    kBxAREventResumed = 6,
};

enum {
    kBxARErrorUnsupported = 1,
    kBxARErrorAccessDenied = 2,
    kBxARErrorSensor = 3,
    kBxARErrorRuntime = 4,
};

enum {
    kBxARDepthNone = 0,
    kBxARDepthScene = 1,
    kBxARDepthSmoothed = 2,
};

enum {
    kBxARSupportsWorldTracking = 1,
    kBxARSupportsSceneDepth = 2,
    kBxARSupportsSmoothedDepth = 4,
    kBxARSupportsSceneMesh = 8,
    kBxARSupportsMeshClassification = 16,
};

enum {
    kBxARMeshClassNone = 0,
    kBxARMeshClassWall = 1,
    kBxARMeshClassFloor = 2,
    kBxARMeshClassCeiling = 3,
    kBxARMeshClassTable = 4,
    kBxARMeshClassSeat = 5,
    kBxARMeshClassWindow = 6,
    kBxARMeshClassDoor = 7,
};

extern "C" BRIX_WITHOUT_GC bool brixARPrefersSynthetic(void);
extern "C" int32_t brixARGetSupport(bool synthetic);

extern "C" void* brixARSessionCreate(bool synthetic);
extern "C" void brixARSessionRelease(void* session);
extern "C" BRIX_WITHOUT_GC bool brixARSessionIsSynthetic(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetSupport(void* session);
extern "C" void brixARSessionConfigure(void* session, int32_t depth, bool mesh, bool classification);
extern "C" void brixARSessionStart(void* session);
extern "C" void brixARSessionStop(void* session);
extern "C" void brixARSessionReset(void* session);
extern "C" void brixARSessionSetPreviewLayer(void* session, void* layer);

extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetEventDescriptor(void* session);
extern "C" int32_t brixARSessionDrainEvents(int32_t descriptor);
extern "C" BRIX_WITHOUT_GC bool brixARSessionNextEvent(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetEventKind(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetEventCode(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixARSessionGetEventMessage(void* session);

extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetStatus(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetTracking(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetTrackingReason(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixARSessionGetFrameSerial(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixARSessionGetFramesDropped(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetFrameWidth(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetFrameHeight(void* session);

extern "C" BRIX_WITHOUT_GC void* brixARSessionTakeFrame(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixARSessionPeek(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixARSessionGetTakenSerial(void* session);
extern "C" BRIX_WITHOUT_GC int64_t brixARSessionGetTakenTime(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetTakenAngle(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetTakenTracking(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetTakenTrackingReason(void* session);
extern "C" BRIX_WITHOUT_GC double brixARSessionGetTakenPose(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC void* brixARSessionGetTakenCalibration(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixARSessionGetDepthSerial(void* session);
extern "C" BRIX_WITHOUT_GC void* brixARSessionTakeDepth(void* session);

extern "C" BRIX_WITHOUT_GC uint64_t brixARSessionGetMeshSerial(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionCopyMeshes(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixARSessionGetMeshId(void* session, int32_t mesh);
extern "C" BRIX_WITHOUT_GC uint64_t brixARSessionGetMeshVersion(void* session, int32_t mesh);
extern "C" BRIX_WITHOUT_GC double brixARSessionGetMeshTransform(void* session, int32_t mesh, int32_t index);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetMeshVertexCount(void* session, int32_t mesh);
extern "C" BRIX_WITHOUT_GC int32_t brixARSessionGetMeshFaceCount(void* session, int32_t mesh);
extern "C" BRIX_WITHOUT_GC bool brixARSessionHasMeshClassification(void* session, int32_t mesh);
extern "C" BRIX_WITHOUT_GC int64_t brixARSessionCopyMeshVertices(void* session, int32_t mesh, float* values, int64_t count);
extern "C" BRIX_WITHOUT_GC int64_t brixARSessionCopyMeshNormals(void* session, int32_t mesh, float* values, int64_t count);
extern "C" BRIX_WITHOUT_GC int64_t brixARSessionCopyMeshFaces(void* session, int32_t mesh, uint32_t* values, int64_t count);
extern "C" BRIX_WITHOUT_GC int64_t brixARSessionCopyMeshClassification(void* session, int32_t mesh, uint8_t* values, int64_t count);

#endif
