#ifndef BX_GRAPHICS3D_H
#define BX_GRAPHICS3D_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum BxG3DCommandKind {
    kBxG3DCmdUploadBuffer = 1,
    kBxG3DCmdBeginPass = 2,
    kBxG3DCmdSetPipeline = 3,
    kBxG3DCmdSetVertexBuffer = 4,
    kBxG3DCmdSetFragmentBuffer = 5,
    kBxG3DCmdDrawIndexed = 6,
    kBxG3DCmdDraw = 7,
    kBxG3DCmdEndPass = 8,
    kBxG3DCmdBeginShadowPass = 9,
    kBxG3DCmdSetFragmentShadowMap = 10,
    kBxG3DCmdSplit = 11,
};

enum BxG3DUploadFlags {
    kBxG3DUploadIfChanged = 1,
};

enum BxG3DCullMode {
    kBxG3DCullNone = 0,
    kBxG3DCullFront = 1,
    kBxG3DCullBack = 2,
};

enum BxG3DWinding {
    kBxG3DWindingCCW = 0,
    kBxG3DWindingCW = 1,
};

enum BxG3DDepthCompare {
    kBxG3DDepthAlways = 0,
    kBxG3DDepthLess = 1,
    kBxG3DDepthLessEqual = 2,
};

enum BxG3DLimits {
    kBxG3DMaxFramesInFlight = 3,
};

enum BxG3DStatField {
    kBxG3DStatFrames = 0,
    kBxG3DStatDrawCalls = 1,
    kBxG3DStatUploadBytes = 2,
    kBxG3DStatNoCopyBuffers = 3,
    kBxG3DStatLiveBuffers = 4,
    kBxG3DStatLivePipelines = 5,
    kBxG3DStatLiveTargets = 6,
    kBxG3DStatLastEncodeNanos = 7,
    kBxG3DStatLastGPUNanos = 8,
    kBxG3DStatLastSplitGPUNanos = 9,
    kBxG3DStatLiveShadowMaps = 10,
    kBxG3DStatLastWaitNanos = 11,
    kBxG3DStatPendingFrames = 12,
    kBxG3DStatCompletedFrames = 13,
    kBxG3DStatLastGPUEndNanos = 14,
    kBxG3DStatLastGPUPacingNanos = 15,
    kBxG3DStatLastCompletedHostNanos = 16,
    kBxG3DStatLastHostPacingNanos = 17,
};

typedef struct BxG3DCompletedFrame {
    uint64_t frameId;
    int64_t gpuNanos;
    int64_t splitGpuNanos;
    uint64_t gpuStartNanos;
    uint64_t gpuEndNanos;
    uint64_t completedHostNanos;
} BxG3DCompletedFrame;

typedef struct BxG3DLastTimings {
    int64_t gpuNanos;
    int64_t splitGpuNanos;
    int64_t gpuPacingNanos;
} BxG3DLastTimings;

typedef struct BxG3DCommand {
    uint32_t kind;
    uint32_t flags;
    uint32_t index0;
    uint32_t gen0;
    uint32_t index1;
    uint32_t gen1;
    uint64_t offset0;
    uint64_t offset1;
    uint64_t count;
    float clear0;
    float clear1;
    float clear2;
    float clear3;
} BxG3DCommand;

extern "C" bool brixG3DDeviceIsAvailable(void);
extern "C" void* brixG3DDeviceCreate(void);
extern "C" void brixG3DDeviceRelease(void* device);
extern "C" const char* brixG3DDeviceLastError(void* device);
extern "C" BRIX_WITHOUT_GC int64_t brixG3DDeviceStat(void* device, int32_t field);
extern "C" BRIX_WITHOUT_GC uint64_t brixG3DPageSize(void);
extern "C" BRIX_WITHOUT_GC bool brixG3DDeviceSupportsSampleCount(void* device, uint8_t sampleCount);

extern "C" uint64_t brixG3DPipelineCreate(
    void* device,
    const char* source,
    const char* vertexFunction,
    const char* fragmentFunction,
    uint8_t cullMode,
    uint8_t frontWinding,
    uint8_t depthWrite,
    uint8_t depthCompare,
    uint8_t blendEnabled,
    uint8_t sampleCount
);
extern "C" uint64_t brixG3DShadowPipelineCreate(
    void* device,
    const char* source,
    const char* vertexFunction,
    uint8_t cullMode,
    uint8_t frontWinding
);
extern "C" void brixG3DPipelineRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DBufferCreate(void* device, uint64_t byteLength);
extern "C" uint64_t brixG3DBufferCreateWithData(
    void* device,
    const void* data,
    uint64_t byteLength,
    bool allowNoCopy
);
extern "C" BRIX_WITHOUT_GC bool brixG3DBufferIsNoCopy(void* device, uint32_t index, uint32_t generation);
extern "C" BRIX_WITHOUT_GC bool brixG3DBufferOwnerValid(void* device, uint32_t index, uint32_t generation);
extern "C" void brixG3DBufferRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DTargetCreateWithSurface(void* device, void* ioSurface, uint8_t sampleCount);
extern "C" BRIX_WITHOUT_GC uint8_t brixG3DTargetSampleCount(void* device, uint32_t index, uint32_t generation);
extern "C" void brixG3DTargetRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DShadowMapCreate(void* device, uint32_t size, uint32_t layers);
extern "C" void brixG3DShadowMapRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DBeginFrame(
    void* device,
    uint32_t slotIndex,
    uint32_t maxFramesInFlight
);
extern "C" BRIX_WITHOUT_GC uint64_t brixG3DCompletedFrame(void* device);
extern "C" void brixG3DWaitIdle(void* device);
extern "C" void brixG3DWaitForFrame(void* device, uint64_t frameId);
extern "C" void brixG3DLastTimings(void* device, void* outTimings);
extern "C" uint64_t brixG3DDrainCompletedFrames(
    void* device,
    void* outFrames,
    uint64_t maxCount
);
extern "C" uint64_t brixG3DExecute(
    void* device,
    const void* commands,
    uint64_t commandCount,
    uint32_t slotIndex,
    bool waitUntilCompleted
);

#endif
