#ifndef BX_GRAPHICS3D_H
#define BX_GRAPHICS3D_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum BxG3DCommandKind {
    kBxG3DCmdUploadBuffer = 1,
    kBxG3DCmdSetPipeline = 3,
    kBxG3DCmdSetVertexBuffer = 4,
    kBxG3DCmdSetFragmentBuffer = 5,
    kBxG3DCmdDrawIndexed = 6,
    kBxG3DCmdDraw = 7,
    kBxG3DCmdEndPass = 8,
    kBxG3DCmdBeginShadowPass = 9,
    kBxG3DCmdSetFragmentShadowMap = 10,
    kBxG3DCmdSplit = 11,
    kBxG3DCmdBeginRenderPass = 12,
    kBxG3DCmdSetVertexTexture = 13,
    kBxG3DCmdSetFragmentTexture = 14,
    kBxG3DCmdBeginComputePass = 15,
    kBxG3DCmdSetComputePipeline = 16,
    kBxG3DCmdSetComputeBuffer = 17,
    kBxG3DCmdSetComputeTexture = 18,
    kBxG3DCmdDispatchThreads = 19,
    kBxG3DCmdEndComputePass = 20,
    kBxG3DCmdSetViewport = 21,
    kBxG3DCmdSetScissor = 22,
    kBxG3DCmdDrawIndexedIndirect = 23,
    kBxG3DCmdSetComputeBytes = 24,
    kBxG3DCmdDispatchThreadgroups = 25,
    kBxG3DCmdDispatchThreadgroupsIndirect = 26,
    kBxG3DCmdComputeBarrier = 27,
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
    kBxG3DDepthGreater = 3,
    kBxG3DDepthGreaterEqual = 4,
};

enum BxG3DPixelFormat {
    kBxG3DFormatNone = 0,
    kBxG3DFormatBGRA8Unorm = 1,
    kBxG3DFormatRGBA16Float = 2,
    kBxG3DFormatRG16Float = 3,
    kBxG3DFormatDepth32Float = 4,
    kBxG3DFormatRG11B10Float = 5,
    kBxG3DFormatR8Unorm = 6,
    kBxG3DFormatRGBA8Unorm = 7,
    kBxG3DFormatR16Float = 8,
    kBxG3DFormatR32Float = 9,
    kBxG3DFormatBGR10A2Unorm = 10,
    kBxG3DFormatRGBA32Float = 11,
};

enum BxG3DColorSpace {
    kBxG3DColorSpaceSRGB = 0,
    kBxG3DColorSpaceDisplayP3 = 1,
    kBxG3DColorSpaceLinearSRGB = 2,
    kBxG3DColorSpaceLinearDisplayP3 = 3,
};

enum BxG3DTextureUsage {
    kBxG3DTextureShaderRead = 1,
    kBxG3DTextureShaderWrite = 2,
    kBxG3DTextureRenderTarget = 4,
};

enum BxG3DTextureStorage {
    kBxG3DTexturePrivate = 0,
    kBxG3DTextureShared = 1,
    kBxG3DTextureMemoryless = 2,
};

enum BxG3DLoadAction {
    kBxG3DLoadDontCare = 0,
    kBxG3DLoadLoad = 1,
    kBxG3DLoadClear = 2,
};

enum BxG3DStoreAction {
    kBxG3DStoreDontCare = 0,
    kBxG3DStoreStore = 1,
    kBxG3DStoreMultisampleResolve = 2,
    kBxG3DStoreStoreAndMultisampleResolve = 3,
};

enum BxG3DDepthResolveFilter {
    kBxG3DDepthResolveSample0 = 0,
    kBxG3DDepthResolveMin = 1,
    kBxG3DDepthResolveMax = 2,
};

enum BxG3DAttachmentFlags {
    kBxG3DAttachmentUseTargetColor = 1,
    kBxG3DAttachmentResolveToTargetColor = 2,
};

enum BxG3DTextureBindFlags {
    kBxG3DTextureBindGeneral = 0,
    kBxG3DTextureBindTargetColor = 1,
};

enum BxG3DTimingSection {
    kBxG3DSectionShadow = 0,
    kBxG3DSectionScene = 1,
    kBxG3DSectionAmbientOcclusion = 2,
    kBxG3DSectionAntialiasing = 3,
    kBxG3DSectionDepthOfField = 4,
    kBxG3DSectionBloom = 5,
    kBxG3DSectionDisplay = 6,
    kBxG3DSectionCount = 7,
};

enum BxG3DLimits {
    kBxG3DMaxFramesInFlight = 3,
    kBxG3DMaxColorAttachments = 4,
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
    kBxG3DStatLiveTextures = 18,
    kBxG3DStatLiveComputePipelines = 19,
    kBxG3DStatSupportsCounterSampling = 20,
    kBxG3DStatSupportsDepthResolveMin = 21,
    kBxG3DStatShaderLibraries = 22,
    kBxG3DStatCounterSamplingEnabled = 23,
};

typedef struct BxG3DCompletedFrame {
    uint64_t frameId;
    int64_t gpuNanos;
    int64_t splitGpuNanos;
    uint64_t gpuStartNanos;
    uint64_t gpuEndNanos;
    uint64_t completedHostNanos;
    int64_t sceneGpuNanos;
    int64_t ambientOcclusionGpuNanos;
    int64_t antialiasingGpuNanos;
    int64_t depthOfFieldGpuNanos;
    int64_t bloomGpuNanos;
    int64_t displayGpuNanos;
    uint64_t sectionMask;
} BxG3DCompletedFrame;

typedef struct BxG3DLastTimings {
    int64_t gpuNanos;
    int64_t splitGpuNanos;
    int64_t gpuPacingNanos;
    int64_t sceneGpuNanos;
    int64_t ambientOcclusionGpuNanos;
    int64_t antialiasingGpuNanos;
    int64_t depthOfFieldGpuNanos;
    int64_t bloomGpuNanos;
    int64_t displayGpuNanos;
} BxG3DLastTimings;

typedef struct BxG3DRenderPipelineOptions {
    uint8_t colorAttachmentCount;
    uint8_t colorFormat0;
    uint8_t colorFormat1;
    uint8_t colorFormat2;
    uint8_t colorFormat3;
    uint8_t blendEnabled0;
    uint8_t blendEnabled1;
    uint8_t blendEnabled2;
    uint8_t blendEnabled3;
    uint8_t depthFormat;
    uint8_t sampleCount;
    uint8_t cullMode;
    uint8_t frontWinding;
    uint8_t depthWrite;
    uint8_t depthCompare;
    uint8_t reserved0;
} BxG3DRenderPipelineOptions;

typedef struct BxG3DColorAttachmentDesc {
    uint32_t textureIndex;
    uint32_t textureGen;
    uint32_t resolveIndex;
    uint32_t resolveGen;
    uint32_t mipLevel;
    uint32_t slice;
    uint32_t loadAction;
    uint32_t storeAction;
    uint32_t flags;
    float clearR;
    float clearG;
    float clearB;
    float clearA;
    uint32_t reserved0;
} BxG3DColorAttachmentDesc;

typedef struct BxG3DDepthAttachmentDesc {
    uint32_t textureIndex;
    uint32_t textureGen;
    uint32_t resolveIndex;
    uint32_t resolveGen;
    uint32_t mipLevel;
    uint32_t slice;
    uint32_t loadAction;
    uint32_t storeAction;
    uint32_t resolveFilter;
    float clearDepth;
} BxG3DDepthAttachmentDesc;

typedef struct BxG3DRenderPassDesc {
    uint32_t colorAttachmentCount;
    uint32_t width;
    uint32_t height;
    uint32_t section;
    uint32_t flags;
    uint32_t reserved0;
    BxG3DColorAttachmentDesc color0;
    BxG3DColorAttachmentDesc color1;
    BxG3DColorAttachmentDesc color2;
    BxG3DColorAttachmentDesc color3;
    BxG3DDepthAttachmentDesc depth;
} BxG3DRenderPassDesc;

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
extern "C" void brixG3DDeviceSetCounterSamplingEnabled(void* device, bool enabled);
extern "C" BRIX_WITHOUT_GC bool brixG3DDeviceCounterSamplingEnabled(void* device);

extern "C" uint64_t brixG3DRenderPipelineCreate(
    void* device,
    const char* source,
    const char* vertexFunction,
    const char* fragmentFunction,
    const void* options
);
extern "C" uint64_t brixG3DShadowPipelineCreate(
    void* device,
    const char* source,
    const char* vertexFunction,
    uint8_t cullMode,
    uint8_t frontWinding
);
extern "C" void brixG3DPipelineRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DComputePipelineCreate(
    void* device,
    const char* source,
    const char* computeFunction
);
extern "C" void brixG3DComputePipelineRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DBufferCreate(void* device, uint64_t byteLength);
extern "C" uint64_t brixG3DBufferCreatePrivate(void* device, uint64_t byteLength);
extern "C" uint64_t brixG3DBufferCreateWithData(
    void* device,
    const void* data,
    uint64_t byteLength,
    bool allowNoCopy
);
extern "C" BRIX_WITHOUT_GC bool brixG3DBufferIsNoCopy(void* device, uint32_t index, uint32_t generation);
extern "C" BRIX_WITHOUT_GC bool brixG3DBufferOwnerValid(void* device, uint32_t index, uint32_t generation);
extern "C" bool brixG3DBufferRead(
    void* device,
    uint32_t index,
    uint32_t generation,
    uint64_t offset,
    void* outData,
    uint64_t byteLength
);
extern "C" void brixG3DBufferRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DTextureCreate(
    void* device,
    uint32_t width,
    uint32_t height,
    uint32_t arrayLength,
    uint32_t mipLevels,
    uint8_t pixelFormat,
    uint8_t sampleCount,
    uint8_t usage,
    uint8_t storageMode
);
extern "C" uint64_t brixG3DTextureCreateWithSurface(void* device, void* ioSurface);
extern "C" bool brixG3DTextureUpload(
    void* device,
    uint32_t index,
    uint32_t generation,
    uint32_t mipLevel,
    uint32_t slice,
    const void* data,
    uint64_t bytesPerRow
);
extern "C" BRIX_WITHOUT_GC uint8_t brixG3DTexturePixelFormat(void* device, uint32_t index, uint32_t generation);
extern "C" BRIX_WITHOUT_GC uint8_t brixG3DTextureSampleCount(void* device, uint32_t index, uint32_t generation);
extern "C" void brixG3DTextureRelease(void* device, uint32_t index, uint32_t generation);

extern "C" uint64_t brixG3DTargetCreate(
    void* device,
    uint32_t width,
    uint32_t height,
    uint8_t pixelFormat,
    uint8_t sampleCount,
    uint8_t colorSpace
);
extern "C" uint64_t brixG3DTargetCreateWithSurface(void* device, void* ioSurface, uint8_t sampleCount);
extern "C" BRIX_WITHOUT_GC uint8_t brixG3DTargetSampleCount(void* device, uint32_t index, uint32_t generation);
extern "C" BRIX_WITHOUT_GC uint8_t brixG3DTargetPixelFormat(void* device, uint32_t index, uint32_t generation);
extern "C" BRIX_WITHOUT_GC uint8_t brixG3DTargetColorSpace(void* device, uint32_t index, uint32_t generation);
extern "C" bool brixG3DTargetReadbackRGBA32F(
    void* device,
    uint32_t index,
    uint32_t generation,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height,
    float* outRGBA
);
extern "C" bool brixG3DTextureReadbackRGBA32F(
    void* device,
    uint32_t index,
    uint32_t generation,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height,
    float* outRGBA
);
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
extern "C" uint64_t brixG3DDrainProbeFrames(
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
