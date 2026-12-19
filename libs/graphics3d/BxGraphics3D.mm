#include "BxGraphics3D/BxGraphics3D.h"
#include "BxGraphics/BxGraphics.h"

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceRef.h>
#import <Metal/Metal.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <string>
#include <time.h>
#include <unistd.h>
#include <vector>

static_assert(sizeof(BxG3DCommand) == 64, "BxG3DCommand must stay 64 bytes");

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

struct BxG3DDevice {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    std::string cachedShaderSource;
    id<MTLLibrary> cachedShaderLibrary = nil;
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
    int64_t statLastGPUNanos = 0;
    int64_t statLastSplitGPUNanos = 0;
    int64_t statLiveShadowMaps = 0;

    BxG3DDevice() {
        buffers.emplace_back();
        pipelines.emplace_back();
        targets.emplace_back();
        shadowMaps.emplace_back();
    }
};

static id<MTLDevice> resolveMetalDevice() {
    void* shared = brixGraphicsMetalDevice();
    if (shared) {
        return (__bridge id<MTLDevice>)shared;
    }
    return MTLCreateSystemDefaultDevice();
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
    if (dev->cachedShaderLibrary != nil && dev->cachedShaderSource == source) {
        return dev->cachedShaderLibrary;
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
    dev->cachedShaderSource = source;
    dev->cachedShaderLibrary = library;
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
        return resolveMetalDevice() != nil;
    }
}

extern "C" void* brixG3DDeviceCreate(void) {
    @autoreleasepool {
        id<MTLDevice> mtlDevice = resolveMetalDevice();
        if (!mtlDevice) {
            return nullptr;
        }
        id<MTLCommandQueue> queue = [mtlDevice newCommandQueue];
        if (!queue) {
            return nullptr;
        }
        BxG3DDevice* dev = new BxG3DDevice();
        dev->device = mtlDevice;
        dev->queue = queue;
        return dev;
    }
}

extern "C" void brixG3DDeviceRelease(void* pointer) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev) {
        return;
    }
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
        dev->cachedShaderLibrary = nil;
        dev->cachedShaderSource.clear();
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
            return dev->statLastGPUNanos;
        case kBxG3DStatLastSplitGPUNanos:
            return dev->statLastSplitGPUNanos;
        case kBxG3DStatLiveShadowMaps:
            return dev->statLiveShadowMaps;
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
        BufferSlot& slot = dev->buffers[index];
        slot.buffer = buffer;
        slot.byteLength = allocLength;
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

extern "C" bool brixG3DExecute(
    void* pointer,
    const void* commandsPointer,
    uint64_t commandCount,
    bool waitUntilCompleted
) {
    BxG3DDevice* dev = static_cast<BxG3DDevice*>(pointer);
    if (!dev || !dev->device || !dev->queue) {
        return false;
    }
    if (commandCount == 0 || !commandsPointer) {
        return true;
    }
    @autoreleasepool {
        const uint64_t encodeStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const BxG3DCommand* commands = static_cast<const BxG3DCommand*>(commandsPointer);
        id<MTLCommandBuffer> commandBuffer = nil;
        id<MTLCommandBuffer> splitBuffer = nil;
        id<MTLRenderCommandEncoder> encoder = nil;

        for (uint64_t i = 0; i < commandCount; ++i) {
            const BxG3DCommand& cmd = commands[i];
            switch (cmd.kind) {
                case kBxG3DCmdUploadBuffer: {
                    BufferSlot* slot = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    const void* src = reinterpret_cast<const void*>(static_cast<uintptr_t>(cmd.offset1));
                    if (!slot || !src || cmd.count == 0) {
                        break;
                    }
                    if (cmd.offset0 > slot->byteLength || cmd.count > slot->byteLength - cmd.offset0) {
                        dev->lastError = "Buffer upload range exceeds buffer size";
                        if (encoder) {
                            [encoder endEncoding];
                        }
                        return false;
                    }
                    uint8_t* dst = static_cast<uint8_t*>(slot->buffer.contents);
                    if (!dst) {
                        dev->lastError = "Metal buffer has no CPU-accessible storage";
                        if (encoder) {
                            [encoder endEncoding];
                        }
                        return false;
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
                        return false;
                    }
                    if (!commandBuffer) {
                        commandBuffer = [dev->queue commandBuffer];
                        if (!commandBuffer) {
                            dev->lastError = "Unable to allocate Metal command buffer";
                            return false;
                        }
                    }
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
                        return false;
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
                        [encoder endEncoding];
                        return false;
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
                    BufferSlot* slot = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    if (!slot) {
                        dev->lastError = "Invalid vertex buffer handle";
                        [encoder endEncoding];
                        return false;
                    }
                    [encoder setVertexBuffer:slot->buffer
                                      offset:static_cast<NSUInteger>(cmd.offset0)
                                     atIndex:static_cast<NSUInteger>(cmd.flags)];
                    break;
                }
                case kBxG3DCmdSetFragmentBuffer: {
                    if (!encoder) {
                        break;
                    }
                    BufferSlot* slot = lookupBuffer(dev, cmd.index0, cmd.gen0);
                    if (!slot) {
                        dev->lastError = "Invalid fragment buffer handle";
                        [encoder endEncoding];
                        return false;
                    }
                    [encoder setFragmentBuffer:slot->buffer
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
                        [encoder endEncoding];
                        return false;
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
                        return false;
                    }
                    if (!commandBuffer) {
                        commandBuffer = [dev->queue commandBuffer];
                        if (!commandBuffer) {
                            dev->lastError = "Unable to allocate Metal command buffer";
                            return false;
                        }
                    }
                    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.depthAttachment.texture = map->texture;
                    pass.depthAttachment.slice = cmd.flags;
                    pass.depthAttachment.loadAction = MTLLoadActionClear;
                    pass.depthAttachment.storeAction = MTLStoreActionStore;
                    pass.depthAttachment.clearDepth = 1.0;
                    encoder = [commandBuffer renderCommandEncoderWithDescriptor:pass];
                    if (!encoder) {
                        dev->lastError = "Unable to create Metal shadow command encoder";
                        return false;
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
                        [encoder endEncoding];
                        return false;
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
            [commandBuffer commit];
        } else {
            commandBuffer = splitBuffer;
            splitBuffer = nil;
        }
        if (commandBuffer) {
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
                if (failed) {
                    NSError* err = failed.error;
                    dev->lastError = err ? std::string(err.localizedDescription.UTF8String) : "Metal command buffer failed";
                    return false;
                }
                const double startTime = splitBuffer ? splitBuffer.GPUStartTime : commandBuffer.GPUStartTime;
                const double gpuSeconds = commandBuffer.GPUEndTime - startTime;
                dev->statLastGPUNanos = gpuSeconds > 0.0 ? static_cast<int64_t>(gpuSeconds * 1e9) : 0;
                const double splitSeconds = splitBuffer ? splitBuffer.GPUEndTime - splitBuffer.GPUStartTime : 0.0;
                dev->statLastSplitGPUNanos = splitSeconds > 0.0 ? static_cast<int64_t>(splitSeconds * 1e9) : 0;
            }
            dev->statFrames += 1;
        }
        return true;
    }
}
