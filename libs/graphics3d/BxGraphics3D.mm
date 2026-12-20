#include "BxGraphics3D/BxGraphics3D.h"
#include "BxCore/BxCore.h"
#include "BxGraphics/BxGraphics.h"

#import <CoreGraphics/CoreGraphics.h>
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
static_assert(sizeof(BxG3DCompletedFrame) == 104, "BxG3DCompletedFrame must stay 104 bytes");
static_assert(sizeof(BxG3DLastTimings) == 72, "BxG3DLastTimings must stay 72 bytes");
static_assert(sizeof(BxG3DRenderPipelineOptions) == 16, "BxG3DRenderPipelineOptions must stay 16 bytes");
static_assert(sizeof(BxG3DColorAttachmentDesc) == 56, "BxG3DColorAttachmentDesc must stay 56 bytes");
static_assert(sizeof(BxG3DDepthAttachmentDesc) == 40, "BxG3DDepthAttachmentDesc must stay 40 bytes");
static_assert(sizeof(BxG3DRenderPassDesc) == 288, "BxG3DRenderPassDesc must stay 288 bytes");

namespace {

static const uint32_t kMaxCounterSamplesPerFrame = 128;
static const size_t kCompletedRingCapacity = 64;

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

struct ComputePipelineSlot {
    id<MTLComputePipelineState> pipeline = nil;
    uint32_t generation = 1;
    bool live = false;
};

struct TextureSlot {
    IOSurfaceRef surface = nullptr;
    id<MTLTexture> texture = nil;
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t arrayLength = 1;
    uint32_t mipLevels = 1;
    uint8_t pixelFormat = kBxG3DFormatNone;
    uint8_t sampleCount = 1;
    uint8_t storageMode = kBxG3DTexturePrivate;
    uint64_t lastSubmittedFrameId = 0;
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
    uint8_t pixelFormat = kBxG3DFormatBGRA8Unorm;
    uint8_t colorSpace = kBxG3DColorSpaceSRGB;
    uint64_t lastSubmittedFrameId = 0;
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

struct PassSampleRecord {
    uint8_t section;
    uint16_t startIndex;
    uint16_t count;

    PassSampleRecord(uint8_t s, uint16_t idx, uint16_t c)
        : section(s), startIndex(idx), count(c) {}
};

struct SectionTimings {
    int64_t nanos[kBxG3DSectionCount] = {};
};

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
    int64_t lastSectionNanos[kBxG3DSectionCount] = {};
    bool hadAsyncError = false;
    std::string asyncError;
    BxG3DCompletedFrame completedRing[kCompletedRingCapacity] = {};
    size_t ringRead = 0;
    size_t ringWrite = 0;
    size_t ringCount = 0;
    BxG3DCompletedFrame probeRing[kCompletedRingCapacity] = {};
    size_t probeRingRead = 0;
    size_t probeRingWrite = 0;
    size_t probeRingCount = 0;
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
    id<MTLDevice> device = nil;
    id<MTLCounterSampleBuffer> counterBuffer = nil;
    uint64_t calHostNs0 = 0;
    uint64_t calGpuTs0 = 0;
    uint32_t sampleCount = 0;
    std::vector<PassSampleRecord> passSamples;
    uint64_t sectionMask = 0;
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
    std::vector<id<MTLTexture>> retainedTextures;
    std::vector<IOSurfaceRef> retainedSurfaces;

    FrameCompletion() : remaining(1) {}
};

static void unpinFrameArenas(std::vector<std::pair<void*, size_t>>& arenas) {
    for (const auto& entry : arenas) {
        brixArenaUnpin(entry.first, entry.second);
    }
    arenas.clear();
}

static void releaseRetainedResources(
    std::vector<id<MTLTexture>>& textures,
    std::vector<IOSurfaceRef>& surfaces
) {
    textures.clear();
    for (IOSurfaceRef surface : surfaces) {
        if (surface) {
            CFRelease(surface);
        }
    }
    surfaces.clear();
}

static SectionTimings resolveCounterSectionTimings(
    id<MTLDevice> device,
    id<MTLCounterSampleBuffer> counterBuffer,
    uint32_t sampleCount,
    const std::vector<PassSampleRecord>& passSamples,
    uint64_t calHostNs0,
    uint64_t calGpuTs0,
    int64_t totalGpuNanos
) {
    SectionTimings out;
    if (!device || !counterBuffer || sampleCount == 0 || passSamples.empty()) {
        return out;
    }
    @autoreleasepool {
        NSData* resolved = [counterBuffer resolveCounterRange:NSMakeRange(0, sampleCount)];
        if (!resolved || resolved.length < sampleCount * sizeof(MTLCounterResultTimestamp)) {
            return out;
        }
        const MTLCounterResultTimestamp* samples =
            static_cast<const MTLCounterResultTimestamp*>(resolved.bytes);

        MTLTimestamp cpuNow = 0;
        MTLTimestamp gpuNow = 0;
        [device sampleTimestamps:&cpuNow gpuTimestamp:&gpuNow];
        const uint64_t hostNow = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);

        double nanosPerTick = 0.0;
        if (gpuNow > calGpuTs0 && hostNow > calHostNs0 && (hostNow - calHostNs0) >= 500000ull) {
            nanosPerTick = static_cast<double>(hostNow - calHostNs0) / static_cast<double>(gpuNow - calGpuTs0);
        }

        std::vector<std::pair<uint64_t, uint64_t>> intervals[kBxG3DSectionCount];
        uint64_t allMin = UINT64_MAX;
        uint64_t allMax = 0;
        auto pushValidSpan = [&](uint8_t section, uint64_t s0, uint64_t s1) {
            if (s0 != MTLCounterErrorValue && s1 != MTLCounterErrorValue && s0 != 0 && s1 > s0) {
                intervals[section].emplace_back(s0, s1);
                if (s0 < allMin) {
                    allMin = s0;
                }
                if (s1 > allMax) {
                    allMax = s1;
                }
            }
        };

        for (const PassSampleRecord& rec : passSamples) {
            if (rec.section >= kBxG3DSectionCount || rec.count == 0) {
                continue;
            }
            const uint32_t base = rec.startIndex;
            if (rec.count == 4 && base + 4 <= sampleCount) {
                pushValidSpan(rec.section, samples[base].timestamp, samples[base + 1].timestamp);
                pushValidSpan(rec.section, samples[base + 2].timestamp, samples[base + 3].timestamp);
            } else if (rec.count == 2 && base + 2 <= sampleCount) {
                pushValidSpan(rec.section, samples[base].timestamp, samples[base + 1].timestamp);
            }
        }

        if (nanosPerTick <= 0.0) {
            if (allMin < allMax && allMin != UINT64_MAX && totalGpuNanos > 0) {
                nanosPerTick = static_cast<double>(totalGpuNanos) / static_cast<double>(allMax - allMin);
            } else {
                nanosPerTick = 1.0;
            }
        }

        for (uint32_t s = 0; s < kBxG3DSectionCount; ++s) {
            auto& spans = intervals[s];
            if (spans.empty()) {
                continue;
            }
            std::sort(spans.begin(), spans.end());
            uint64_t totalTicks = 0;
            uint64_t curStart = spans[0].first;
            uint64_t curEnd = spans[0].second;
            for (size_t i = 1; i < spans.size(); ++i) {
                if (spans[i].first <= curEnd) {
                    if (spans[i].second > curEnd) {
                        curEnd = spans[i].second;
                    }
                } else {
                    totalTicks += (curEnd - curStart);
                    curStart = spans[i].first;
                    curEnd = spans[i].second;
                }
            }
            totalTicks += (curEnd - curStart);
            int64_t ns = static_cast<int64_t>(static_cast<double>(totalTicks) * nanosPerTick);
            if (ns < 0) {
                ns = 0;
            }
            if (totalGpuNanos > 0 && ns > totalGpuNanos) {
                ns = totalGpuNanos;
            }
            out.nanos[s] = ns;
        }
    }
    return out;
}

struct BxG3DDevice {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLEvent> frameEvent = nil;
    id<MTLCounterSet> timestampCounterSet = nil;
    id<MTLCounterSampleBuffer> counterBuffers[kBxG3DMaxFramesInFlight] = {};
    uint64_t calHostNs0 = 0;
    uint64_t calGpuTs0 = 0;
    bool supportsCounterSampling = false;
    bool counterSamplingEnabled = false;
    bool supportsDepthResolveMin = false;
    uint64_t lastMainEventValue = 0;
    bool useSharedQueue = false;
    std::shared_ptr<BxG3DSyncState> sync;
    std::vector<std::pair<std::string, id<MTLLibrary>>> shaderLibraries;
    std::vector<BufferSlot> buffers;
    std::vector<uint32_t> freeBuffers;
    std::vector<PipelineSlot> pipelines;
    std::vector<uint32_t> freePipelines;
    std::vector<ComputePipelineSlot> computePipelines;
    std::vector<uint32_t> freeComputePipelines;
    std::vector<TextureSlot> textures;
    std::vector<uint32_t> freeTextures;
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
    int64_t statLiveComputePipelines = 0;
    int64_t statLiveTextures = 0;
    int64_t statLiveTargets = 0;
    int64_t statLastEncodeNanos = 0;
    int64_t statLastWaitNanos = 0;
    int64_t statLiveShadowMaps = 0;

    BxG3DDevice() : sync(std::make_shared<BxG3DSyncState>()) {
        buffers.emplace_back();
        pipelines.emplace_back();
        computePipelines.emplace_back();
        textures.emplace_back();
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
    const SectionTimings& counterSections,
    uint64_t sectionMask,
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

    int64_t resolvedShadowNanos = counterSections.nanos[kBxG3DSectionShadow] > 0
        ? counterSections.nanos[kBxG3DSectionShadow]
        : splitNanos;
    if (gpuNanos > 0 && resolvedShadowNanos > gpuNanos) {
        resolvedShadowNanos = gpuNanos;
    }

    int64_t resolvedSceneNanos = counterSections.nanos[kBxG3DSectionScene] > 0
        ? counterSections.nanos[kBxG3DSectionScene]
        : (gpuNanos > resolvedShadowNanos ? gpuNanos - resolvedShadowNanos : 0);
    if (gpuNanos > 0 && resolvedSceneNanos > gpuNanos) {
        resolvedSceneNanos = gpuNanos;
    }

    int64_t aoNanos = counterSections.nanos[kBxG3DSectionAmbientOcclusion];
    int64_t aaNanos = counterSections.nanos[kBxG3DSectionAntialiasing];
    int64_t dofNanos = counterSections.nanos[kBxG3DSectionDepthOfField];
    int64_t bloomNanos = counterSections.nanos[kBxG3DSectionBloom];
    int64_t displayNanos = counterSections.nanos[kBxG3DSectionDisplay];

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
    sync.lastSplitGPUNanos = resolvedShadowNanos;
    sync.lastSectionNanos[kBxG3DSectionShadow] = resolvedShadowNanos;
    sync.lastSectionNanos[kBxG3DSectionScene] = resolvedSceneNanos;
    sync.lastSectionNanos[kBxG3DSectionAmbientOcclusion] = aoNanos;
    sync.lastSectionNanos[kBxG3DSectionAntialiasing] = aaNanos;
    sync.lastSectionNanos[kBxG3DSectionDepthOfField] = dofNanos;
    sync.lastSectionNanos[kBxG3DSectionBloom] = bloomNanos;
    sync.lastSectionNanos[kBxG3DSectionDisplay] = displayNanos;
    sync.lastGPUNanosAtomic.store(gpuNanos, std::memory_order_release);
    sync.lastSplitGPUNanosAtomic.store(resolvedShadowNanos, std::memory_order_release);

    BxG3DCompletedFrame entry;
    entry.frameId = frameId;
    entry.gpuNanos = gpuNanos;
    entry.splitGpuNanos = resolvedShadowNanos;
    entry.gpuStartNanos = gpuStartNanos;
    entry.gpuEndNanos = gpuEndNanos;
    entry.completedHostNanos = hostNanos;
    entry.sceneGpuNanos = resolvedSceneNanos;
    entry.ambientOcclusionGpuNanos = aoNanos;
    entry.antialiasingGpuNanos = aaNanos;
    entry.depthOfFieldGpuNanos = dofNanos;
    entry.bloomGpuNanos = bloomNanos;
    entry.displayGpuNanos = displayNanos;
    entry.sectionMask = sectionMask;

    if (sync.ringCount == kCompletedRingCapacity) {
        sync.ringRead = (sync.ringRead + 1) % kCompletedRingCapacity;
        sync.ringCount -= 1;
    }
    sync.completedRing[sync.ringWrite] = entry;
    sync.ringWrite = (sync.ringWrite + 1) % kCompletedRingCapacity;
    sync.ringCount += 1;

    if (sync.probeRingCount == kCompletedRingCapacity) {
        sync.probeRingRead = (sync.probeRingRead + 1) % kCompletedRingCapacity;
        sync.probeRingCount -= 1;
    }
    sync.probeRing[sync.probeRingWrite] = entry;
    sync.probeRingWrite = (sync.probeRingWrite + 1) % kCompletedRingCapacity;
    sync.probeRingCount += 1;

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
    std::vector<id<MTLTexture>> texturesToRelease;
    std::vector<IOSurfaceRef> surfacesToRelease;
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
        texturesToRelease.swap(fc->retainedTextures);
        surfacesToRelease.swap(fc->retainedSurfaces);
    }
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
    const int64_t totalGpuNanos = (totalEnd > totalStart && totalStart > 0.0)
        ? static_cast<int64_t>((totalEnd - totalStart) * 1e9)
        : 0;
    SectionTimings counterSections;
    if (!hadError && fc->counterBuffer != nil && fc->sampleCount > 0) {
        counterSections = resolveCounterSectionTimings(
            fc->device,
            fc->counterBuffer,
            fc->sampleCount,
            fc->passSamples,
            fc->calHostNs0,
            fc->calGpuTs0,
            totalGpuNanos
        );
    }
    unpinFrameArenas(arenasToUnpin);
    releaseRetainedResources(texturesToRelease, surfacesToRelease);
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
        counterSections,
        fc->sectionMask,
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

static ComputePipelineSlot* lookupComputePipeline(BxG3DDevice* dev, uint32_t index, uint32_t generation) {
    if (!dev || index == 0 || index >= dev->computePipelines.size()) {
        return nullptr;
    }
    ComputePipelineSlot& slot = dev->computePipelines[index];
    if (!slot.live || slot.generation != generation || slot.pipeline == nil) {
        return nullptr;
    }
    return &slot;
}

static TextureSlot* lookupTexture(BxG3DDevice* dev, uint32_t index, uint32_t generation) {
    if (!dev || index == 0 || index >= dev->textures.size()) {
        return nullptr;
    }
    TextureSlot& slot = dev->textures[index];
    if (!slot.live || slot.generation != generation || slot.texture == nil) {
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

static MTLPixelFormat mapPixelFormat(uint8_t format) {
    switch (format) {
        case kBxG3DFormatBGRA8Unorm:
            return MTLPixelFormatBGRA8Unorm;
        case kBxG3DFormatRGBA16Float:
            return MTLPixelFormatRGBA16Float;
        case kBxG3DFormatRG16Float:
            return MTLPixelFormatRG16Float;
        case kBxG3DFormatDepth32Float:
            return MTLPixelFormatDepth32Float;
        case kBxG3DFormatRG11B10Float:
            return MTLPixelFormatRG11B10Float;
        case kBxG3DFormatR8Unorm:
            return MTLPixelFormatR8Unorm;
        case kBxG3DFormatRGBA8Unorm:
            return MTLPixelFormatRGBA8Unorm;
        case kBxG3DFormatR16Float:
            return MTLPixelFormatR16Float;
        case kBxG3DFormatR32Float:
            return MTLPixelFormatR32Float;
        case kBxG3DFormatBGR10A2Unorm:
            return MTLPixelFormatBGR10A2Unorm;
        case kBxG3DFormatRGBA32Float:
            return MTLPixelFormatRGBA32Float;
        default:
            return MTLPixelFormatInvalid;
    }
}

static uint32_t bytesPerPixelForFormat(uint8_t format) {
    switch (format) {
        case kBxG3DFormatR8Unorm:
            return 1;
        case kBxG3DFormatR16Float:
            return 2;
        case kBxG3DFormatBGRA8Unorm:
        case kBxG3DFormatRG16Float:
        case kBxG3DFormatDepth32Float:
        case kBxG3DFormatRG11B10Float:
        case kBxG3DFormatRGBA8Unorm:
        case kBxG3DFormatR32Float:
        case kBxG3DFormatBGR10A2Unorm:
            return 4;
        case kBxG3DFormatRGBA16Float:
            return 8;
        case kBxG3DFormatRGBA32Float:
            return 16;
        default:
            return 0;
    }
}

static bool pixelFormatForIOSurface(IOSurfaceRef surface, MTLPixelFormat* outMtl, uint8_t* outBx) {
    if (!surface) {
        return false;
    }
    const OSType pf = IOSurfaceGetPixelFormat(surface);
    if (pf == 'BGRA') {
        if (outMtl) *outMtl = MTLPixelFormatBGRA8Unorm;
        if (outBx) *outBx = kBxG3DFormatBGRA8Unorm;
        return true;
    }
    if (pf == 'l10r') {
        if (outMtl) *outMtl = MTLPixelFormatBGR10A2Unorm;
        if (outBx) *outBx = kBxG3DFormatBGR10A2Unorm;
        return true;
    }
    if (pf == 'RGhA') {
        if (outMtl) *outMtl = MTLPixelFormatRGBA16Float;
        if (outBx) *outBx = kBxG3DFormatRGBA16Float;
        return true;
    }
    return false;
}

static uint8_t colorSpaceForIOSurface(IOSurfaceRef surface) {
    if (!surface) {
        return kBxG3DColorSpaceSRGB;
    }
    CFTypeRef prop = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace);
    if (!prop) {
        return kBxG3DColorSpaceSRGB;
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithPropertyList(prop);
    CFRelease(prop);
    if (!cs) {
        return kBxG3DColorSpaceSRGB;
    }
    uint8_t result = kBxG3DColorSpaceSRGB;
    CFStringRef name = CGColorSpaceCopyName(cs);
    if (name) {
        if (CFEqual(name, kCGColorSpaceDisplayP3) || CFEqual(name, kCGColorSpaceExtendedDisplayP3)) {
            result = kBxG3DColorSpaceDisplayP3;
        } else if (CFEqual(name, kCGColorSpaceLinearSRGB) || CFEqual(name, kCGColorSpaceExtendedLinearSRGB)) {
            result = kBxG3DColorSpaceLinearSRGB;
        } else if (CFEqual(name, kCGColorSpaceLinearDisplayP3) || CFEqual(name, kCGColorSpaceExtendedLinearDisplayP3)) {
            result = kBxG3DColorSpaceLinearDisplayP3;
        } else if (CFEqual(name, kCGColorSpaceSRGB) || CFEqual(name, kCGColorSpaceExtendedSRGB)) {
            result = kBxG3DColorSpaceSRGB;
        } else if (CGColorSpaceIsWideGamutRGB(cs)) {
            result = kBxG3DColorSpaceDisplayP3;
        }
        CFRelease(name);
    } else if (CGColorSpaceIsWideGamutRGB(cs)) {
        result = kBxG3DColorSpaceDisplayP3;
    }
    CGColorSpaceRelease(cs);
    return result;
}

static bool unpackPixelsToRGBA32F(
    const uint8_t* src,
    uint8_t pixelFormat,
    uint32_t width,
    uint32_t height,
    size_t bytesPerRow,
    float* outRGBA
) {
    for (uint32_t row = 0; row < height; ++row) {
        const uint8_t* rowPtr = src + static_cast<size_t>(row) * bytesPerRow;
        float* dstRow = outRGBA + static_cast<size_t>(row) * width * 4;
        if (pixelFormat == kBxG3DFormatBGRA8Unorm) {
            for (uint32_t col = 0; col < width; ++col) {
                const uint8_t* p = rowPtr + col * 4;
                float* d = dstRow + col * 4;
                d[0] = static_cast<float>(p[2]) * (1.0f / 255.0f);
                d[1] = static_cast<float>(p[1]) * (1.0f / 255.0f);
                d[2] = static_cast<float>(p[0]) * (1.0f / 255.0f);
                d[3] = static_cast<float>(p[3]) * (1.0f / 255.0f);
            }
        } else if (pixelFormat == kBxG3DFormatRGBA8Unorm) {
            for (uint32_t col = 0; col < width; ++col) {
                const uint8_t* p = rowPtr + col * 4;
                float* d = dstRow + col * 4;
                d[0] = static_cast<float>(p[0]) * (1.0f / 255.0f);
                d[1] = static_cast<float>(p[1]) * (1.0f / 255.0f);
                d[2] = static_cast<float>(p[2]) * (1.0f / 255.0f);
                d[3] = static_cast<float>(p[3]) * (1.0f / 255.0f);
            }
        } else if (pixelFormat == kBxG3DFormatBGR10A2Unorm) {
            for (uint32_t col = 0; col < width; ++col) {
                uint32_t raw = 0;
                memcpy(&raw, rowPtr + col * 4, sizeof(uint32_t));
                float* d = dstRow + col * 4;
                d[2] = static_cast<float>(raw & 0x3ffu) * (1.0f / 1023.0f);
                d[1] = static_cast<float>((raw >> 10) & 0x3ffu) * (1.0f / 1023.0f);
                d[0] = static_cast<float>((raw >> 20) & 0x3ffu) * (1.0f / 1023.0f);
                d[3] = static_cast<float>((raw >> 30) & 0x3u) * (1.0f / 3.0f);
            }
        } else if (pixelFormat == kBxG3DFormatRGBA16Float) {
            for (uint32_t col = 0; col < width; ++col) {
                _Float16 h[4];
                memcpy(h, rowPtr + col * 8, sizeof(h));
                float* d = dstRow + col * 4;
                d[0] = static_cast<float>(h[0]);
                d[1] = static_cast<float>(h[1]);
                d[2] = static_cast<float>(h[2]);
                d[3] = static_cast<float>(h[3]);
            }
        } else if (pixelFormat == kBxG3DFormatRG16Float) {
            for (uint32_t col = 0; col < width; ++col) {
                _Float16 h[2];
                memcpy(h, rowPtr + col * 4, sizeof(h));
                float* d = dstRow + col * 4;
                d[0] = static_cast<float>(h[0]);
                d[1] = static_cast<float>(h[1]);
                d[2] = 0.0f;
                d[3] = 1.0f;
            }
        } else if (pixelFormat == kBxG3DFormatR16Float) {
            for (uint32_t col = 0; col < width; ++col) {
                _Float16 h = 0;
                memcpy(&h, rowPtr + col * 2, sizeof(h));
                float* d = dstRow + col * 4;
                d[0] = static_cast<float>(h);
                d[1] = 0.0f;
                d[2] = 0.0f;
                d[3] = 1.0f;
            }
        } else if (pixelFormat == kBxG3DFormatR32Float) {
            for (uint32_t col = 0; col < width; ++col) {
                float v = 0.0f;
                memcpy(&v, rowPtr + col * 4, sizeof(v));
                float* d = dstRow + col * 4;
                d[0] = v;
                d[1] = 0.0f;
                d[2] = 0.0f;
                d[3] = 1.0f;
            }
        } else if (pixelFormat == kBxG3DFormatRGBA32Float) {
            memcpy(dstRow, rowPtr, static_cast<size_t>(width) * 16);
        } else {
            return false;
        }
    }
    return true;
}

static bool readbackMTLTextureRGBA32F(
    BxG3DDevice* dev,
    id<MTLTexture> texture,
    uint8_t pixelFormat,
    uint32_t texWidth,
    uint32_t texHeight,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height,
    float* outRGBA
) {
    if (!dev || !dev->device || !texture || !outRGBA || width == 0 || height == 0) {
        return false;
    }
    if (x + width > texWidth || y + height > texHeight) {
        return false;
    }
    const uint32_t bpp = bytesPerPixelForFormat(pixelFormat);
    if (bpp == 0) {
        return false;
    }
    const size_t rowBytes = static_cast<size_t>(width) * bpp;
    const size_t totalBytes = rowBytes * height;
    @autoreleasepool {
        if (texture.storageMode == MTLStorageModeShared) {
            std::vector<uint8_t> raw(totalBytes);
            [texture getBytes:raw.data()
                  bytesPerRow:rowBytes
                   fromRegion:MTLRegionMake2D(x, y, width, height)
                  mipmapLevel:0];
            return unpackPixelsToRGBA32F(raw.data(), pixelFormat, width, height, rowBytes, outRGBA);
        }
        const size_t alignedRow = (rowBytes + 255u) & ~static_cast<size_t>(255u);
        const size_t alignedTotal = alignedRow * height;
        id<MTLBuffer> staging = [dev->device newBufferWithLength:alignedTotal
                                                         options:MTLResourceStorageModeShared];
        if (!staging) {
            return false;
        }
        id<MTLCommandBuffer> cb = nextCommandBuffer(dev);
        if (!cb) {
            return false;
        }
        if (dev->frameEvent != nil && dev->lastMainEventValue > 0) {
            [cb encodeWaitForEvent:dev->frameEvent value:dev->lastMainEventValue];
        }
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        if (!blit) {
            return false;
        }
        [blit copyFromTexture:texture
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(x, y, 0)
                   sourceSize:MTLSizeMake(width, height, 1)
                     toBuffer:staging
            destinationOffset:0
       destinationBytesPerRow:alignedRow
     destinationBytesPerImage:alignedTotal];
        [blit endEncoding];
        if (dev->frameEvent != nil) {
            dev->lastMainEventValue += 1;
            [cb encodeSignalEvent:dev->frameEvent value:dev->lastMainEventValue];
        }
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status == MTLCommandBufferStatusError) {
            return false;
        }
        return unpackPixelsToRGBA32F(
            static_cast<const uint8_t*>(staging.contents),
            pixelFormat,
            width,
            height,
            alignedRow,
            outRGBA
        );
    }
}

static MTLLoadAction mapLoadAction(uint32_t action) {
    switch (action) {
        case kBxG3DLoadLoad:
            return MTLLoadActionLoad;
        case kBxG3DLoadClear:
            return MTLLoadActionClear;
        default:
            return MTLLoadActionDontCare;
    }
}

static MTLStoreAction mapStoreAction(uint32_t action) {
    switch (action) {
        case kBxG3DStoreStore:
            return MTLStoreActionStore;
        case kBxG3DStoreMultisampleResolve:
            return MTLStoreActionMultisampleResolve;
        case kBxG3DStoreStoreAndMultisampleResolve:
            return MTLStoreActionStoreAndMultisampleResolve;
        default:
            return MTLStoreActionDontCare;
    }
}

static MTLMultisampleDepthResolveFilter mapDepthResolveFilter(BxG3DDevice* dev, uint32_t filter) {
    if (!dev || !dev->supportsDepthResolveMin) {
        return MTLMultisampleDepthResolveFilterSample0;
    }
    switch (filter) {
        case kBxG3DDepthResolveMin:
            return MTLMultisampleDepthResolveFilterMin;
        case kBxG3DDepthResolveMax:
            return MTLMultisampleDepthResolveFilterMax;
        default:
            return MTLMultisampleDepthResolveFilterSample0;
    }
}

static MTLTextureUsage mapTextureUsage(uint8_t usage) {
    MTLTextureUsage out = MTLTextureUsageUnknown;
    if ((usage & kBxG3DTextureShaderRead) != 0) {
        out |= MTLTextureUsageShaderRead;
    }
    if ((usage & kBxG3DTextureShaderWrite) != 0) {
        out |= MTLTextureUsageShaderWrite;
    }
    if ((usage & kBxG3DTextureRenderTarget) != 0) {
        out |= MTLTextureUsageRenderTarget;
    }
    return out;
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

static uint64_t storeTextureSlot(
    BxG3DDevice* dev,
    id<MTLTexture> texture,
    IOSurfaceRef surface,
    uint32_t width,
    uint32_t height,
    uint32_t arrayLength,
    uint32_t mipLevels,
    uint8_t pixelFormat,
    uint8_t sampleCount,
    uint8_t storageMode
) {
    uint32_t index = 0;
    if (!dev->freeTextures.empty()) {
        index = dev->freeTextures.back();
        dev->freeTextures.pop_back();
    } else {
        index = static_cast<uint32_t>(dev->textures.size());
        dev->textures.emplace_back();
    }
    TextureSlot& slot = dev->textures[index];
    if (surface) {
        CFRetain(surface);
    }
    slot.surface = surface;
    slot.texture = texture;
    slot.width = width;
    slot.height = height;
    slot.arrayLength = arrayLength;
    slot.mipLevels = mipLevels;
    slot.pixelFormat = pixelFormat;
    slot.sampleCount = sampleCount;
    slot.storageMode = storageMode;
    slot.lastSubmittedFrameId = 0;
    slot.live = true;
    dev->statLiveTextures += 1;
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

static MTLStorageMode mapTextureStorageMode(id<MTLDevice> device, uint8_t mode) {
    switch (mode) {
        case kBxG3DTextureShared:
            return MTLStorageModeShared;
        case kBxG3DTextureMemoryless:
            return transientAttachmentStorageMode(device);
        default:
            return MTLStorageModePrivate;
    }
}

static void probeCounterSamplingSupport(BxG3DDevice* dev) {
    if (!dev || !dev->device) {
        return;
    }
    if (![dev->device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) {
        return;
    }
    id<MTLCounterSet> timestampSet = nil;
    for (id<MTLCounterSet> cs in dev->device.counterSets) {
        if ([cs.name isEqualToString:MTLCommonCounterSetTimestamp]) {
            timestampSet = cs;
            break;
        }
    }
    if (!timestampSet) {
        return;
    }
    dev->timestampCounterSet = timestampSet;
    dev->supportsCounterSampling = true;
}

static bool ensureCounterBuffers(BxG3DDevice* dev) {
    if (!dev || !dev->device || !dev->supportsCounterSampling || dev->timestampCounterSet == nil) {
        return false;
    }
    if (dev->counterBuffers[0] != nil) {
        return true;
    }
    @autoreleasepool {
        bool allCreated = true;
        for (uint32_t i = 0; i < kBxG3DMaxFramesInFlight; ++i) {
            MTLCounterSampleBufferDescriptor* desc = [[MTLCounterSampleBufferDescriptor alloc] init];
            desc.counterSet = dev->timestampCounterSet;
            desc.storageMode = MTLStorageModeShared;
            desc.sampleCount = kMaxCounterSamplesPerFrame;
            NSError* error = nil;
            dev->counterBuffers[i] = [dev->device newCounterSampleBufferWithDescriptor:desc error:&error];
            if (!dev->counterBuffers[i]) {
                allCreated = false;
                break;
            }
        }
        if (!allCreated) {
            for (uint32_t i = 0; i < kBxG3DMaxFramesInFlight; ++i) {
                dev->counterBuffers[i] = nil;
            }
            return false;
        }
        MTLTimestamp cpu0 = 0;
        MTLTimestamp gpu0 = 0;
        [dev->device sampleTimestamps:&cpu0 gpuTimestamp:&gpu0];
        dev->calHostNs0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        dev->calGpuTs0 = gpu0;
        return true;
    }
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
        dev->supportsDepthResolveMin = [mtlDevice supportsFamily:MTLGPUFamilyApple3];
        probeCounterSamplingSupport(dev);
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
        for (TextureSlot& slot : dev->textures) {
            if (slot.surface) {
                CFRelease(slot.surface);
                slot.surface = nullptr;
            }
            slot.texture = nil;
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
        for (ComputePipelineSlot& slot : dev->computePipelines) {
            slot.pipeline = nil;
            slot.live = false;
        }
        for (uint32_t i = 0; i < kBxG3DMaxFramesInFlight; ++i) {
            dev->counterBuffers[i] = nil;
        }
        dev->timestampCounterSet = nil;
        dev->counterSamplingEnabled = false;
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
        case kBxG3DStatLiveTextures:
            return dev->statLiveTextures;
        case kBxG3DStatLiveComputePipelines:
            return dev->statLiveComputePipelines;
        case kBxG3DStatSupportsCounterSampling:
            return dev->supportsCounterSampling ? 1 : 0;
        case kBxG3DStatSupportsDepthResolveMin:
            return dev->supportsDepthResolveMin ? 1 : 0;
        case kBxG3DStatShaderLibraries:
            return static_cast<int64_t>(dev->shaderLibraries.size());
        case kBxG3DStatCounterSamplingEnabled:
            return dev->counterSamplingEnabled ? 1 : 0;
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

extern "C" void brixG3DDeviceSetCounterSamplingEnabled(void* pointer, bool enabled) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev) {
        return;
    }
    if (enabled) {
        dev->counterSamplingEnabled = dev->supportsCounterSampling && ensureCounterBuffers(dev);
    } else {
        dev->counterSamplingEnabled = false;
    }
}

extern "C" bool brixG3DDeviceCounterSamplingEnabled(void* pointer) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    return dev != nullptr && dev->counterSamplingEnabled;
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
    BxG3DRenderPipelineOptions opts = {};
    opts.colorAttachmentCount = 1;
    opts.colorFormat0 = kBxG3DFormatBGRA8Unorm;
    opts.blendEnabled0 = blendEnabled;
    opts.depthFormat = kBxG3DFormatDepth32Float;
    opts.sampleCount = sampleCount;
    opts.cullMode = cullMode;
    opts.frontWinding = frontWinding;
    opts.depthWrite = depthWrite;
    opts.depthCompare = depthCompare;
    return brixG3DRenderPipelineCreate(pointer, source, vertexFunction, fragmentFunction, &opts);
}

extern "C" uint64_t brixG3DRenderPipelineCreate(
    void* pointer,
    const char* source,
    const char* vertexFunction,
    const char* fragmentFunction,
    const void* optionsPointer
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || !source || !vertexFunction || !optionsPointer) {
        return 0;
    }
    const BxG3DRenderPipelineOptions* opts = static_cast<const BxG3DRenderPipelineOptions*>(optionsPointer);
    @autoreleasepool {
        NSError* error = nil;
        id<MTLLibrary> library = libraryForSource(dev, source);
        if (!library) {
            return 0;
        }
        id<MTLFunction> vertFn = [library newFunctionWithName:[NSString stringWithUTF8String:vertexFunction]];
        if (!vertFn) {
            dev->lastError = "Missing vertex shader function";
            return 0;
        }
        id<MTLFunction> fragFn = nil;
        if (fragmentFunction && fragmentFunction[0] != '\0') {
            fragFn = [library newFunctionWithName:[NSString stringWithUTF8String:fragmentFunction]];
            if (!fragFn) {
                dev->lastError = "Missing fragment shader function";
                return 0;
            }
        }

        const uint8_t resolvedSamples = resolveSampleCount(dev->device, opts->sampleCount);
        const uint8_t colorFormats[4] = {
            opts->colorFormat0,
            opts->colorFormat1,
            opts->colorFormat2,
            opts->colorFormat3,
        };
        const uint8_t blendFlags[4] = {
            opts->blendEnabled0,
            opts->blendEnabled1,
            opts->blendEnabled2,
            opts->blendEnabled3,
        };

        MTLRenderPipelineDescriptor* desc = [[MTLRenderPipelineDescriptor alloc] init];
        desc.vertexFunction = vertFn;
        desc.fragmentFunction = fragFn;
        desc.rasterSampleCount = static_cast<NSUInteger>(resolvedSamples);

        const uint8_t count = std::min<uint8_t>(opts->colorAttachmentCount, kBxG3DMaxColorAttachments);
        for (uint8_t i = 0; i < count; ++i) {
            const MTLPixelFormat pf = mapPixelFormat(colorFormats[i]);
            if (pf == MTLPixelFormatInvalid) {
                dev->lastError = "Invalid color attachment pixel format in pipeline descriptor";
                return 0;
            }
            desc.colorAttachments[i].pixelFormat = pf;
            if (blendFlags[i]) {
                desc.colorAttachments[i].blendingEnabled = YES;
                desc.colorAttachments[i].rgbBlendOperation = MTLBlendOperationAdd;
                desc.colorAttachments[i].alphaBlendOperation = MTLBlendOperationAdd;
                desc.colorAttachments[i].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
                desc.colorAttachments[i].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                desc.colorAttachments[i].sourceAlphaBlendFactor = MTLBlendFactorOne;
                desc.colorAttachments[i].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            }
        }
        if (opts->depthFormat != kBxG3DFormatNone) {
            const MTLPixelFormat dpf = mapPixelFormat(opts->depthFormat);
            if (dpf == MTLPixelFormatInvalid) {
                dev->lastError = "Invalid depth attachment pixel format in pipeline descriptor";
                return 0;
            }
            desc.depthAttachmentPixelFormat = dpf;
        }

        id<MTLRenderPipelineState> pipeline = [dev->device newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!pipeline) {
            dev->lastError = error ? std::string(error.localizedDescription.UTF8String) : "Metal pipeline creation failed";
            return 0;
        }

        MTLDepthStencilDescriptor* depthDesc = [[MTLDepthStencilDescriptor alloc] init];
        depthDesc.depthWriteEnabled = (opts->depthFormat != kBxG3DFormatNone) && (opts->depthWrite != 0);
        depthDesc.depthCompareFunction = (opts->depthFormat != kBxG3DFormatNone)
            ? mapDepthCompare(opts->depthCompare)
            : MTLCompareFunctionAlways;
        id<MTLDepthStencilState> depthStencil = [dev->device newDepthStencilStateWithDescriptor:depthDesc];
        if (!depthStencil) {
            dev->lastError = "Metal depth stencil state creation failed";
            return 0;
        }

        return storePipeline(dev, pipeline, depthStencil, opts->cullMode, opts->frontWinding, resolvedSamples);
    }
}

extern "C" uint64_t brixG3DShadowPipelineCreate(
    void* pointer,
    const char* source,
    const char* vertexFunction,
    uint8_t cullMode,
    uint8_t frontWinding
) {
    BxG3DRenderPipelineOptions opts = {};
    opts.colorAttachmentCount = 0;
    opts.depthFormat = kBxG3DFormatDepth32Float;
    opts.sampleCount = 1;
    opts.cullMode = cullMode;
    opts.frontWinding = frontWinding;
    opts.depthWrite = 1;
    opts.depthCompare = kBxG3DDepthLess;
    return brixG3DRenderPipelineCreate(pointer, source, vertexFunction, nullptr, &opts);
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

extern "C" uint64_t brixG3DComputePipelineCreate(
    void* pointer,
    const char* source,
    const char* computeFunction
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || !source || !computeFunction) {
        return 0;
    }
    @autoreleasepool {
        NSError* error = nil;
        id<MTLLibrary> library = libraryForSource(dev, source);
        if (!library) {
            return 0;
        }
        id<MTLFunction> fn = [library newFunctionWithName:[NSString stringWithUTF8String:computeFunction]];
        if (!fn) {
            dev->lastError = "Missing compute shader function";
            return 0;
        }
        id<MTLComputePipelineState> pipeline = [dev->device newComputePipelineStateWithFunction:fn error:&error];
        if (!pipeline) {
            dev->lastError = error ? std::string(error.localizedDescription.UTF8String) : "Metal compute pipeline creation failed";
            return 0;
        }
        uint32_t index = 0;
        if (!dev->freeComputePipelines.empty()) {
            index = dev->freeComputePipelines.back();
            dev->freeComputePipelines.pop_back();
        } else {
            index = static_cast<uint32_t>(dev->computePipelines.size());
            dev->computePipelines.emplace_back();
        }
        ComputePipelineSlot& slot = dev->computePipelines[index];
        slot.pipeline = pipeline;
        slot.live = true;
        dev->statLiveComputePipelines += 1;
        dev->lastError.clear();
        return packHandle(index, slot.generation);
    }
}

extern "C" void brixG3DComputePipelineRelease(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    ComputePipelineSlot* slot = lookupComputePipeline(dev, index, generation);
    if (!slot) {
        return;
    }
    @autoreleasepool {
        slot->pipeline = nil;
        slot->live = false;
        slot->generation = nextGeneration(slot->generation);
        dev->freeComputePipelines.push_back(index);
        dev->statLiveComputePipelines -= 1;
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

extern "C" bool brixG3DBufferRead(
    void* pointer,
    uint32_t index,
    uint32_t generation,
    uint64_t offset,
    void* outData,
    uint64_t byteLength
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    BufferSlot* slot = lookupBuffer(dev, index, generation);
    if (!slot || !outData || byteLength == 0 || offset > slot->byteLength || byteLength > slot->byteLength - offset) {
        return false;
    }
    const uint8_t* contents = static_cast<const uint8_t*>(slot->buffer.contents);
    if (!contents) {
        return false;
    }
    memcpy(outData, contents + offset, static_cast<size_t>(byteLength));
    return true;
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

extern "C" uint64_t brixG3DTextureCreate(
    void* pointer,
    uint32_t width,
    uint32_t height,
    uint32_t arrayLength,
    uint32_t mipLevels,
    uint8_t pixelFormat,
    uint8_t sampleCount,
    uint8_t usage,
    uint8_t storageMode
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || width == 0 || height == 0) {
        return 0;
    }
    const MTLPixelFormat mtlFormat = mapPixelFormat(pixelFormat);
    if (mtlFormat == MTLPixelFormatInvalid) {
        dev->lastError = "Invalid texture pixel format";
        return 0;
    }
    const uint32_t layers = arrayLength == 0 ? 1u : arrayLength;
    const uint8_t resolvedSamples = resolveSampleCount(dev->device, sampleCount);
    uint32_t maxMipDim = std::max(width, height);
    uint32_t maxMips = 1;
    while (maxMipDim > 1) {
        maxMipDim >>= 1;
        maxMips += 1;
    }
    uint32_t resolvedMips = mipLevels == 0 ? 1u : std::min(mipLevels, maxMips);
    if (resolvedSamples > 1) {
        resolvedMips = 1;
    }
    @autoreleasepool {
        MTLTextureDescriptor* desc = [[MTLTextureDescriptor alloc] init];
        if (resolvedSamples > 1) {
            desc.textureType = layers > 1 ? MTLTextureType2DMultisampleArray : MTLTextureType2DMultisample;
        } else {
            desc.textureType = layers > 1 ? MTLTextureType2DArray : MTLTextureType2D;
        }
        desc.pixelFormat = mtlFormat;
        desc.width = width;
        desc.height = height;
        desc.arrayLength = layers;
        desc.mipmapLevelCount = resolvedMips;
        desc.sampleCount = static_cast<NSUInteger>(resolvedSamples);
        const MTLStorageMode resolvedStorage = mapTextureStorageMode(dev->device, storageMode);
        desc.storageMode = resolvedStorage;
        MTLTextureUsage resolvedUsage = mapTextureUsage(usage);
        if (resolvedStorage == MTLStorageModeMemoryless) {
            resolvedUsage = MTLTextureUsageRenderTarget;
        } else if (resolvedUsage == MTLTextureUsageUnknown) {
            resolvedUsage = MTLTextureUsageShaderRead;
        }
        desc.usage = resolvedUsage;

        id<MTLTexture> texture = [dev->device newTextureWithDescriptor:desc];
        if (!texture) {
            dev->lastError = "Unable to allocate Metal texture";
            return 0;
        }
        const uint8_t actualStorage = resolvedStorage == MTLStorageModeMemoryless
            ? kBxG3DTextureMemoryless
            : (resolvedStorage == MTLStorageModeShared ? kBxG3DTextureShared : kBxG3DTexturePrivate);
        return storeTextureSlot(
            dev,
            texture,
            nullptr,
            width,
            height,
            layers,
            resolvedMips,
            pixelFormat,
            resolvedSamples,
            actualStorage
        );
    }
}

extern "C" uint64_t brixG3DTextureCreateWithSurface(void* pointer, void* ioSurface) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(ioSurface);
    if (!dev || !dev->device || !surface) {
        return 0;
    }
    @autoreleasepool {
        MTLPixelFormat mtlFormat = MTLPixelFormatInvalid;
        uint8_t bxFormat = kBxG3DFormatNone;
        if (!pixelFormatForIOSurface(surface, &mtlFormat, &bxFormat)) {
            dev->lastError = "Unsupported IOSurface pixel format";
            return 0;
        }
        const NSUInteger width = IOSurfaceGetWidth(surface);
        const NSUInteger height = IOSurfaceGetHeight(surface);
        if (width == 0 || height == 0) {
            dev->lastError = "IOSurface has zero extent";
            return 0;
        }
        MTLTextureDescriptor* desc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:mtlFormat
                                         width:width
                                        height:height
                                     mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModeShared;
        id<MTLTexture> texture = [dev->device newTextureWithDescriptor:desc iosurface:surface plane:0];
        if (!texture) {
            dev->lastError = "Unable to wrap IOSurface as Metal texture";
            return 0;
        }
        return storeTextureSlot(
            dev,
            texture,
            surface,
            static_cast<uint32_t>(width),
            static_cast<uint32_t>(height),
            1,
            1,
            bxFormat,
            1,
            kBxG3DTextureShared
        );
    }
}

extern "C" bool brixG3DTextureUpload(
    void* pointer,
    uint32_t index,
    uint32_t generation,
    uint32_t mipLevel,
    uint32_t slice,
    const void* data,
    uint64_t bytesPerRow
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TextureSlot* slot = lookupTexture(dev, index, generation);
    if (!slot || !data) {
        return false;
    }
    if (slot->storageMode == kBxG3DTextureMemoryless || slot->sampleCount > 1) {
        dev->lastError = "Cannot upload CPU data to memoryless or multisample texture";
        return false;
    }
    if (mipLevel >= slot->mipLevels || slice >= slot->arrayLength) {
        dev->lastError = "Texture upload mip level or slice out of range";
        return false;
    }
    const uint32_t bpp = bytesPerPixelForFormat(slot->pixelFormat);
    if (bpp == 0) {
        dev->lastError = "Unsupported pixel format for texture upload";
        return false;
    }
    const uint32_t mipW = std::max<uint32_t>(1u, slot->width >> mipLevel);
    const uint32_t mipH = std::max<uint32_t>(1u, slot->height >> mipLevel);
    const uint64_t rowBytes = bytesPerRow > 0 ? bytesPerRow : static_cast<uint64_t>(mipW) * bpp;
    const uint64_t imageBytes = rowBytes * mipH;

    if (dev->sync && slot->lastSubmittedFrameId > dev->sync->completedFrameAtomic.load(std::memory_order_acquire)) {
        brixG3DWaitForFrame(pointer, slot->lastSubmittedFrameId);
    }

    @autoreleasepool {
        if (slot->storageMode == kBxG3DTextureShared) {
            const MTLRegion region = MTLRegionMake2D(0, 0, mipW, mipH);
            [slot->texture replaceRegion:region
                             mipmapLevel:mipLevel
                                   slice:slice
                               withBytes:data
                             bytesPerRow:static_cast<NSUInteger>(rowBytes)
                           bytesPerImage:static_cast<NSUInteger>(imageBytes)];
            dev->statUploadBytes += static_cast<int64_t>(imageBytes);
            return true;
        }
        id<MTLBuffer> staging = [dev->device newBufferWithBytes:data
                                                         length:static_cast<NSUInteger>(imageBytes)
                                                        options:MTLResourceStorageModeShared];
        if (!staging) {
            dev->lastError = "Unable to allocate texture upload staging buffer";
            return false;
        }
        id<MTLCommandBuffer> cb = nextCommandBuffer(dev);
        if (!cb) {
            dev->lastError = "Unable to allocate command buffer for texture upload";
            return false;
        }
        if (dev->frameEvent != nil && dev->lastMainEventValue > 0) {
            [cb encodeWaitForEvent:dev->frameEvent value:dev->lastMainEventValue];
        }
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        if (!blit) {
            dev->lastError = "Unable to create blit encoder for texture upload";
            return false;
        }
        [blit copyFromBuffer:staging
                sourceOffset:0
           sourceBytesPerRow:static_cast<NSUInteger>(rowBytes)
         sourceBytesPerImage:static_cast<NSUInteger>(imageBytes)
                  sourceSize:MTLSizeMake(mipW, mipH, 1)
                   toTexture:slot->texture
            destinationSlice:slice
            destinationLevel:mipLevel
           destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        if (dev->frameEvent != nil) {
            dev->lastMainEventValue += 1;
            [cb encodeSignalEvent:dev->frameEvent value:dev->lastMainEventValue];
        }
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status == MTLCommandBufferStatusError) {
            NSError* err = cb.error;
            dev->lastError = err ? std::string(err.localizedDescription.UTF8String) : "Metal texture upload blit failed";
            return false;
        }
        dev->statUploadBytes += static_cast<int64_t>(imageBytes);
        return true;
    }
}

extern "C" uint8_t brixG3DTexturePixelFormat(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TextureSlot* slot = lookupTexture(dev, index, generation);
    return slot ? slot->pixelFormat : kBxG3DFormatNone;
}

extern "C" uint8_t brixG3DTextureSampleCount(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TextureSlot* slot = lookupTexture(dev, index, generation);
    return slot ? slot->sampleCount : 0;
}

extern "C" void brixG3DTextureRelease(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TextureSlot* slot = lookupTexture(dev, index, generation);
    if (!slot) {
        return;
    }
    @autoreleasepool {
        if (slot->surface) {
            CFRelease(slot->surface);
            slot->surface = nullptr;
        }
        slot->texture = nil;
        slot->width = 0;
        slot->height = 0;
        slot->arrayLength = 1;
        slot->mipLevels = 1;
        slot->pixelFormat = kBxG3DFormatNone;
        slot->sampleCount = 1;
        slot->storageMode = kBxG3DTexturePrivate;
        slot->lastSubmittedFrameId = 0;
        slot->live = false;
        slot->generation = nextGeneration(slot->generation);
        dev->freeTextures.push_back(index);
        dev->statLiveTextures -= 1;
    }
}

extern "C" uint64_t brixG3DTargetCreate(
    void* pointer,
    uint32_t width,
    uint32_t height,
    uint8_t pixelFormat,
    uint8_t sampleCount,
    uint8_t colorSpace
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || width == 0 || height == 0) {
        return 0;
    }
    const MTLPixelFormat mtlFormat = mapPixelFormat(pixelFormat);
    if (mtlFormat == MTLPixelFormatInvalid || mtlFormat == MTLPixelFormatDepth32Float) {
        dev->lastError = "Unsupported offscreen target pixel format";
        return 0;
    }
    @autoreleasepool {
        const uint8_t resolvedSamples = resolveSampleCount(dev->device, sampleCount);
        MTLTextureDescriptor* colorDesc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:mtlFormat
                                         width:width
                                        height:height
                                     mipmapped:NO];
        colorDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        colorDesc.storageMode = MTLStorageModeShared;
        id<MTLTexture> colorTexture = [dev->device newTextureWithDescriptor:colorDesc];
        if (!colorTexture) {
            dev->lastError = "Unable to allocate offscreen Metal target color texture";
            return 0;
        }

        id<MTLTexture> msaaColorTexture = nil;
        if (resolvedSamples > 1) {
            MTLTextureDescriptor* msaaDesc = [[MTLTextureDescriptor alloc] init];
            msaaDesc.textureType = MTLTextureType2DMultisample;
            msaaDesc.pixelFormat = mtlFormat;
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
        slot.surface = nullptr;
        slot.colorTexture = colorTexture;
        slot.msaaColorTexture = msaaColorTexture;
        slot.depthTexture = depthTexture;
        slot.width = width;
        slot.height = height;
        slot.sampleCount = resolvedSamples;
        slot.pixelFormat = pixelFormat;
        slot.colorSpace = colorSpace <= kBxG3DColorSpaceLinearDisplayP3 ? colorSpace : kBxG3DColorSpaceSRGB;
        slot.lastSubmittedFrameId = 0;
        slot.live = true;
        dev->statLiveTargets += 1;
        return packHandle(index, slot.generation);
    }
}

extern "C" uint64_t brixG3DTargetCreateWithSurface(void* pointer, void* ioSurface, uint8_t sampleCount) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(ioSurface);
    if (!dev || !dev->device || !surface) {
        return 0;
    }
    @autoreleasepool {
        MTLPixelFormat mtlFormat = MTLPixelFormatInvalid;
        uint8_t bxFormat = kBxG3DFormatNone;
        if (!pixelFormatForIOSurface(surface, &mtlFormat, &bxFormat)) {
            dev->lastError = "Target IOSurface pixel format is not supported";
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
            texture2DDescriptorWithPixelFormat:mtlFormat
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
            msaaDesc.pixelFormat = mtlFormat;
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
        slot.pixelFormat = bxFormat;
        slot.colorSpace = colorSpaceForIOSurface(surface);
        slot.lastSubmittedFrameId = 0;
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

extern "C" uint8_t brixG3DTargetPixelFormat(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TargetSlot* slot = lookupTarget(dev, index, generation);
    return slot ? slot->pixelFormat : kBxG3DFormatNone;
}

extern "C" uint8_t brixG3DTargetColorSpace(void* pointer, uint32_t index, uint32_t generation) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TargetSlot* slot = lookupTarget(dev, index, generation);
    return slot ? slot->colorSpace : kBxG3DColorSpaceSRGB;
}

extern "C" bool brixG3DTargetReadbackRGBA32F(
    void* pointer,
    uint32_t index,
    uint32_t generation,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height,
    float* outRGBA
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TargetSlot* slot = lookupTarget(dev, index, generation);
    if (!slot || !slot->colorTexture) {
        return false;
    }
    if (dev->sync && slot->lastSubmittedFrameId > dev->sync->completedFrameAtomic.load(std::memory_order_acquire)) {
        brixG3DWaitForFrame(pointer, slot->lastSubmittedFrameId);
    }
    return readbackMTLTextureRGBA32F(
        dev,
        slot->colorTexture,
        slot->pixelFormat,
        slot->width,
        slot->height,
        x,
        y,
        width,
        height,
        outRGBA
    );
}

extern "C" bool brixG3DTextureReadbackRGBA32F(
    void* pointer,
    uint32_t index,
    uint32_t generation,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height,
    float* outRGBA
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    TextureSlot* slot = lookupTexture(dev, index, generation);
    if (!slot || !slot->texture || slot->sampleCount > 1 || slot->storageMode == kBxG3DTextureMemoryless) {
        return false;
    }
    if (dev->sync && slot->lastSubmittedFrameId > dev->sync->completedFrameAtomic.load(std::memory_order_acquire)) {
        brixG3DWaitForFrame(pointer, slot->lastSubmittedFrameId);
    }
    return readbackMTLTextureRGBA32F(
        dev,
        slot->texture,
        slot->pixelFormat,
        slot->width,
        slot->height,
        x,
        y,
        width,
        height,
        outRGBA
    );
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
        slot->pixelFormat = kBxG3DFormatBGRA8Unorm;
        slot->colorSpace = kBxG3DColorSpaceSRGB;
        slot->lastSubmittedFrameId = 0;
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
        std::memset(out, 0, sizeof(BxG3DLastTimings));
        return;
    }
    std::lock_guard<std::mutex> lock(dev->sync->mutex);
    out->gpuNanos = dev->sync->lastGPUNanos;
    out->splitGpuNanos = dev->sync->lastSplitGPUNanos;
    out->gpuPacingNanos = dev->sync->lastGPUPacingNanos;
    out->sceneGpuNanos = dev->sync->lastSectionNanos[kBxG3DSectionScene];
    out->ambientOcclusionGpuNanos = dev->sync->lastSectionNanos[kBxG3DSectionAmbientOcclusion];
    out->antialiasingGpuNanos = dev->sync->lastSectionNanos[kBxG3DSectionAntialiasing];
    out->depthOfFieldGpuNanos = dev->sync->lastSectionNanos[kBxG3DSectionDepthOfField];
    out->bloomGpuNanos = dev->sync->lastSectionNanos[kBxG3DSectionBloom];
    out->displayGpuNanos = dev->sync->lastSectionNanos[kBxG3DSectionDisplay];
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

extern "C" uint64_t brixG3DDrainProbeFrames(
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
    const uint64_t count = std::min<uint64_t>(maxCount, dev->sync->probeRingCount);
    for (uint64_t i = 0; i < count; ++i) {
        out[i] = dev->sync->probeRing[dev->sync->probeRingRead];
        dev->sync->probeRingRead = (dev->sync->probeRingRead + 1) % kCompletedRingCapacity;
        dev->sync->probeRingCount -= 1;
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
        SectionTimings emptySections;
        std::lock_guard<std::mutex> lock(dev->sync->mutex);
        recordCompletedFrameLocked(*dev->sync, frameId, slot, 0.0, 0.0, 0.0, 0.0, false, emptySections, 0ull, false, "");
        return frameId;
    }

    id<MTLCounterSampleBuffer> slotCounters =
        (dev->supportsCounterSampling && dev->counterSamplingEnabled)
            ? dev->counterBuffers[slot]
            : nil;
    uint32_t sampleCursor = 0;
    std::vector<PassSampleRecord> passSamples;
    uint64_t encodedSectionMask = 0;

    std::shared_ptr<FrameCompletion> fc;
    if (!waitUntilCompleted) {
        fc = std::make_shared<FrameCompletion>();
        fc->sync = dev->sync;
        fc->device = dev->device;
        fc->counterBuffer = slotCounters;
        fc->calHostNs0 = dev->calHostNs0;
        fc->calGpuTs0 = dev->calGpuTs0;
        fc->frameId = frameId;
        fc->slotIndex = slot;
    }

    @autoreleasepool {
        const uint64_t encodeStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const BxG3DCommand* commands = static_cast<const BxG3DCommand*>(commandsPointer);
        id<MTLCommandBuffer> commandBuffer = nil;
        id<MTLCommandBuffer> splitBuffer = nil;
        id<MTLRenderCommandEncoder> encoder = nil;
        id<MTLComputeCommandEncoder> computeEncoder = nil;
        id<MTLComputePipelineState> activeComputePipeline = nil;
        bool frameEventWaited = false;
        bool mainPassEncoded = false;

        auto endActiveEncoders = [&]() {
            if (encoder) {
                [encoder endEncoding];
                encoder = nil;
            }
            if (computeEncoder) {
                [computeEncoder endEncoding];
                computeEncoder = nil;
                activeComputePipeline = nil;
            }
        };

        auto ensureCommandBuffer = [&]() -> bool {
            if (!commandBuffer) {
                commandBuffer = nextCommandBuffer(dev);
                if (!commandBuffer) {
                    dev->lastError = "Unable to allocate Metal command buffer";
                    return false;
                }
                if (!waitUntilCompleted && !frameEventWaited && dev->frameEvent != nil && dev->lastMainEventValue > 0) {
                    [commandBuffer encodeWaitForEvent:dev->frameEvent value:dev->lastMainEventValue];
                    frameEventWaited = true;
                }
            }
            return true;
        };

        auto attachRenderCounters = [&](MTLRenderPassDescriptor* pass, uint8_t section) {
            if (slotCounters != nil && sampleCursor + 4 <= kMaxCounterSamplesPerFrame) {
                MTLRenderPassSampleBufferAttachmentDescriptor* sb = pass.sampleBufferAttachments[0];
                sb.sampleBuffer = slotCounters;
                sb.startOfVertexSampleIndex = sampleCursor;
                sb.endOfVertexSampleIndex = sampleCursor + 1;
                sb.startOfFragmentSampleIndex = sampleCursor + 2;
                sb.endOfFragmentSampleIndex = sampleCursor + 3;
                passSamples.emplace_back(section, static_cast<uint16_t>(sampleCursor), static_cast<uint16_t>(4));
                sampleCursor += 4;
            }
        };

        auto attachComputeCounters = [&](MTLComputePassDescriptor* pass, uint8_t section) {
            if (slotCounters != nil && sampleCursor + 2 <= kMaxCounterSamplesPerFrame) {
                MTLComputePassSampleBufferAttachmentDescriptor* sb = pass.sampleBufferAttachments[0];
                sb.sampleBuffer = slotCounters;
                sb.startOfEncoderSampleIndex = sampleCursor;
                sb.endOfEncoderSampleIndex = sampleCursor + 1;
                passSamples.emplace_back(section, static_cast<uint16_t>(sampleCursor), static_cast<uint16_t>(2));
                sampleCursor += 2;
            }
        };

        auto retainTextureInFlight = [&](TextureSlot* tex) {
            if (!tex) {
                return;
            }
            const bool firstUse = tex->lastSubmittedFrameId != frameId;
            tex->lastSubmittedFrameId = frameId;
            if (!waitUntilCompleted && fc && firstUse) {
                std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                if (tex->texture != nil) {
                    fc->retainedTextures.push_back(tex->texture);
                }
                if (tex->surface != nullptr) {
                    CFRetain(tex->surface);
                    fc->retainedSurfaces.push_back(tex->surface);
                }
            }
        };

        auto retainTargetInFlight = [&](TargetSlot* target) {
            if (!target) {
                return;
            }
            const bool firstUse = target->lastSubmittedFrameId != frameId;
            target->lastSubmittedFrameId = frameId;
            if (!waitUntilCompleted && fc && firstUse) {
                std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                if (target->colorTexture != nil) {
                    fc->retainedTextures.push_back(target->colorTexture);
                }
                if (target->msaaColorTexture != nil) {
                    fc->retainedTextures.push_back(target->msaaColorTexture);
                }
                if (target->depthTexture != nil) {
                    fc->retainedTextures.push_back(target->depthTexture);
                }
                if (target->surface != nullptr) {
                    CFRetain(target->surface);
                    fc->retainedSurfaces.push_back(target->surface);
                }
            }
        };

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
            endActiveEncoders();
            SectionTimings emptySections;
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
                    std::vector<id<MTLTexture>> texturesToRelease;
                    std::vector<IOSurfaceRef> surfacesToRelease;
                    {
                        std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                        arenasToUnpin.swap(fc->pinnedArenas);
                        texturesToRelease.swap(fc->retainedTextures);
                        surfacesToRelease.swap(fc->retainedSurfaces);
                    }
                    unpinFrameArenas(arenasToUnpin);
                    releaseRetainedResources(texturesToRelease, surfacesToRelease);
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
                        emptySections,
                        0ull,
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
                    emptySections,
                    0ull,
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
                    endActiveEncoders();
                    TargetSlot* target = lookupTarget(dev, cmd.index0, cmd.gen0);
                    if (!target) {
                        dev->lastError = "Invalid render target handle";
                        return failEncode();
                    }
                    if (!ensureCommandBuffer()) {
                        return failEncode();
                    }
                    retainTargetInFlight(target);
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
                    encodedSectionMask |= (1ull << kBxG3DSectionScene);
                    attachRenderCounters(pass, kBxG3DSectionScene);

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
                case kBxG3DCmdBeginRenderPass: {
                    endActiveEncoders();
                    const BxG3DRenderPassDesc* desc =
                        reinterpret_cast<const BxG3DRenderPassDesc*>(static_cast<uintptr_t>(cmd.offset0));
                    if (!desc) {
                        dev->lastError = "Null render pass descriptor";
                        return failEncode();
                    }
                    if (!ensureCommandBuffer()) {
                        return failEncode();
                    }
                    mainPassEncoded = true;
                    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    const BxG3DColorAttachmentDesc* colorDescs[4] = {
                        &desc->color0,
                        &desc->color1,
                        &desc->color2,
                        &desc->color3,
                    };
                    const uint32_t colorCount = std::min<uint32_t>(desc->colorAttachmentCount, kBxG3DMaxColorAttachments);
                    uint32_t inferredW = 0;
                    uint32_t inferredH = 0;
                    for (uint32_t c = 0; c < colorCount; ++c) {
                        const BxG3DColorAttachmentDesc& ca = *colorDescs[c];
                        id<MTLTexture> mainTex = nil;
                        uint32_t texW = 0;
                        uint32_t texH = 0;
                        if ((ca.flags & kBxG3DAttachmentUseTargetColor) != 0) {
                            TargetSlot* target = lookupTarget(dev, ca.textureIndex, ca.textureGen);
                            if (!target) {
                                dev->lastError = "Invalid target handle in render pass color attachment";
                                return failEncode();
                            }
                            retainTargetInFlight(target);
                            mainTex = target->colorTexture;
                            texW = target->width;
                            texH = target->height;
                        } else {
                            TextureSlot* tex = lookupTexture(dev, ca.textureIndex, ca.textureGen);
                            if (!tex) {
                                dev->lastError = "Invalid texture handle in render pass color attachment";
                                return failEncode();
                            }
                            retainTextureInFlight(tex);
                            mainTex = tex->texture;
                            texW = tex->width;
                            texH = tex->height;
                        }
                        if (inferredW == 0 && texW > 0 && texH > 0) {
                            inferredW = std::max<uint32_t>(1u, texW >> ca.mipLevel);
                            inferredH = std::max<uint32_t>(1u, texH >> ca.mipLevel);
                        }
                        MTLRenderPassColorAttachmentDescriptor* dst = pass.colorAttachments[c];
                        dst.texture = mainTex;
                        dst.level = ca.mipLevel;
                        dst.slice = ca.slice;
                        dst.loadAction = mapLoadAction(ca.loadAction);
                        dst.storeAction = mapStoreAction(ca.storeAction);
                        dst.clearColor = MTLClearColorMake(
                            static_cast<double>(ca.clearR),
                            static_cast<double>(ca.clearG),
                            static_cast<double>(ca.clearB),
                            static_cast<double>(ca.clearA)
                        );
                        if (ca.resolveIndex != 0) {
                            id<MTLTexture> resolveTex = nil;
                            if ((ca.flags & kBxG3DAttachmentResolveToTargetColor) != 0) {
                                TargetSlot* rtarget = lookupTarget(dev, ca.resolveIndex, ca.resolveGen);
                                if (!rtarget) {
                                    dev->lastError = "Invalid target handle in color resolve attachment";
                                    return failEncode();
                                }
                                retainTargetInFlight(rtarget);
                                resolveTex = rtarget->colorTexture;
                            } else {
                                TextureSlot* rtex = lookupTexture(dev, ca.resolveIndex, ca.resolveGen);
                                if (!rtex) {
                                    dev->lastError = "Invalid texture handle in color resolve attachment";
                                    return failEncode();
                                }
                                retainTextureInFlight(rtex);
                                resolveTex = rtex->texture;
                            }
                            dst.resolveTexture = resolveTex;
                        }
                    }
                    if (desc->depth.textureIndex != 0) {
                        const BxG3DDepthAttachmentDesc& da = desc->depth;
                        TextureSlot* dtex = lookupTexture(dev, da.textureIndex, da.textureGen);
                        if (!dtex) {
                            dev->lastError = "Invalid texture handle in render pass depth attachment";
                            return failEncode();
                        }
                        retainTextureInFlight(dtex);
                        if (inferredW == 0 && dtex->width > 0 && dtex->height > 0) {
                            inferredW = std::max<uint32_t>(1u, dtex->width >> da.mipLevel);
                            inferredH = std::max<uint32_t>(1u, dtex->height >> da.mipLevel);
                        }
                        pass.depthAttachment.texture = dtex->texture;
                        pass.depthAttachment.level = da.mipLevel;
                        pass.depthAttachment.slice = da.slice;
                        pass.depthAttachment.loadAction = mapLoadAction(da.loadAction);
                        pass.depthAttachment.storeAction = mapStoreAction(da.storeAction);
                        pass.depthAttachment.clearDepth = static_cast<double>(da.clearDepth);
                        if (da.resolveIndex != 0) {
                            TextureSlot* rtex = lookupTexture(dev, da.resolveIndex, da.resolveGen);
                            if (!rtex) {
                                dev->lastError = "Invalid texture handle in depth resolve attachment";
                                return failEncode();
                            }
                            retainTextureInFlight(rtex);
                            pass.depthAttachment.resolveTexture = rtex->texture;
                            pass.depthAttachment.depthResolveFilter = mapDepthResolveFilter(dev, da.resolveFilter);
                        }
                    }
                    const uint32_t passW = desc->width > 0 ? desc->width : inferredW;
                    const uint32_t passH = desc->height > 0 ? desc->height : inferredH;
                    if (passW == 0 || passH == 0) {
                        dev->lastError = "Render pass has zero extent";
                        return failEncode();
                    }
                    const uint8_t section = desc->section < kBxG3DSectionCount
                        ? static_cast<uint8_t>(desc->section)
                        : static_cast<uint8_t>(kBxG3DSectionScene);
                    encodedSectionMask |= (1ull << section);
                    attachRenderCounters(pass, section);

                    encoder = [commandBuffer renderCommandEncoderWithDescriptor:pass];
                    if (!encoder) {
                        dev->lastError = "Unable to create Metal render command encoder";
                        return failEncode();
                    }
                    MTLViewport viewport;
                    viewport.originX = 0.0;
                    viewport.originY = 0.0;
                    viewport.width = static_cast<double>(passW);
                    viewport.height = static_cast<double>(passH);
                    viewport.znear = 0.0;
                    viewport.zfar = 1.0;
                    [encoder setViewport:viewport];
                    MTLScissorRect scissor;
                    scissor.x = 0;
                    scissor.y = 0;
                    scissor.width = passW;
                    scissor.height = passH;
                    [encoder setScissorRect:scissor];
                    if ((desc->flags & 1u) != 0) {
                        [encoder setDepthClipMode:MTLDepthClipModeClamp];
                    }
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
                case kBxG3DCmdSetVertexTexture: {
                    if (!encoder) {
                        break;
                    }
                    if (cmd.index1 == kBxG3DTextureBindTargetColor) {
                        TargetSlot* target = lookupTarget(dev, cmd.index0, cmd.gen0);
                        if (!target) {
                            dev->lastError = "Invalid target handle for vertex texture binding";
                            return failEncode();
                        }
                        retainTargetInFlight(target);
                        [encoder setVertexTexture:target->colorTexture atIndex:static_cast<NSUInteger>(cmd.flags)];
                    } else {
                        TextureSlot* tex = lookupTexture(dev, cmd.index0, cmd.gen0);
                        if (!tex) {
                            dev->lastError = "Invalid vertex texture handle";
                            return failEncode();
                        }
                        retainTextureInFlight(tex);
                        [encoder setVertexTexture:tex->texture atIndex:static_cast<NSUInteger>(cmd.flags)];
                    }
                    break;
                }
                case kBxG3DCmdSetFragmentTexture: {
                    if (!encoder) {
                        break;
                    }
                    if (cmd.index1 == kBxG3DTextureBindTargetColor) {
                        TargetSlot* target = lookupTarget(dev, cmd.index0, cmd.gen0);
                        if (!target) {
                            dev->lastError = "Invalid target handle for fragment texture binding";
                            return failEncode();
                        }
                        retainTargetInFlight(target);
                        [encoder setFragmentTexture:target->colorTexture atIndex:static_cast<NSUInteger>(cmd.flags)];
                    } else {
                        TextureSlot* tex = lookupTexture(dev, cmd.index0, cmd.gen0);
                        if (!tex) {
                            dev->lastError = "Invalid fragment texture handle";
                            return failEncode();
                        }
                        retainTextureInFlight(tex);
                        [encoder setFragmentTexture:tex->texture atIndex:static_cast<NSUInteger>(cmd.flags)];
                    }
                    break;
                }
                case kBxG3DCmdSetViewport: {
                    if (!encoder) {
                        break;
                    }
                    MTLViewport viewport;
                    viewport.originX = static_cast<double>(cmd.clear0);
                    viewport.originY = static_cast<double>(cmd.clear1);
                    viewport.width = static_cast<double>(cmd.clear2);
                    viewport.height = static_cast<double>(cmd.clear3);
                    viewport.znear = 0.0;
                    viewport.zfar = 1.0;
                    [encoder setViewport:viewport];
                    break;
                }
                case kBxG3DCmdSetScissor: {
                    if (!encoder) {
                        break;
                    }
                    MTLScissorRect scissor;
                    scissor.x = cmd.index0;
                    scissor.y = cmd.gen0;
                    scissor.width = cmd.index1;
                    scissor.height = cmd.gen1;
                    [encoder setScissorRect:scissor];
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
                case kBxG3DCmdBeginComputePass: {
                    endActiveEncoders();
                    if (!ensureCommandBuffer()) {
                        return failEncode();
                    }
                    mainPassEncoded = true;
                    MTLComputePassDescriptor* pass = [MTLComputePassDescriptor computePassDescriptor];
                    pass.dispatchType = MTLDispatchTypeSerial;
                    const uint8_t section = cmd.flags < kBxG3DSectionCount
                        ? static_cast<uint8_t>(cmd.flags)
                        : static_cast<uint8_t>(kBxG3DSectionScene);
                    encodedSectionMask |= (1ull << section);
                    attachComputeCounters(pass, section);
                    computeEncoder = [commandBuffer computeCommandEncoderWithDescriptor:pass];
                    if (!computeEncoder) {
                        dev->lastError = "Unable to create Metal compute command encoder";
                        return failEncode();
                    }
                    activeComputePipeline = nil;
                    break;
                }
                case kBxG3DCmdSetComputePipeline: {
                    if (!computeEncoder) {
                        break;
                    }
                    ComputePipelineSlot* pipe = lookupComputePipeline(dev, cmd.index0, cmd.gen0);
                    if (!pipe) {
                        dev->lastError = "Invalid compute pipeline handle";
                        return failEncode();
                    }
                    [computeEncoder setComputePipelineState:pipe->pipeline];
                    activeComputePipeline = pipe->pipeline;
                    break;
                }
                case kBxG3DCmdSetComputeBuffer: {
                    if (!computeEncoder) {
                        break;
                    }
                    BufferSlot* bufSlot = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    if (!bufSlot) {
                        dev->lastError = "Invalid compute buffer handle";
                        return failEncode();
                    }
                    if (!pinBufferArena(bufSlot)) {
                        return failEncode();
                    }
                    [computeEncoder setBuffer:bufSlot->buffer
                                       offset:static_cast<NSUInteger>(cmd.offset0)
                                      atIndex:static_cast<NSUInteger>(cmd.flags)];
                    break;
                }
                case kBxG3DCmdSetComputeTexture: {
                    if (!computeEncoder) {
                        break;
                    }
                    if (cmd.index1 == kBxG3DTextureBindTargetColor) {
                        TargetSlot* target = lookupTarget(dev, cmd.index0, cmd.gen0);
                        if (!target) {
                            dev->lastError = "Invalid target handle for compute texture binding";
                            return failEncode();
                        }
                        retainTargetInFlight(target);
                        [computeEncoder setTexture:target->colorTexture atIndex:static_cast<NSUInteger>(cmd.flags)];
                    } else {
                        TextureSlot* tex = lookupTexture(dev, cmd.index0, cmd.gen0);
                        if (!tex) {
                            dev->lastError = "Invalid compute texture handle";
                            return failEncode();
                        }
                        retainTextureInFlight(tex);
                        [computeEncoder setTexture:tex->texture atIndex:static_cast<NSUInteger>(cmd.flags)];
                    }
                    break;
                }
                case kBxG3DCmdDispatchThreads: {
                    if (!computeEncoder || !activeComputePipeline || cmd.offset0 == 0 || cmd.offset1 == 0) {
                        break;
                    }
                    const NSUInteger gridW = static_cast<NSUInteger>(cmd.offset0);
                    const NSUInteger gridH = static_cast<NSUInteger>(cmd.offset1);
                    const NSUInteger gridD = cmd.count > 0 ? static_cast<NSUInteger>(cmd.count) : 1;
                    NSUInteger tgW = cmd.index0;
                    NSUInteger tgH = cmd.gen0;
                    NSUInteger tgD = cmd.index1;
                    if (tgW == 0) {
                        const NSUInteger execW = std::max<NSUInteger>(1, activeComputePipeline.threadExecutionWidth);
                        const NSUInteger maxThreads = std::max<NSUInteger>(1, activeComputePipeline.maxTotalThreadsPerThreadgroup);
                        if (gridH == 1 && gridD == 1) {
                            tgW = std::min<NSUInteger>(maxThreads, gridW);
                            tgH = 1;
                            tgD = 1;
                        } else {
                            tgW = std::min<NSUInteger>(execW, 16);
                            tgW = std::min<NSUInteger>(tgW, gridW);
                            if (tgW == 0) tgW = 1;
                            tgH = std::min<NSUInteger>(maxThreads / tgW, 16);
                            tgH = std::min<NSUInteger>(tgH, gridH);
                            if (tgH == 0) tgH = 1;
                            tgD = 1;
                        }
                    } else {
                        if (tgH == 0) tgH = 1;
                        if (tgD == 0) tgD = 1;
                    }
                    [computeEncoder dispatchThreads:MTLSizeMake(gridW, gridH, gridD)
                              threadsPerThreadgroup:MTLSizeMake(tgW, tgH, tgD)];
                    break;
                }
                case kBxG3DCmdEndComputePass: {
                    if (computeEncoder) {
                        [computeEncoder endEncoding];
                        computeEncoder = nil;
                        activeComputePipeline = nil;
                    }
                    break;
                }
                case kBxG3DCmdBeginShadowPass: {
                    endActiveEncoders();
                    ShadowMapSlot* map = lookupShadowMap(dev, cmd.index0, cmd.gen0);
                    if (!map || cmd.flags >= map->layers) {
                        dev->lastError = "Invalid shadow map handle or layer";
                        return failEncode();
                    }
                    if (!ensureCommandBuffer()) {
                        return failEncode();
                    }
                    mainPassEncoded = true;
                    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.depthAttachment.texture = map->texture;
                    pass.depthAttachment.slice = cmd.flags;
                    pass.depthAttachment.loadAction = MTLLoadActionClear;
                    pass.depthAttachment.storeAction = MTLStoreActionStore;
                    pass.depthAttachment.clearDepth = 1.0;
                    encodedSectionMask |= (1ull << kBxG3DSectionShadow);
                    attachRenderCounters(pass, kBxG3DSectionShadow);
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
                    endActiveEncoders();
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

        endActiveEncoders();
        if (fc) {
            fc->sampleCount = sampleCursor;
            fc->passSamples = std::move(passSamples);
            fc->sectionMask = encodedSectionMask;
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
                std::vector<id<MTLTexture>> texturesToRelease;
                std::vector<IOSurfaceRef> surfacesToRelease;
                {
                    std::lock_guard<std::mutex> dataLock(fc->dataMutex);
                    arenasToUnpin.swap(fc->pinnedArenas);
                    texturesToRelease.swap(fc->retainedTextures);
                    surfacesToRelease.swap(fc->retainedSurfaces);
                }
                unpinFrameArenas(arenasToUnpin);
                releaseRetainedResources(texturesToRelease, surfacesToRelease);
            }
            dev->statLastEncodeNanos = static_cast<int64_t>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - encodeStart);
            SectionTimings emptySections;
            std::lock_guard<std::mutex> lock(dev->sync->mutex);
            recordCompletedFrameLocked(*dev->sync, frameId, slot, 0.0, 0.0, 0.0, 0.0, false, emptySections, 0ull, false, "");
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
            const int64_t totalGpuNanos = (mainEnd > totalStart && totalStart > 0.0)
                ? static_cast<int64_t>((mainEnd - totalStart) * 1e9)
                : 0;
            SectionTimings counterSections;
            if (!hadError && slotCounters != nil && sampleCursor > 0) {
                counterSections = resolveCounterSectionTimings(
                    dev->device,
                    slotCounters,
                    sampleCursor,
                    passSamples,
                    dev->calHostNs0,
                    dev->calGpuTs0,
                    totalGpuNanos
                );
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
                    counterSections,
                    encodedSectionMask,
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
