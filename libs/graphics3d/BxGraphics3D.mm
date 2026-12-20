#include "BxGraphics3D/BxGraphics3D.h"
#include "BxCore/BxCore.h"
#include "BxGraphics/BxGraphics.h"

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceRef.h>
#import <Metal/Metal.h>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <time.h>
#include <unistd.h>
#include <vector>

static_assert(sizeof(BxG3DCommand) == 64, "BxG3DCommand must stay 64 bytes");
static_assert(sizeof(BxG3DCompletedFrame) == 48, "BxG3DCompletedFrame must stay 48 bytes");
static_assert(sizeof(BxG3DLastTimings) == 24, "BxG3DLastTimings must stay 24 bytes");

namespace {

inline uint64_t packHandle(uint32_t index, uint32_t generation) {
    return (static_cast<uint64_t>(generation) << 32) | static_cast<uint64_t>(index);
}

inline uint32_t nextGeneration(uint32_t generation) {
    uint32_t next = generation + 1u;
    return next == 0u ? 1u : next;
}

struct BufferSlot {
    id<MTLBuffer> buffer = nil;
    uint64_t byteLength = 0;
    const void* sourceData = nullptr;
    void* arenaOpaque = nullptr;
    size_t arenaIncarnation = 0;
    size_t arenaGeneration = 0;
    uint64_t lastPinnedFrameId = 0;
    uint32_t generation = 1;
    bool live = false;
    bool isNoCopy = false;
};

struct PipelineSlot {
    id<MTLRenderPipelineState> pipeline = nil;
    id<MTLDepthStencilState> depthStencil = nil;
    MTLCullMode cullMode = MTLCullModeBack;
    MTLWinding frontWinding = MTLWindingCounterClockwise;
    uint8_t sampleCount = 1;
    uint32_t generation = 1;
    bool live = false;
};

struct TargetSlot {
    IOSurfaceRef surface = nullptr;
    id<MTLTexture> colorTexture = nil;
    id<MTLTexture> msaaColorTexture = nil;
    id<MTLTexture> depthTexture = nil;
    uint32_t width = 0;
    uint32_t height = 0;
    uint8_t sampleCount = 1;
    uint32_t generation = 1;
    bool live = false;
};

struct ShadowMapSlot {
    id<MTLTexture> texture = nil;
    uint32_t size = 0;
    uint32_t layers = 0;
    uint32_t generation = 1;
    bool live = false;
};

static const size_t kCompletedRingCapacity = 64;

struct BxG3DSyncState {
    std::mutex mutex;
    std::condition_variable cv;
    uint64_t nextFrameId = 1;
    uint64_t lastSubmittedFrameId = 0;
    uint64_t completedFrameId = 0;
    uint32_t pendingCount = 0;
    uint64_t completedCount = 0;
    uint64_t slotPendingFrame[kBxG3DMaxFramesInFlight] = {};
    std::vector<uint64_t> outOfOrderCompleted;
    uint64_t lastGPUEndNanos = 0;
    uint64_t lastCompletedHostNanos = 0;
    int64_t lastGPUNanos = 0;
    int64_t lastSplitGPUNanos = 0;
    int64_t lastGPUPacingNanos = 0;
    bool hadAsyncError = false;
    std::string asyncError;
    BxG3DCompletedFrame completedRing[kCompletedRingCapacity] = {};
    size_t ringRead = 0;
    size_t ringWrite = 0;
    size_t ringCount = 0;
    std::atomic<uint64_t> completedFrameAtomic;
    std::atomic<int64_t> pendingAtomic;
    std::atomic<int64_t> completedCountAtomic;
    std::atomic<int64_t> lastGPUNanosAtomic;
    std::atomic<int64_t> lastSplitGPUNanosAtomic;
    std::atomic<int64_t> lastGPUEndAtomic;
    std::atomic<int64_t> lastGPUPacingAtomic;
    std::atomic<int64_t> lastCompletedHostAtomic;
    std::atomic<int64_t> lastHostPacingAtomic;

    BxG3DSyncState()
        : completedFrameAtomic(0),
          pendingAtomic(0),
          completedCountAtomic(0),
          lastGPUNanosAtomic(0),
          lastSplitGPUNanosAtomic(0),
          lastGPUEndAtomic(0),
          lastGPUPacingAtomic(0),
          lastCompletedHostAtomic(0),
          lastHostPacingAtomic(0) {}
};

struct FrameCompletion {
    std::shared_ptr<BxG3DSyncState> sync;
    uint64_t frameId = 0;
    uint32_t slotIndex = 0;
    std::atomic<int32_t> remaining;
    std::mutex dataMutex;
    double splitStart = 0.0;
    double splitEnd = 0.0;
    bool hasSplit = false;
    double mainStart = 0.0;
    double mainEnd = 0.0;
    bool hadError = false;
    std::string errorMessage;
    std::vector<std::pair<void*, size_t>> pinnedArenas;

    FrameCompletion() : remaining(1) {}
};

static void unpinFrameArenas(std::vector<std::pair<void*, size_t>>& arenas) {
    for (const auto& entry : arenas) {
        brixArenaUnpin(entry.first, entry.second);
    }
    arenas.clear();
}

struct BxG3DDevice {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLEvent> frameEvent = nil;
    uint64_t lastMainEventValue = 0;
    bool useSharedQueue = false;
    std::shared_ptr<BxG3DSyncState> sync;
    std::vector<std::pair<std::string, id<MTLLibrary>>> shaderLibraries;
    std::vector<BufferSlot> buffers;
    std::vector<uint32_t> freeBuffers;
    std::vector<PipelineSlot> pipelines;
    std::vector<uint32_t> freePipelines;
    std::vector<TargetSlot> targets;
    std::vector<uint32_t> freeTargets;
    std::vector<ShadowMapSlot> shadowMaps;
    std::vector<uint32_t> freeShadowMaps;
    std::string lastError;
    int64_t statFrames = 0;
    int64_t statDrawCalls = 0;
    int64_t statUploadBytes = 0;
    int64_t statNoCopyBuffers = 0;
    int64_t statLiveBuffers = 0;
    int64_t statLivePipelines = 0;
    int64_t statLiveTargets = 0;
    int64_t statLastEncodeNanos = 0;
    int64_t statLastWaitNanos = 0;
    int64_t statLiveShadowMaps = 0;

    BxG3DDevice() : sync(std::make_shared<BxG3DSyncState>()) {
        buffers.emplace_back();
        pipelines.emplace_back();
        targets.emplace_back();
        shadowMaps.emplace_back();
    }
};

static id<MTLDevice> resolveMetalDevice(bool* outShared) {
    void* shared = brixGraphicsMetalDevice();
    if (shared) {
        if (outShared) {
            *outShared = true;
        }
        return (__bridge id<MTLDevice>)shared;
    }
    if (outShared) {
        *outShared = false;
    }
    return MTLCreateSystemDefaultDevice();
}

static id<MTLCommandBuffer> nextCommandBuffer(BxG3DDevice* dev) {
    if (!dev) {
        return nil;
    }
    if (dev->useSharedQueue) {
        void* shared = brixGraphicsMetalCommandBuffer();
        if (shared) {
            return (__bridge id<MTLCommandBuffer>)shared;
        }
    }
    return dev->queue ? [dev->queue commandBuffer] : nil;
}

static void recordCompletedFrameLocked(
    BxG3DSyncState& sync,
    uint64_t frameId,
    uint32_t slotIndex,
    double totalStart,
    double mainEnd,
    double splitStart,
    double splitEnd,
    bool hasSplit,
    bool hadError,
    const std::string& errorMessage
) {
    if (slotIndex < kBxG3DMaxFramesInFlight && sync.slotPendingFrame[slotIndex] == frameId) {
        sync.slotPendingFrame[slotIndex] = 0;
    }
    if (sync.pendingCount > 0) {
        sync.pendingCount -= 1;
    }
    sync.pendingAtomic.store(static_cast<int64_t>(sync.pendingCount), std::memory_order_release);

    if (frameId == sync.completedFrameId + 1) {
        sync.completedFrameId = frameId;
        bool advanced = true;
        while (advanced && !sync.outOfOrderCompleted.empty()) {
            advanced = false;
            const uint64_t wanted = sync.completedFrameId + 1;
            for (size_t i = 0; i < sync.outOfOrderCompleted.size(); ++i) {
                if (sync.outOfOrderCompleted[i] == wanted) {
                    sync.completedFrameId = wanted;
                    sync.outOfOrderCompleted[i] = sync.outOfOrderCompleted.back();
                    sync.outOfOrderCompleted.pop_back();
                    advanced = true;
                    break;
                }
            }
        }
    } else if (frameId > sync.completedFrameId + 1) {
        sync.outOfOrderCompleted.push_back(frameId);
    }
    sync.completedFrameAtomic.store(sync.completedFrameId, std::memory_order_release);
    sync.completedCount += 1;
    sync.completedCountAtomic.store(static_cast<int64_t>(sync.completedCount), std::memory_order_release);

    if (hadError) {
        sync.hadAsyncError = true;
        sync.asyncError = errorMessage;
    }

    const uint64_t hostNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const uint64_t gpuStartNanos = totalStart > 0.0 ? static_cast<uint64_t>(totalStart * 1e9) : 0;
    const uint64_t gpuEndNanos = mainEnd > 0.0 ? static_cast<uint64_t>(mainEnd * 1e9) : 0;
    int64_t gpuNanos = (mainEnd > totalStart && totalStart > 0.0)
        ? static_cast<int64_t>((mainEnd - totalStart) * 1e9)
        : 0;
    int64_t splitNanos = (hasSplit && splitEnd > splitStart && splitStart > 0.0)
        ? static_cast<int64_t>((splitEnd - splitStart) * 1e9)
        : 0;
    if (gpuNanos > 0 && splitNanos > gpuNanos) {
        splitNanos = gpuNanos;
    }

    if (gpuEndNanos > 0) {
        if (sync.lastGPUEndNanos > 0 && gpuEndNanos > sync.lastGPUEndNanos) {
            sync.lastGPUPacingNanos = static_cast<int64_t>(gpuEndNanos - sync.lastGPUEndNanos);
            sync.lastGPUPacingAtomic.store(sync.lastGPUPacingNanos, std::memory_order_release);
        }
        if (gpuEndNanos > sync.lastGPUEndNanos) {
            sync.lastGPUEndNanos = gpuEndNanos;
            sync.lastGPUEndAtomic.store(static_cast<int64_t>(gpuEndNanos), std::memory_order_release);
        }
    }
    if (sync.lastCompletedHostNanos > 0 && hostNanos > sync.lastCompletedHostNanos) {
        sync.lastHostPacingAtomic.store(
            static_cast<int64_t>(hostNanos - sync.lastCompletedHostNanos),
            std::memory_order_release
        );
    }
    sync.lastCompletedHostNanos = hostNanos;
    sync.lastCompletedHostAtomic.store(static_cast<int64_t>(hostNanos), std::memory_order_release);
    sync.lastGPUNanos = gpuNanos;
    sync.lastSplitGPUNanos = splitNanos;
    sync.lastGPUNanosAtomic.store(gpuNanos, std::memory_order_release);
    sync.lastSplitGPUNanosAtomic.store(splitNanos, std::memory_order_release);

    BxG3DCompletedFrame entry;
    entry.frameId = frameId;
    entry.gpuNanos = gpuNanos;
    entry.splitGpuNanos = splitNanos;
    entry.gpuStartNanos = gpuStartNanos;
    entry.gpuEndNanos = gpuEndNanos;
    entry.completedHostNanos = hostNanos;
    if (sync.ringCount == kCompletedRingCapacity) {
        sync.ringRead = (sync.ringRead + 1) % kCompletedRingCapacity;
        sync.ringCount -= 1;
    }
    sync.completedRing[sync.ringWrite] = entry;
    sync.ringWrite = (sync.ringWrite + 1) % kCompletedRingCapacity;
    sync.ringCount += 1;

    sync.cv.notify_all();
}

static void finishAsyncFrame(const std::shared_ptr<FrameCompletion>& fc) {
    if (!fc || !fc->sync) {
        return;
    }
    double splitStart = 0.0;
    double splitEnd = 0.0;
    bool hasSplit = false;
    double mainStart = 0.0;
    double mainEnd = 0.0;
    bool hadError = false;
    std::string errorMessage;
    std::vector<std::pair<void*, size_t>> arenasToUnpin;
    {
        std::lock_guard<std::mutex> lock(fc->dataMutex);
        splitStart = fc->splitStart;
        splitEnd = fc->splitEnd;
        hasSplit = fc->hasSplit;
        mainStart = fc->mainStart;
        mainEnd = fc->mainEnd;
        hadError = fc->hadError;
        errorMessage = fc->errorMessage;
        arenasToUnpin.swap(fc->pinnedArenas);
    }
    unpinFrameArenas(arenasToUnpin);
    double totalStart = mainStart;
    double totalEnd = mainEnd;
    if (hasSplit && splitStart > 0.0) {
        if (totalStart <= 0.0 || splitStart < totalStart) {
            totalStart = splitStart;
        }
        if (totalEnd <= 0.0) {
            totalEnd = splitEnd;
        }
    }
    std::lock_guard<std::mutex> syncLock(fc->sync->mutex);
    recordCompletedFrameLocked(
        *fc->sync,
        fc->frameId,
        fc->slotIndex,
        totalStart,
        totalEnd,
        splitStart,
        splitEnd,
        hasSplit,
        hadError,
        errorMessage
    );
}

static void pullAsyncErrorLocked(BxG3DDevice* dev) {
    if (dev->sync->hadAsyncError) {
        dev->lastError = dev->sync->asyncError;
        dev->sync->hadAsyncError = false;
        dev->sync->asyncError.clear();
    }
}

static BufferSlot* lookupBuffer(BxG3DDevice* dev, uint32_t index, uint32_t generation) {
    if (!dev || index == 0 || index >= dev->buffers.size()) {
        return nullptr;
    }
    BufferSlot& slot = dev->buffers[index];
    if (!slot.live || slot.generation != generation || slot.buffer == nil) {
        return nullptr;
    }
    return &slot;
}

static PipelineSlot* lookupPipeline(BxG3DDevice* dev, uint32_t index, uint32_t generation) {
    if (!dev || index == 0 || index >= dev->pipelines.size()) {
        return nullptr;
    }
    PipelineSlot& slot = dev->pipelines[index];
    if (!slot.live || slot.generation != generation || slot.pipeline == nil) {
        return nullptr;
    }
    return &slot;
}

static TargetSlot* lookupTarget(BxG3DDevice* dev, uint32_t index, uint32_t generation) {
    if (!dev || index == 0 || index >= dev->targets.size()) {
        return nullptr;
    }
    TargetSlot& slot = dev->targets[index];
    if (!slot.live || slot.generation != generation || slot.colorTexture == nil) {
        return nullptr;
    }
    return &slot;
}

static ShadowMapSlot* lookupShadowMap(BxG3DDevice* dev, uint32_t index, uint32_t generation) {
    if (!dev || index == 0 || index >= dev->shadowMaps.size()) {
        return nullptr;
    }
    ShadowMapSlot& slot = dev->shadowMaps[index];
    if (!slot.live || slot.generation != generation || slot.texture == nil) {
        return nullptr;
    }
    return &slot;
}

static MTLCullMode mapCullMode(uint8_t mode) {
    switch (mode) {
        case kBxG3DCullFront:
            return MTLCullModeFront;
        case kBxG3DCullBack:
            return MTLCullModeBack;
        default:
            return MTLCullModeNone;
    }
}

static MTLWinding mapWinding(uint8_t winding) {
    return winding == kBxG3DWindingCW ? MTLWindingClockwise : MTLWindingCounterClockwise;
}

static MTLCompareFunction mapDepthCompare(uint8_t compare) {
    switch (compare) {
        case kBxG3DDepthLess:
            return MTLCompareFunctionLess;
        case kBxG3DDepthLessEqual:
            return MTLCompareFunctionLessEqual;
        default:
            return MTLCompareFunctionAlways;
    }
}

static id<MTLLibrary> libraryForSource(BxG3DDevice* dev, const char* source) {
    for (const auto& entry : dev->shaderLibraries) {
        if (entry.first == source) {
            return entry.second;
        }
    }
    NSString* metalSource = [NSString stringWithUTF8String:source];
    if (!metalSource) {
        dev->lastError = "Invalid UTF-8 shader source";
        return nil;
    }
    NSError* error = nil;
    id<MTLLibrary> library = [dev->device newLibraryWithSource:metalSource options:nil error:&error];
    if (!library) {
        dev->lastError = error ? std::string(error.localizedDescription.UTF8String) : "Metal shader compilation failed";
        return nil;
    }
    dev->shaderLibraries.emplace_back(source, library);
    return library;
}

static uint64_t storePipeline(
    BxG3DDevice* dev,
    id<MTLRenderPipelineState> pipeline,
    id<MTLDepthStencilState> depthStencil,
    uint8_t cullMode,
    uint8_t frontWinding,
    uint8_t sampleCount
) {
    uint32_t index = 0;
    if (!dev->freePipelines.empty()) {
        index = dev->freePipelines.back();
        dev->freePipelines.pop_back();
    } else {
        index = static_cast<uint32_t>(dev->pipelines.size());
        dev->pipelines.emplace_back();
    }
    PipelineSlot& slot = dev->pipelines[index];
    slot.pipeline = pipeline;
    slot.depthStencil = depthStencil;
    slot.cullMode = mapCullMode(cullMode);
    slot.frontWinding = mapWinding(frontWinding);
    slot.sampleCount = sampleCount;
    slot.live = true;
    dev->statLivePipelines += 1;
    dev->lastError.clear();
    return packHandle(index, slot.generation);
}

static uint8_t resolveSampleCount(id<MTLDevice> device, uint8_t requested) {
    if (!device || requested <= 1) {
        return 1;
    }
    if (requested >= 4 && [device supportsTextureSampleCount:4]) {
        return 4;
    }
    if (requested >= 2 && [device supportsTextureSampleCount:2]) {
        return 2;
    }
    return 1;
}

static MTLStorageMode transientAttachmentStorageMode(id<MTLDevice> device) {
    if (device && [device supportsFamily:MTLGPUFamilyApple1]) {
        return MTLStorageModeMemoryless;
    }
    return MTLStorageModePrivate;
}

}

extern "C" bool brixG3DDeviceIsAvailable(void) {
    @autoreleasepool {
        return resolveMetalDevice(nullptr) != nil;
    }
}

extern "C" void* brixG3DDeviceCreate(void) {
    @autoreleasepool {
        bool useShared = false;
        id<MTLDevice> mtlDevice = resolveMetalDevice(&useShared);
        if (!mtlDevice) {
            return nullptr;
        }
        id<MTLCommandQueue> queue = useShared ? nil : [mtlDevice newCommandQueue];
        if (!useShared && !queue) {
            return nullptr;
        }
        BxG3DDevice* dev = new BxG3DDevice();
        dev->device = mtlDevice;
        dev->queue = queue;
        dev->frameEvent = [mtlDevice newEvent];
        dev->useSharedQueue = useShared;
        return dev;
    }
}

extern "C" void brixG3DDeviceRelease(void* pointer) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev) {
        return;
    }
    brixG3DWaitIdle(pointer);
    @autoreleasepool {
        for (TargetSlot& slot : dev->targets) {
            if (slot.surface) {
                CFRelease(slot.surface);
                slot.surface = nullptr;
            }
            slot.colorTexture = nil;
            slot.msaaColorTexture = nil;
            slot.depthTexture = nil;
            slot.sampleCount = 1;
            slot.live = false;
        }
        for (BufferSlot& slot : dev->buffers) {
            slot.buffer = nil;
            slot.live = false;
        }
        for (ShadowMapSlot& slot : dev->shadowMaps) {
            slot.texture = nil;
            slot.live = false;
        }
        for (PipelineSlot& slot : dev->pipelines) {
            slot.pipeline = nil;
            slot.depthStencil = nil;
            slot.live = false;
        }
        dev->shaderLibraries.clear();
        dev->frameEvent = nil;
        dev->queue = nil;
        dev->device = nil;
        delete dev;
    }
}

extern "C" const char* brixG3DDeviceLastError(void* pointer) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev) {
        return "";
    }
    if (dev->sync) {
        std::lock_guard<std::mutex> lock(dev->sync->mutex);
        pullAsyncErrorLocked(dev);
    }
    return dev->lastError.c_str();
}

extern "C" int64_t brixG3DDeviceStat(void* pointer, int32_t field) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev) {
        return 0;
    }
    switch (field) {
        case kBxG3DStatFrames:
            return dev->statFrames;
        case kBxG3DStatDrawCalls:
            return dev->statDrawCalls;
        case kBxG3DStatUploadBytes:
            return dev->statUploadBytes;
        case kBxG3DStatNoCopyBuffers:
            return dev->statNoCopyBuffers;
        case kBxG3DStatLiveBuffers:
            return dev->statLiveBuffers;
        case kBxG3DStatLivePipelines:
            return dev->statLivePipelines;
        case kBxG3DStatLiveTargets:
            return dev->statLiveTargets;
        case kBxG3DStatLastEncodeNanos:
            return dev->statLastEncodeNanos;
        case kBxG3DStatLastGPUNanos:
            return dev->sync ? dev->sync->lastGPUNanosAtomic.load(std::memory_order_acquire) : 0;
        case kBxG3DStatLastSplitGPUNanos:
            return dev->sync ? dev->sync->lastSplitGPUNanosAtomic.load(std::memory_order_acquire) : 0;
        case kBxG3DStatLiveShadowMaps:
            return dev->statLiveShadowMaps;
        case kBxG3DStatLastWaitNanos:
            return dev->statLastWaitNanos;
        case kBxG3DStatPendingFrames:
            return dev->sync ? dev->sync->pendingAtomic.load(std::memory_order_acquire) : 0;
        case kBxG3DStatCompletedFrames:
            return dev->sync ? dev->sync->completedCountAtomic.load(std::memory_order_acquire) : 0;
        case kBxG3DStatLastGPUEndNanos:
            return dev->sync ? dev->sync->lastGPUEndAtomic.load(std::memory_order_acquire) : 0;
        case kBxG3DStatLastGPUPacingNanos:
            return dev->sync ? dev->sync->lastGPUPacingAtomic.load(std::memory_order_acquire) : 0;
        case kBxG3DStatLastCompletedHostNanos:
            return dev->sync ? dev->sync->lastCompletedHostAtomic.load(std::memory_order_acquire) : 0;
        case kBxG3DStatLastHostPacingNanos:
            return dev->sync ? dev->sync->lastHostPacingAtomic.load(std::memory_order_acquire) : 0;
        default:
            return 0;
    }
}

extern "C" uint64_t brixG3DPageSize(void) {
    const long pageSize = getpagesize();
    return pageSize > 0 ? static_cast<uint64_t>(pageSize) : 16384ull;
}

extern "C" bool brixG3DDeviceSupportsSampleCount(void* pointer, uint8_t sampleCount) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device) {
        return false;
    }
    if (sampleCount <= 1) {
        return true;
    }
    return [dev->device supportsTextureSampleCount:static_cast<NSUInteger>(sampleCount)];
}

extern "C" uint64_t brixG3DPipelineCreate(
    void* pointer,
    const char* source,
    const char* vertexFunction,
    const char* fragmentFunction,
    uint8_t cullMode,
    uint8_t frontWinding,
    uint8_t depthWrite,
    uint8_t depthCompare,
    uint8_t blendEnabled,
    uint8_t sampleCount
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || !source || !vertexFunction || !fragmentFunction) {
        return 0;
    }
    @autoreleasepool {
        NSError* error = nil;
        id<MTLLibrary> library = libraryForSource(dev, source);
        if (!library) {
            return 0;
        }
        id<MTLFunction> vertFn = [library newFunctionWithName:[NSString stringWithUTF8String:vertexFunction]];
        id<MTLFunction> fragFn = [library newFunctionWithName:[NSString stringWithUTF8String:fragmentFunction]];
        if (!vertFn || !fragFn) {
            dev->lastError = "Missing vertex or fragment shader function";
            return 0;
        }

        const uint8_t resolvedSamples = resolveSampleCount(dev->device, sampleCount);

        MTLRenderPipelineDescriptor* desc = [[MTLRenderPipelineDescriptor alloc] init];
        desc.vertexFunction = vertFn;
        desc.fragmentFunction = fragFn;
        desc.rasterSampleCount = static_cast<NSUInteger>(resolvedSamples);
        desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        desc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        if (blendEnabled) {
            desc.colorAttachments[0].blendingEnabled = YES;
            desc.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
            desc.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
            desc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
            desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
            desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        }

        id<MTLRenderPipelineState> pipeline = [dev->device newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!pipeline) {
            dev->lastError = error ? std::string(error.localizedDescription.UTF8String) : "Metal pipeline creation failed";
            return 0;
        }

        MTLDepthStencilDescriptor* depthDesc = [[MTLDepthStencilDescriptor alloc] init];
        depthDesc.depthWriteEnabled = depthWrite != 0;
        depthDesc.depthCompareFunction = mapDepthCompare(depthCompare);
        id<MTLDepthStencilState> depthStencil = [dev->device newDepthStencilStateWithDescriptor:depthDesc];
        if (!depthStencil) {
            dev->lastError = "Metal depth stencil state creation failed";
            return 0;
        }

        return storePipeline(dev, pipeline, depthStencil, cullMode, frontWinding, resolvedSamples);
    }
}

extern "C" uint64_t brixG3DShadowPipelineCreate(
    void* pointer,
    const char* source,
    const char* vertexFunction,
    uint8_t cullMode,
    uint8_t frontWinding
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || !source || !vertexFunction) {
        return 0;
    }
    @autoreleasepool {
        NSError* error = nil;
        id<MTLLibrary> library = libraryForSource(dev, source);
        if (!library) {
            return 0;
        }
        id<MTLFunction> vertFn = [library newFunctionWithName:[NSString stringWithUTF8String:vertexFunction]];
        if (!vertFn) {
            dev->lastError = "Missing shadow vertex shader function";
            return 0;
        }
        MTLRenderPipelineDescriptor* desc = [[MTLRenderPipelineDescriptor alloc] init];
        desc.vertexFunction = vertFn;
        desc.fragmentFunction = nil;
        desc.rasterSampleCount = 1;
        desc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        id<MTLRenderPipelineState> pipeline = [dev->device newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!pipeline) {
            dev->lastError = error ? std::string(error.localizedDescription.UTF8String) : "Metal shadow pipeline creation failed";
            return 0;
        }
        MTLDepthStencilDescriptor* depthDesc = [[MTLDepthStencilDescriptor alloc] init];
        depthDesc.depthWriteEnabled = YES;
        depthDesc.depthCompareFunction = MTLCompareFunctionLess;
        id<MTLDepthStencilState> depthStencil = [dev->device newDepthStencilStateWithDescriptor:depthDesc];
        if (!depthStencil) {
            dev->lastError = "Metal depth stencil state creation failed";
            return 0;
        }
        return storePipeline(dev, pipeline, depthStencil, cullMode, frontWinding, 1);
    }
}

extern "C" void brixG3DPipelineRelease(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    PipelineSlot* slot = lookupPipeline(dev, index, generation);
    if (!slot) {
        return;
    }
    @autoreleasepool {
        slot->pipeline = nil;
        slot->depthStencil = nil;
        slot->live = false;
        slot->generation = nextGeneration(slot->generation);
        dev->freePipelines.push_back(index);
        dev->statLivePipelines -= 1;
    }
}

extern "C" uint64_t brixG3DBufferCreate(void* pointer, uint64_t byteLength) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device) {
        return 0;
    }
    @autoreleasepool {
        uint64_t allocLength = std::max<uint64_t>(byteLength, 16);
        id<MTLBuffer> buffer = [dev->device newBufferWithLength:static_cast<NSUInteger>(allocLength)
                                                        options:MTLResourceStorageModeShared];
        if (!buffer) {
            dev->lastError = "Metal buffer allocation failed";
            return 0;
        }
        uint32_t index = 0;
        if (!dev->freeBuffers.empty()) {
            index = dev->freeBuffers.back();
            dev->freeBuffers.pop_back();
        } else {
            index = static_cast<uint32_t>(dev->buffers.size());
            dev->buffers.emplace_back();
        }
        BufferSlot& slot = dev->buffers[index];
        slot.buffer = buffer;
        slot.byteLength = allocLength;
        slot.arenaOpaque = nullptr;
        slot.arenaIncarnation = 0;
        slot.isNoCopy = false;
        slot.live = true;
        dev->statLiveBuffers += 1;
        return packHandle(index, slot.generation);
    }
}

extern "C" uint64_t brixG3DBufferCreateWithData(
    void* pointer,
    const void* data,
    uint64_t byteLength,
    bool allowNoCopy
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device) {
        return 0;
    }
    if (!data || byteLength == 0) {
        return brixG3DBufferCreate(pointer, byteLength);
    }
    @autoreleasepool {
        id<MTLBuffer> buffer = nil;
        bool isNoCopy = false;
        uint64_t allocLength = byteLength;
        const size_t pageSize = static_cast<size_t>(getpagesize());
        if (allowNoCopy && pageSize > 0 && byteLength >= pageSize &&
            (reinterpret_cast<uintptr_t>(data) % pageSize) == 0) {
            const size_t alignedLength = ((static_cast<size_t>(byteLength) + pageSize - 1) / pageSize) * pageSize;
            buffer = [dev->device newBufferWithBytesNoCopy:const_cast<void*>(data)
                                                   length:static_cast<NSUInteger>(alignedLength)
                                                  options:MTLResourceStorageModeShared
                                              deallocator:nil];
            if (buffer) {
                isNoCopy = true;
                allocLength = alignedLength;
            }
        }
        if (!buffer) {
            buffer = [dev->device newBufferWithBytes:data
                                              length:static_cast<NSUInteger>(byteLength)
                                             options:MTLResourceStorageModeShared];
            if (!buffer) {
                dev->lastError = "Metal buffer upload failed";
                return 0;
            }
            dev->statUploadBytes += static_cast<int64_t>(byteLength);
        } else {
            dev->statNoCopyBuffers += 1;
        }
        uint32_t index = 0;
        if (!dev->freeBuffers.empty()) {
            index = dev->freeBuffers.back();
            dev->freeBuffers.pop_back();
        } else {
            index = static_cast<uint32_t>(dev->buffers.size());
            dev->buffers.emplace_back();
        }
        void* arenaOpaque = nullptr;
        size_t arenaIncarnation = 0;
        size_t arenaGeneration = 0;
        if (isNoCopy) {
            arenaOpaque = brixArenaFindOwner(data, &arenaIncarnation, &arenaGeneration);
        }
        BufferSlot& slot = dev->buffers[index];
        slot.buffer = buffer;
        slot.byteLength = allocLength;
        slot.sourceData = isNoCopy ? data : nullptr;
        slot.arenaOpaque = arenaOpaque;
        slot.arenaIncarnation = arenaIncarnation;
        slot.arenaGeneration = arenaGeneration;
        slot.lastPinnedFrameId = 0;
        slot.isNoCopy = isNoCopy;
        slot.live = true;
        dev->statLiveBuffers += 1;
        return packHandle(index, slot.generation);
    }
}

extern "C" bool brixG3DBufferIsNoCopy(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    BufferSlot* slot = lookupBuffer(dev, index, generation);
    return slot ? slot->isNoCopy : false;
}

extern "C" bool brixG3DBufferOwnerValid(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    BufferSlot* slot = lookupBuffer(dev, index, generation);
    if (!slot) {
        return false;
    }
    if (!slot->isNoCopy) {
        return true;
    }
    if (slot->arenaOpaque) {
        return brixArenaGeneration(slot->arenaOpaque, slot->arenaIncarnation) == slot->arenaGeneration &&
            brixArenaOwns(slot->arenaOpaque, slot->arenaIncarnation, slot->sourceData);
    }
    size_t inc = 0;
    size_t gen = 0;
    return brixArenaFindOwner(slot->sourceData, &inc, &gen) == nullptr;
}

extern "C" void brixG3DBufferRelease(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    BufferSlot* slot = lookupBuffer(dev, index, generation);
    if (!slot) {
        return;
    }
    @autoreleasepool {
        if (slot->isNoCopy) {
            dev->statNoCopyBuffers -= 1;
        }
        slot->buffer = nil;
        slot->byteLength = 0;
        slot->sourceData = nullptr;
        slot->arenaOpaque = nullptr;
        slot->arenaIncarnation = 0;
        slot->arenaGeneration = 0;
        slot->lastPinnedFrameId = 0;
        slot->isNoCopy = false;
        slot->live = false;
        slot->generation = nextGeneration(slot->generation);
        dev->freeBuffers.push_back(index);
        dev->statLiveBuffers -= 1;
    }
}

extern "C" uint64_t brixG3DTargetCreateWithSurface(void* pointer, void* ioSurface, uint8_t sampleCount) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(ioSurface);
    if (!dev || !dev->device || !surface) {
        return 0;
    }
    @autoreleasepool {
        if (IOSurfaceGetPixelFormat(surface) != 'BGRA') {
            dev->lastError = "Target IOSurface must use BGRA pixel format";
            return 0;
        }
        const NSUInteger width = IOSurfaceGetWidth(surface);
        const NSUInteger height = IOSurfaceGetHeight(surface);
        if (width == 0 || height == 0) {
            dev->lastError = "Target IOSurface has zero extent";
            return 0;
        }
        const uint8_t resolvedSamples = resolveSampleCount(dev->device, sampleCount);
        MTLTextureDescriptor* colorDesc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                         width:width
                                        height:height
                                     mipmapped:NO];
        colorDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        colorDesc.storageMode = MTLStorageModeShared;
        id<MTLTexture> colorTexture = [dev->device newTextureWithDescriptor:colorDesc iosurface:surface plane:0];
        if (!colorTexture) {
            dev->lastError = "Unable to wrap IOSurface as Metal color texture";
            return 0;
        }

        id<MTLTexture> msaaColorTexture = nil;
        if (resolvedSamples > 1) {
            MTLTextureDescriptor* msaaDesc = [[MTLTextureDescriptor alloc] init];
            msaaDesc.textureType = MTLTextureType2DMultisample;
            msaaDesc.pixelFormat = MTLPixelFormatBGRA8Unorm;
            msaaDesc.width = width;
            msaaDesc.height = height;
            msaaDesc.sampleCount = static_cast<NSUInteger>(resolvedSamples);
            msaaDesc.usage = MTLTextureUsageRenderTarget;
            msaaDesc.storageMode = transientAttachmentStorageMode(dev->device);
            msaaColorTexture = [dev->device newTextureWithDescriptor:msaaDesc];
            if (!msaaColorTexture) {
                dev->lastError = "Unable to allocate Metal MSAA color texture";
                return 0;
            }
        }

        MTLTextureDescriptor* depthDesc = [[MTLTextureDescriptor alloc] init];
        depthDesc.textureType = resolvedSamples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
        depthDesc.pixelFormat = MTLPixelFormatDepth32Float;
        depthDesc.width = width;
        depthDesc.height = height;
        depthDesc.sampleCount = static_cast<NSUInteger>(resolvedSamples);
        depthDesc.usage = MTLTextureUsageRenderTarget;
        depthDesc.storageMode = resolvedSamples > 1 ? transientAttachmentStorageMode(dev->device) : MTLStorageModePrivate;
        id<MTLTexture> depthTexture = [dev->device newTextureWithDescriptor:depthDesc];
        if (!depthTexture) {
            dev->lastError = "Unable to allocate Metal depth texture";
            return 0;
        }
        uint32_t index = 0;
        if (!dev->freeTargets.empty()) {
            index = dev->freeTargets.back();
            dev->freeTargets.pop_back();
        } else {
            index = static_cast<uint32_t>(dev->targets.size());
            dev->targets.emplace_back();
        }
        TargetSlot& slot = dev->targets[index];
        CFRetain(surface);
        slot.surface = surface;
        slot.colorTexture = colorTexture;
        slot.msaaColorTexture = msaaColorTexture;
        slot.depthTexture = depthTexture;
        slot.width = static_cast<uint32_t>(width);
        slot.height = static_cast<uint32_t>(height);
        slot.sampleCount = resolvedSamples;
        slot.live = true;
        dev->statLiveTargets += 1;
        return packHandle(index, slot.generation);
    }
}

extern "C" uint8_t brixG3DTargetSampleCount(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TargetSlot* slot = lookupTarget(dev, index, generation);
    return slot ? slot->sampleCount : 0;
}

extern "C" void brixG3DTargetRelease(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TargetSlot* slot = lookupTarget(dev, index, generation);
    if (!slot) {
        return;
    }
    @autoreleasepool {
        if (slot->surface) {
            CFRelease(slot->surface);
            slot->surface = nullptr;
        }
        slot->colorTexture = nil;
        slot->msaaColorTexture = nil;
        slot->depthTexture = nil;
        slot->width = 0;
        slot->height = 0;
        slot->sampleCount = 1;
        slot->live = false;
        slot->generation = nextGeneration(slot->generation);
        dev->freeTargets.push_back(index);
        dev->statLiveTargets -= 1;
    }
}

extern "C" uint64_t brixG3DShadowMapCreate(void* pointer, uint32_t size, uint32_t layers) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || size == 0 || layers == 0) {
        return 0;
    }
    @autoreleasepool {
        MTLTextureDescriptor* desc = [[MTLTextureDescriptor alloc] init];
        desc.textureType = MTLTextureType2DArray;
        desc.pixelFormat = MTLPixelFormatDepth32Float;
        desc.width = size;
        desc.height = size;
        desc.arrayLength = layers;
        desc.mipmapLevelCount = 1;
        desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModePrivate;
        id<MTLTexture> texture = [dev->device newTextureWithDescriptor:desc];
        if (!texture) {
            dev->lastError = "Unable to allocate Metal shadow map";
            return 0;
        }
        uint32_t index = 0;
        if (!dev->freeShadowMaps.empty()) {
            index = dev->freeShadowMaps.back();
            dev->freeShadowMaps.pop_back();
        } else {
            index = static_cast<uint32_t>(dev->shadowMaps.size());
            dev->shadowMaps.emplace_back();
        }
        ShadowMapSlot& slot = dev->shadowMaps[index];
        slot.texture = texture;
        slot.size = size;
        slot.layers = layers;
        slot.live = true;
        dev->statLiveShadowMaps += 1;
        return packHandle(index, slot.generation);
    }
}

extern "C" void brixG3DShadowMapRelease(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    ShadowMapSlot* slot = lookupShadowMap(dev, index, generation);
    if (!slot) {
        return;
    }
    @autoreleasepool {
        slot->texture = nil;
        slot->size = 0;
        slot->layers = 0;
        slot->live = false;
        slot->generation = nextGeneration(slot->generation);
        dev->freeShadowMaps.push_back(index);
        dev->statLiveShadowMaps -= 1;
    }
}

extern "C" uint64_t brixG3DBeginFrame(
    void* pointer,
    uint32_t slotIndex,
    uint32_t maxFramesInFlight
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->sync) {
        return 0;
    }
    const uint32_t clampedMax = std::max<uint32_t>(
        1u,
        std::min<uint32_t>(maxFramesInFlight, kBxG3DMaxFramesInFlight)
    );
    const uint32_t slot = slotIndex % kBxG3DMaxFramesInFlight;
    const uint64_t waitStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t completed = 0;
    {
        std::unique_lock<std::mutex> lock(dev->sync->mutex);
        dev->sync->cv.wait(lock, [&]() {
            return dev->sync->slotPendingFrame[slot] == 0 &&
                dev->sync->pendingCount < clampedMax;
        });
        pullAsyncErrorLocked(dev);
        completed = dev->sync->completedFrameId;
    }
    const uint64_t waitEnd = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dev->statLastWaitNanos = waitEnd >= waitStart ? static_cast<int64_t>(waitEnd - waitStart) : 0;
    return completed;
}

extern "C" uint64_t brixG3DCompletedFrame(void* pointer) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->sync) {
        return 0;
    }
    return dev->sync->completedFrameAtomic.load(std::memory_order_acquire);
}

extern "C" void brixG3DWaitIdle(void* pointer) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->sync) {
        return;
    }
    std::unique_lock<std::mutex> lock(dev->sync->mutex);
    dev->sync->cv.wait(lock, [&]() {
        return dev->sync->pendingCount == 0;
    });
    pullAsyncErrorLocked(dev);
}

extern "C" void brixG3DWaitForFrame(void* pointer, uint64_t frameId) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->sync || frameId == 0) {
        return;
    }
    std::unique_lock<std::mutex> lock(dev->sync->mutex);
    dev->sync->cv.wait(lock, [&]() {
        return dev->sync->completedFrameId >= frameId || dev->sync->pendingCount == 0;
    });
    pullAsyncErrorLocked(dev);
}

extern "C" void brixG3DLastTimings(void* pointer, void* outPointer) {
    BxG3DLastTimings* out = static_cast<BxG3DLastTimings*>(outPointer);
    if (!out) {
        return;
    }
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->sync) {
        out->gpuNanos = 0;
        out->splitGpuNanos = 0;
        out->gpuPacingNanos = 0;
        return;
    }
    std::lock_guard<std::mutex> lock(dev->sync->mutex);
    out->gpuNanos = dev->sync->lastGPUNanos;
    out->splitGpuNanos = dev->sync->lastSplitGPUNanos;
    out->gpuPacingNanos = dev->sync->lastGPUPacingNanos;
}

extern "C" uint64_t brixG3DDrainCompletedFrames(
    void* pointer,
    void* outPointer,
    uint64_t maxCount
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->sync || !outPointer || maxCount == 0) {
        return 0;
    }
    BxG3DCompletedFrame* out = static_cast<BxG3DCompletedFrame*>(outPointer);
    std::lock_guard<std::mutex> lock(dev->sync->mutex);
    const uint64_t count = std::min<uint64_t>(maxCount, dev->sync->ringCount);
    for (uint64_t i = 0; i < count; ++i) {
        out[i] = dev->sync->completedRing[dev->sync->ringRead];
        dev->sync->ringRead = (dev->sync->ringRead + 1) % kCompletedRingCapacity;
        dev->sync->ringCount -= 1;
    }
    return count;
}

extern "C" uint64_t brixG3DExecute(
    void* pointer,
    const void* commandsPointer,
    uint64_t commandCount,
    uint32_t slotIndex,
    bool waitUntilCompleted
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || (!dev->useSharedQueue && !dev->queue) || !dev->sync) {
        return 0;
    }
    const uint32_t slot = slotIndex % kBxG3DMaxFramesInFlight;
    uint64_t frameId = 0;
    {
        std::unique_lock<std::mutex> lock(dev->sync->mutex);
        dev->sync->cv.wait(lock, [&]() {
            return dev->sync->slotPendingFrame[slot] == 0;
        });
        pullAsyncErrorLocked(dev);
        frameId = dev->sync->nextFrameId++;
        dev->sync->lastSubmittedFrameId = frameId;
        dev->sync->slotPendingFrame[slot] = frameId;
        dev->sync->pendingCount += 1;
        dev->sync->pendingAtomic.store(
            static_cast<int64_t>(dev->sync->pendingCount),
            std::memory_order_release
        );
    }

    if (commandCount == 0 || !commandsPointer) {
        std::lock_guard<std::mutex> lock(dev->sync->mutex);
        recordCompletedFrameLocked(*dev->sync, frameId, slot, 0.0, 0.0, 0.0, 0.0, false, false, "");
        return frameId;
    }

    std::shared_ptr<FrameCompletion> fc;
    if (!waitUntilCompleted) {
        fc = std::make_shared<FrameCompletion>();
        fc->sync = dev->sync;
        fc->frameId = frameId;
        fc->slotIndex = slot;
    }

    @autoreleasepool {
        const uint64_t encodeStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const BxG3DCommand* commands = static_cast<const BxG3DCommand*>(commandsPointer);
        id<MTLCommandBuffer> commandBuffer = nil;
        id<MTLCommandBuffer> splitBuffer = nil;
        id<MTLRenderCommandEncoder> encoder = nil;
        bool frameEventWaited = false;
        bool mainPassEncoded = false;

        auto pinBufferArena = [&](BufferSlot* s) -> bool {
            if (!s || !s->arenaOpaque || s->lastPinnedFrameId == frameId) {
                return true;
            }
            if (waitUntilCompleted) {
                if (brixArenaGeneration(s->arenaOpaque, s->arenaIncarnation) != s->arenaGeneration ||
                    !brixArenaOwns(s->arenaOpaque, s->arenaIncarnation, s->sourceData)) {
                    dev->lastError = "No-copy buffer arena owner was released or invalidated";
                    return false;
                }
                s->lastPinnedFrameId = frameId;
                return true;
            }
            if (!fc) {
                return true;
            }
            bool alreadyPinned = false;
            for (const auto& existing : fc->pinnedArenas) {
                if (existing.first == s->arenaOpaque && existing.second == s->arenaIncarnation) {
                    alreadyPinned = true;
                    break;
                }
            }
            if (!alreadyPinned) {
                if (!brixArenaPin(s->arenaOpaque, s->arenaIncarnation)) {
                    dev->lastError = "Cannot pin released arena backing no-copy buffer";
                    return false;
                }
                std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                fc->pinnedArenas.emplace_back(s->arenaOpaque, s->arenaIncarnation);
            }
            if (brixArenaGeneration(s->arenaOpaque, s->arenaIncarnation) != s->arenaGeneration ||
                !brixArenaOwns(s->arenaOpaque, s->arenaIncarnation, s->sourceData)) {
                dev->lastError = "No-copy buffer arena owner was reset or rewound";
                return false;
            }
            s->lastPinnedFrameId = frameId;
            return true;
        };

        auto failEncode = [&]() -> uint64_t {
            if (encoder) {
                [encoder endEncoding];
                encoder = nil;
            }
            if (!waitUntilCompleted) {
                if (splitBuffer) {
                    [splitBuffer waitUntilCompleted];
                    {
                        std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                        fc->hadError = true;
                        fc->errorMessage = dev->lastError;
                    }
                    if (fc->remaining.fetch_sub(1, std::memory_order_acq_rel) == 1) {
                        finishAsyncFrame(fc);
                    }
                    std::unique_lock<std::mutex> lock(dev->sync->mutex);
                    dev->sync->cv.wait(lock, [&]() {
                        return dev->sync->slotPendingFrame[slot] != frameId;
                    });
                } else {
                    std::vector<std::pair<void*, size_t>> arenasToUnpin;
                    {
                        std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                        arenasToUnpin.swap(fc->pinnedArenas);
                    }
                    unpinFrameArenas(arenasToUnpin);
                    std::lock_guard<std::mutex> lock(dev->sync->mutex);
                    recordCompletedFrameLocked(
                        *dev->sync,
                        frameId,
                        slot,
                        0.0,
                        0.0,
                        0.0,
                        0.0,
                        false,
                        true,
                        dev->lastError
                    );
                }
            } else {
                if (splitBuffer) {
                    [splitBuffer waitUntilCompleted];
                }
                std::lock_guard<std::mutex> lock(dev->sync->mutex);
                recordCompletedFrameLocked(
                    *dev->sync,
                    frameId,
                    slot,
                    0.0,
                    0.0,
                    0.0,
                    0.0,
                    false,
                    true,
                    dev->lastError
                );
            }
            return 0;
        };

        for (uint64_t i = 0; i < commandCount; ++i) {
            const BxG3DCommand& cmd = commands[i];
            switch (cmd.kind) {
                case kBxG3DCmdUploadBuffer: {
                    BufferSlot* bufSlot = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    const void* src = reinterpret_cast<const void*>(static_cast<uintptr_t>(cmd.offset1));
                    if (!bufSlot || !src || cmd.count == 0) {
                        break;
                    }
                    if (cmd.offset0 > bufSlot->byteLength || cmd.count > bufSlot->byteLength - cmd.offset0) {
                        dev->lastError = "Buffer upload range exceeds buffer size";
                        return failEncode();
                    }
                    uint8_t* dst = static_cast<uint8_t*>(bufSlot->buffer.contents);
                    if (!dst) {
                        dev->lastError = "Metal buffer has no CPU-accessible storage";
                        return failEncode();
                    }
                    if ((cmd.flags & kBxG3DUploadIfChanged) != 0 &&
                        std::memcmp(dst + cmd.offset0, src, static_cast<size_t>(cmd.count)) == 0) {
                        break;
                    }
                    std::memcpy(dst + cmd.offset0, src, static_cast<size_t>(cmd.count));
                    dev->statUploadBytes += static_cast<int64_t>(cmd.count);
                    break;
                }
                case kBxG3DCmdBeginPass: {
                    if (encoder) {
                        [encoder endEncoding];
                        encoder = nil;
                    }
                    TargetSlot* target = lookupTarget(dev, cmd.index0, cmd.gen0);
                    if (!target) {
                        dev->lastError = "Invalid render target handle";
                        return failEncode();
                    }
                    if (!commandBuffer) {
                        commandBuffer = nextCommandBuffer(dev);
                        if (!commandBuffer) {
                            dev->lastError = "Unable to allocate Metal command buffer";
                            return failEncode();
                        }
                        if (!waitUntilCompleted && !frameEventWaited && dev->frameEvent != nil && dev->lastMainEventValue > 0) {
                            [commandBuffer encodeWaitForEvent:dev->frameEvent value:dev->lastMainEventValue];
                            frameEventWaited = true;
                        }
                    }
                    mainPassEncoded = true;
                    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    if (target->sampleCount > 1 && target->msaaColorTexture != nil) {
                        pass.colorAttachments[0].texture = target->msaaColorTexture;
                        pass.colorAttachments[0].resolveTexture = target->colorTexture;
                        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
                    } else {
                        pass.colorAttachments[0].texture = target->colorTexture;
                        pass.colorAttachments[0].resolveTexture = nil;
                        pass.colorAttachments[0].loadAction = (cmd.flags & 1u) ? MTLLoadActionLoad : MTLLoadActionClear;
                        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                    }
                    pass.colorAttachments[0].clearColor = MTLClearColorMake(
                        static_cast<double>(cmd.clear0),
                        static_cast<double>(cmd.clear1),
                        static_cast<double>(cmd.clear2),
                        static_cast<double>(cmd.clear3)
                    );
                    pass.depthAttachment.texture = target->depthTexture;
                    pass.depthAttachment.loadAction = (target->sampleCount > 1 || !(cmd.flags & 2u)) ? MTLLoadActionClear : MTLLoadActionLoad;
                    pass.depthAttachment.storeAction = MTLStoreActionDontCare;
                    pass.depthAttachment.clearDepth = 1.0;

                    encoder = [commandBuffer renderCommandEncoderWithDescriptor:pass];
                    if (!encoder) {
                        dev->lastError = "Unable to create Metal render command encoder";
                        return failEncode();
                    }
                    MTLViewport viewport;
                    viewport.originX = 0.0;
                    viewport.originY = 0.0;
                    viewport.width = static_cast<double>(target->width);
                    viewport.height = static_cast<double>(target->height);
                    viewport.znear = 0.0;
                    viewport.zfar = 1.0;
                    [encoder setViewport:viewport];
                    MTLScissorRect scissor;
                    scissor.x = 0;
                    scissor.y = 0;
                    scissor.width = target->width;
                    scissor.height = target->height;
                    [encoder setScissorRect:scissor];
                    break;
                }
                case kBxG3DCmdSetPipeline: {
                    if (!encoder) {
                        break;
                    }
                    PipelineSlot* pipe = lookupPipeline(dev, cmd.index0, cmd.gen0);
                    if (!pipe) {
                        dev->lastError = "Invalid pipeline handle";
                        return failEncode();
                    }
                    [encoder setRenderPipelineState:pipe->pipeline];
                    [encoder setDepthStencilState:pipe->depthStencil];
                    [encoder setCullMode:pipe->cullMode];
                    [encoder setFrontFacingWinding:pipe->frontWinding];
                    break;
                }
                case kBxG3DCmdSetVertexBuffer: {
                    if (!encoder) {
                        break;
                    }
                    BufferSlot* bufSlot = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    if (!bufSlot) {
                        dev->lastError = "Invalid vertex buffer handle";
                        return failEncode();
                    }
                    if (!pinBufferArena(bufSlot)) {
                        return failEncode();
                    }
                    [encoder setVertexBuffer:bufSlot->buffer
                                      offset:static_cast<NSUInteger>(cmd.offset0)
                                     atIndex:static_cast<NSUInteger>(cmd.flags)];
                    break;
                }
                case kBxG3DCmdSetFragmentBuffer: {
                    if (!encoder) {
                        break;
                    }
                    BufferSlot* bufSlot = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    if (!bufSlot) {
                        dev->lastError = "Invalid fragment buffer handle";
                        return failEncode();
                    }
                    if (!pinBufferArena(bufSlot)) {
                        return failEncode();
                    }
                    [encoder setFragmentBuffer:bufSlot->buffer
                                        offset:static_cast<NSUInteger>(cmd.offset0)
                                       atIndex:static_cast<NSUInteger>(cmd.flags)];
                    break;
                }
                case kBxG3DCmdDrawIndexed: {
                    if (!encoder || cmd.count == 0) {
                        break;
                    }
                    BufferSlot* idxBuf = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    if (!idxBuf) {
                        dev->lastError = "Invalid index buffer handle";
                        return failEncode();
                    }
                    if (!pinBufferArena(idxBuf)) {
                        return failEncode();
                    }
                    const uint32_t rawInstances = static_cast<uint32_t>(cmd.offset1 & 0xffffffffull);
                    const NSUInteger instanceCount = rawInstances == 0 ? 1 : rawInstances;
                    const NSUInteger baseInstance = static_cast<NSUInteger>(cmd.offset1 >> 32);
                    const NSInteger baseVertex = static_cast<NSInteger>(static_cast<int32_t>(cmd.index1));
                    [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                                        indexCount:static_cast<NSUInteger>(cmd.count)
                                         indexType:MTLIndexTypeUInt32
                                       indexBuffer:idxBuf->buffer
                                 indexBufferOffset:static_cast<NSUInteger>(cmd.offset0)
                                     instanceCount:instanceCount
                                        baseVertex:baseVertex
                                      baseInstance:baseInstance];
                    dev->statDrawCalls += 1;
                    break;
                }
                case kBxG3DCmdDraw: {
                    if (!encoder || cmd.count == 0) {
                        break;
                    }
                    const uint32_t rawInstances = static_cast<uint32_t>(cmd.offset1 & 0xffffffffull);
                    const NSUInteger instanceCount = rawInstances == 0 ? 1 : rawInstances;
                    const NSUInteger baseInstance = static_cast<NSUInteger>(cmd.offset1 >> 32);
                    [encoder drawPrimitives:MTLPrimitiveTypeTriangle
                                vertexStart:static_cast<NSUInteger>(cmd.offset0)
                                vertexCount:static_cast<NSUInteger>(cmd.count)
                              instanceCount:instanceCount
                               baseInstance:baseInstance];
                    dev->statDrawCalls += 1;
                    break;
                }
                case kBxG3DCmdEndPass: {
                    if (encoder) {
                        [encoder endEncoding];
                        encoder = nil;
                    }
                    break;
                }
                case kBxG3DCmdBeginShadowPass: {
                    if (encoder) {
                        [encoder endEncoding];
                        encoder = nil;
                    }
                    ShadowMapSlot* map = lookupShadowMap(dev, cmd.index0, cmd.gen0);
                    if (!map || cmd.flags >= map->layers) {
                        dev->lastError = "Invalid shadow map handle or layer";
                        return failEncode();
                    }
                    if (!commandBuffer) {
                        commandBuffer = nextCommandBuffer(dev);
                        if (!commandBuffer) {
                            dev->lastError = "Unable to allocate Metal command buffer";
                            return failEncode();
                        }
                        if (!waitUntilCompleted && !frameEventWaited && dev->frameEvent != nil && dev->lastMainEventValue > 0) {
                            [commandBuffer encodeWaitForEvent:dev->frameEvent value:dev->lastMainEventValue];
                            frameEventWaited = true;
                        }
                    }
                    mainPassEncoded = true;
                    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.depthAttachment.texture = map->texture;
                    pass.depthAttachment.slice = cmd.flags;
                    pass.depthAttachment.loadAction = MTLLoadActionClear;
                    pass.depthAttachment.storeAction = MTLStoreActionStore;
                    pass.depthAttachment.clearDepth = 1.0;
                    encoder = [commandBuffer renderCommandEncoderWithDescriptor:pass];
                    if (!encoder) {
                        dev->lastError = "Unable to create Metal shadow command encoder";
                        return failEncode();
                    }
                    MTLViewport viewport;
                    viewport.originX = 0.0;
                    viewport.originY = 0.0;
                    viewport.width = static_cast<double>(map->size);
                    viewport.height = static_cast<double>(map->size);
                    viewport.znear = 0.0;
                    viewport.zfar = 1.0;
                    [encoder setViewport:viewport];
                    [encoder setDepthClipMode:MTLDepthClipModeClamp];
                    [encoder setDepthBias:cmd.clear0 slopeScale:cmd.clear1 clamp:cmd.clear2];
                    uint32_t layer = cmd.flags;
                    [encoder setVertexBytes:&layer length:sizeof(layer) atIndex:cmd.index1];
                    break;
                }
                case kBxG3DCmdSetFragmentShadowMap: {
                    if (!encoder) {
                        break;
                    }
                    ShadowMapSlot* map = lookupShadowMap(dev, cmd.index0, cmd.gen0);
                    if (!map) {
                        dev->lastError = "Invalid shadow map handle";
                        return failEncode();
                    }
                    [encoder setFragmentTexture:map->texture atIndex:static_cast<NSUInteger>(cmd.flags)];
                    break;
                }
                case kBxG3DCmdSplit: {
                    if (encoder) {
                        [encoder endEncoding];
                        encoder = nil;
                    }
                    if (commandBuffer) {
                        if (!waitUntilCompleted) {
                            std::shared_ptr<FrameCompletion> splitCapture = fc;
                            {
                                std::lock_guard<std::mutex> dataLock(splitCapture->dataMutex);
                                splitCapture->hasSplit = true;
                            }
                            splitCapture->remaining.fetch_add(1, std::memory_order_relaxed);
                            [commandBuffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                                {
                                    std::lock_guard<std::mutex> dataLock(splitCapture->dataMutex);
                                    splitCapture->splitStart = completed.GPUStartTime;
                                    splitCapture->splitEnd = completed.GPUEndTime;
                                    if (completed.status == MTLCommandBufferStatusError) {
                                        NSError* err = completed.error;
                                        splitCapture->hadError = true;
                                        splitCapture->errorMessage = err
                                            ? std::string(err.localizedDescription.UTF8String)
                                            : "Metal shadow command buffer failed";
                                    }
                                }
                                if (splitCapture->remaining.fetch_sub(1, std::memory_order_acq_rel) == 1) {
                                    finishAsyncFrame(splitCapture);
                                }
                            }];
                        }
                        [commandBuffer commit];
                        splitBuffer = commandBuffer;
                        commandBuffer = nil;
                    }
                    break;
                }
                default:
                    break;
            }
        }

        if (encoder) {
            [encoder endEncoding];
            encoder = nil;
        }
        if (commandBuffer) {
            if (!waitUntilCompleted) {
                if (mainPassEncoded && dev->frameEvent != nil) {
                    dev->lastMainEventValue += 1;
                    [commandBuffer encodeSignalEvent:dev->frameEvent value:dev->lastMainEventValue];
                }
                std::shared_ptr<FrameCompletion> mainCapture = fc;
                [commandBuffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                    {
                        std::lock_guard<std::mutex> dataLock(mainCapture->dataMutex);
                        mainCapture->mainStart = completed.GPUStartTime;
                        mainCapture->mainEnd = completed.GPUEndTime;
                        if (completed.status == MTLCommandBufferStatusError) {
                            NSError* err = completed.error;
                            mainCapture->hadError = true;
                            mainCapture->errorMessage = err
                                ? std::string(err.localizedDescription.UTF8String)
                                : "Metal command buffer failed";
                        }
                    }
                    if (mainCapture->remaining.fetch_sub(1, std::memory_order_acq_rel) == 1) {
                        finishAsyncFrame(mainCapture);
                    }
                }];
            }
            [commandBuffer commit];
        } else if (splitBuffer) {
            commandBuffer = splitBuffer;
            splitBuffer = nil;
            if (!waitUntilCompleted) {
                if (fc->remaining.fetch_sub(1, std::memory_order_acq_rel) == 1) {
                    finishAsyncFrame(fc);
                }
            }
        } else {
            if (fc) {
                std::vector<std::pair<void*, size_t>> arenasToUnpin;
                {
                    std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                    arenasToUnpin.swap(fc->pinnedArenas);
                }
                unpinFrameArenas(arenasToUnpin);
            }
            dev->statLastEncodeNanos = static_cast<int64_t>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - encodeStart);
            std::lock_guard<std::mutex> lock(dev->sync->mutex);
            recordCompletedFrameLocked(*dev->sync, frameId, slot, 0.0, 0.0, 0.0, 0.0, false, false, "");
            dev->statFrames += 1;
            return frameId;
        }

        dev->statLastEncodeNanos = static_cast<int64_t>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - encodeStart);
        if (waitUntilCompleted) {
            if (splitBuffer) {
                [splitBuffer waitUntilCompleted];
            }
            [commandBuffer waitUntilCompleted];
            id<MTLCommandBuffer> failed = nil;
            if (splitBuffer && splitBuffer.status == MTLCommandBufferStatusError) {
                failed = splitBuffer;
            } else if (commandBuffer.status == MTLCommandBufferStatusError) {
                failed = commandBuffer;
            }
            bool hadError = failed != nil;
            std::string errorMessage;
            if (failed) {
                NSError* err = failed.error;
                errorMessage = err ? std::string(err.localizedDescription.UTF8String) : "Metal command buffer failed";
                dev->lastError = errorMessage;
            }
            const double mainStart = commandBuffer.GPUStartTime;
            const double mainEnd = commandBuffer.GPUEndTime;
            const double splitStart = splitBuffer ? splitBuffer.GPUStartTime : 0.0;
            const double splitEnd = splitBuffer ? splitBuffer.GPUEndTime : 0.0;
            double totalStart = mainStart;
            if (splitBuffer && splitStart > 0.0 && (totalStart <= 0.0 || splitStart < totalStart)) {
                totalStart = splitStart;
            }
            {
                std::lock_guard<std::mutex> lock(dev->sync->mutex);
                recordCompletedFrameLocked(
                    *dev->sync,
                    frameId,
                    slot,
                    totalStart,
                    mainEnd,
                    splitStart,
                    splitEnd,
                    splitBuffer != nil,
                    hadError,
                    errorMessage
                );
            }
            if (hadError) {
                return 0;
            }
        }
        dev->statFrames += 1;
        return frameId;
    }
}
