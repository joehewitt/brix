#include "BxGraphics/BxGraphics.h"
#include "BxGraphicsColor.h"

#import <Metal/Metal.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOSurface/IOSurfaceRef.h>

#include <dispatch/dispatch.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <vector>

static const double kVideoKnee = 0.8;
static const double kVideoReferenceWhite = 203.0;
static const double kVideoHLGPeak = 1000.0;
static const double kVideoPQPeak = 1000.0;
static const double kVideoLogBlack = -0.05641088;
static const double kVideoLogToe = 47.28711236;
static const double kVideoLogBeta = 0.00964052;
static const double kVideoLogGamma = 0.08550479;
static const double kVideoLogDelta = 0.69336945;
static const double kVideoLogBreak = 0.20855483;
static const int32_t kVideoImageLimit = 16384;
static const int32_t kVideoSpacePrimaries[BxGraphicsSpaceCount] = {0, 1, 0, 1, 2};
static const bool kVideoSpaceEncoded[BxGraphicsSpaceCount] = {true, true, false, false, false};
static const double kVideoLuma[3][3] = {
    {0.299, 0.587, 0.114},
    {0.2126, 0.7152, 0.0722},
    {0.2627, 0.6780, 0.0593},
};

static const char* bxGraphicsVideoSource = R"METAL(
constant float3 kBrixVideoLuma[3] = {
    float3(0.299, 0.587, 0.114),
    float3(0.2126, 0.7152, 0.0722),
    float3(0.2627, 0.6780, 0.0593),
};

float3 brixVideoSignal(float4 luma, float4 chroma, uint layout, uint range) {
    if (layout == 0u) {
        return luma.rgb;
    }
    float depth = layout == 1u ? 255.0 : 65535.0 / 64.0;
    float unit = layout == 1u ? 1.0 : 4.0;
    float y = luma.r * depth;
    float2 c = chroma.rg * depth;
    if (range == 0u) {
        return float3((y - 16.0 * unit) / (219.0 * unit), (c - 128.0 * unit) / (224.0 * unit));
    }
    float top = layout == 1u ? 255.0 : 1023.0;
    return float3(y / top, (c - 128.0 * unit) / top);
}

float3 brixVideoMatrixRGB(float3 ycc, uint matrix) {
    float3 k = kBrixVideoLuma[min(matrix, 2u)];
    float r = ycc.x + 2.0 * (1.0 - k.x) * ycc.z;
    float b = ycc.x + 2.0 * (1.0 - k.z) * ycc.y;
    return float3(r, (ycc.x - k.x * r - k.z * b) / k.y, b);
}

float3 brixVideoLinearize(float3 e, uint transfer) {
    if (transfer == 0u) {
        float3 m = abs(e);
        return sign(e) * select(pow((m + 0.099) / 1.099, 1.0 / 0.45), m / 4.5, m < 0.081);
    }
    if (transfer == 1u) {
        return brixDecodeSRGB(e);
    }
    if (transfer == 2u) {
        float3 v = saturate(e);
        float3 scene = select((exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12.0, v * v / 3.0, v <= 0.5);
        float ys = dot(scene, float3(0.2627, 0.6780, 0.0593));
        return scene * (1000.0 / 203.0) * pow(max(ys, 1.0e-6), 0.2);
    }
    if (transfer == 3u) {
        float3 p = pow(saturate(e), 1.0 / 78.84375);
        float3 n = pow(max(p - 0.8359375, 0.0) / (18.8515625 - 18.6875 * p), 1.0 / 0.1593017578125);
        return n * (10000.0 / 203.0);
    }
    if (transfer == 4u) {
        float3 logged = exp2((e - 0.69336945) / 0.08550479) - 0.00964052;
        float3 toe = sqrt(max(e, 0.0) / 47.28711236) - 0.05641088;
        return select(toe, logged, e >= 0.20855483);
    }
    return e;
}

float brixVideoPeak(uint transfer) {
    if (transfer == 2u || transfer == 3u) {
        return 1000.0 / 203.0;
    }
    if (transfer == 4u) {
        return exp2((1.0 - 0.69336945) / 0.08550479) - 0.00964052;
    }
    return 1.0;
}

float3 brixVideoToneMap(float3 rgb, float peak) {
    float top = max(max(rgb.r, rgb.g), rgb.b);
    if (peak <= 1.0 || top <= 0.8) {
        return rgb;
    }
    float t = (top - 0.8) / 0.2;
    float w = (peak - 0.8) / 0.2;
    float mapped = min(0.8 + 0.2 * t * (1.0 + t / (w * w)) / (1.0 + t), 1.0);
    return rgb * (mapped / top);
}

float brixVideoLuma(float4 luma, uint packed) {
    uint layout = packed & 3u;
    if (layout == 0u) {
        return dot(luma.rgb, kBrixVideoLuma[min((packed >> 3u) & 3u, 2u)]);
    }
    float depth = layout == 1u ? 255.0 : 65535.0 / 64.0;
    float unit = layout == 1u ? 1.0 : 4.0;
    float y = luma.r * depth;
    if (((packed >> 2u) & 1u) == 0u) {
        return (y - 16.0 * unit) / (219.0 * unit);
    }
    return y / (layout == 1u ? 255.0 : 1023.0);
}

float3 brixVideoEncoded(float4 luma, float4 chroma, uint packed) {
    uint layout = packed & 3u;
    float3 signal = brixVideoSignal(luma, chroma, layout, (packed >> 2u) & 1u);
    return layout == 0u ? signal : brixVideoMatrixRGB(signal, (packed >> 3u) & 3u);
}

float3 brixVideoWorking(float3 linear, uint packed, uint target) {
    return kBrixPrimaryConversions[min((packed >> 5u) & 3u, 2u) * 3u + kBrixSpacePrimaries[min(target, 4u)]] * linear;
}

float3 brixVideoLinear(float3 encoded, uint packed, uint target) {
    uint transfer = (packed >> 7u) & 7u;
    float3 converted = brixVideoWorking(brixVideoLinearize(encoded, transfer), packed, target);
    return brixVideoToneMap(converted, brixVideoPeak(transfer));
}

float3 brixVideoColor(float4 luma, float4 chroma, uint packed, uint target) {
    return brixEncodeColor(brixVideoLinear(brixVideoEncoded(luma, chroma, packed), packed, target), target);
}
)METAL";

static const char* bxGraphicsFrameSource = R"METAL(
float2 brixFrameBufferPoint(float2 shown, uint orientation) {
    float2 point = shown;
    if ((orientation & 4u) != 0u) {
        point.x = 1.0 - point.x;
    }
    switch (orientation & 3u) {
        case 1u:
            return float2(point.y, 1.0 - point.x);
        case 2u:
            return float2(1.0 - point.x, 1.0 - point.y);
        case 3u:
            return float2(1.0 - point.y, point.x);
        default:
            return point;
    }
}

float2 brixFrameDisplayPoint(float2 uv, uint orientation) {
    float2 point;
    switch (orientation & 3u) {
        case 1u:
            point = float2(1.0 - uv.y, uv.x);
            break;
        case 2u:
            point = float2(1.0 - uv.x, 1.0 - uv.y);
            break;
        case 3u:
            point = float2(uv.y, 1.0 - uv.x);
            break;
        default:
            point = uv;
            break;
    }
    if ((orientation & 4u) != 0u) {
        point.x = 1.0 - point.x;
    }
    return point;
}

struct ShaderFrame {
    texture2d<float> lumaPlane;
    texture2d<float> chromaPlane;
    float4 crop;
    float2 size;
    float2 pixel;
    uint orientation;
    uint packed;
    uint target;

    float2 uv(float2 position) const {
        return brixFrameBufferPoint(crop.xy + position / max(size, float2(1.0e-6)) * crop.zw, orientation);
    }

    uint transfer() const {
        return (packed >> 7u) & 7u;
    }

    uint primaries() const {
        return min((packed >> 5u) & 3u, 2u);
    }

    float luma(float2 position) const {
        constexpr sampler planes(coord::normalized, address::clamp_to_edge, filter::linear);
        return brixVideoLuma(lumaPlane.sample(planes, uv(position), level(0.0)), packed);
    }

    float3 signal(float2 position) const {
        constexpr sampler planes(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 at = uv(position);
        return brixVideoEncoded(lumaPlane.sample(planes, at, level(0.0)), chromaPlane.sample(planes, at, level(0.0)), packed);
    }

    float3 scene(float2 position) const {
        return brixVideoLinearize(signal(position), transfer());
    }

    float4 color(float2 position) const {
        return float4(brixVideoLinear(signal(position), packed, target), 1.0);
    }

    float3 working(float3 linear) const {
        return brixVideoWorking(linear, packed, target);
    }
};
)METAL";

struct BxVideoDecoder {
    int32_t layout;
    int32_t range;
    int32_t transfer;
    double luma[3];
    double conversion[9];
    double peak;
    bool encoded;
    bool clamps;
};

struct BxVideoPlane {
    const uint8_t* base;
    size_t stride;
    int32_t width;
    int32_t height;
};

template <typename T>
static T
bxVideoClamp(T value, T low, T high) {
    return std::min(std::max(value, low), high);
}

static BxVideoFrame*
bxVideoFrame(void* pointer) {
    return static_cast<BxVideoFrame*>(pointer);
}

static OSType
bxVideoSurfaceFormat(int32_t layout, int32_t range) {
    bool full = range == kBxVideoRangeFull;
    switch (layout) {
        case kBxVideoLayoutYCbCr420_8:
            return full ? '420f' : '420v';
        case kBxVideoLayoutYCbCr420_10:
            return full ? 'xf20' : 'x420';
        case kBxVideoLayoutYCbCr422_10:
            return full ? 'xf22' : 'x422';
        default:
            return 'BGRA';
    }
}

static bool
bxVideoSurfaceMatches(IOSurfaceRef surface, int32_t layout) {
    size_t planes = IOSurfaceGetPlaneCount(surface);
    if (layout == kBxVideoLayoutBGRA8) {
        return planes <= 1 && IOSurfaceGetBytesPerElement(surface) == 4;
    }
    if (planes != 2) {
        return false;
    }
    size_t luma = IOSurfaceGetBytesPerElementOfPlane(surface, 0);
    size_t chroma = IOSurfaceGetBytesPerElementOfPlane(surface, 1);
    return layout == kBxVideoLayoutYCbCr420_8 ? luma == 1 && chroma == 2 : luma == 2 && chroma == 4;
}

static void
bxVideoSetNumber(CFMutableDictionaryRef properties, CFStringRef key, int64_t value) {
    CFNumberRef number = CFNumberCreate(nullptr, kCFNumberSInt64Type, &value);
    CFDictionarySetValue(properties, key, number);
    CFRelease(number);
}

static CFMutableDictionaryRef
bxVideoProperties() {
    return CFDictionaryCreateMutable(nullptr, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static size_t
bxVideoAlign(size_t value, size_t alignment) {
    return (value + alignment - 1) / alignment * alignment;
}

static IOSurfaceRef
bxVideoCreateSurface(int32_t width, int32_t height, int32_t layout, int32_t range) {
    CFMutableDictionaryRef properties = bxVideoProperties();
    bxVideoSetNumber(properties, kIOSurfaceWidth, width);
    bxVideoSetNumber(properties, kIOSurfaceHeight, height);
    bxVideoSetNumber(properties, kIOSurfacePixelFormat, static_cast<int64_t>(bxVideoSurfaceFormat(layout, range)));
    if (layout == kBxVideoLayoutBGRA8) {
        size_t row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, static_cast<size_t>(width) * 4);
        bxVideoSetNumber(properties, kIOSurfaceBytesPerElement, 4);
        bxVideoSetNumber(properties, kIOSurfaceBytesPerRow, static_cast<int64_t>(row));
        bxVideoSetNumber(properties, kIOSurfaceAllocSize, static_cast<int64_t>(row * static_cast<size_t>(height)));
    } else {
        size_t sample = layout == kBxVideoLayoutYCbCr420_8 ? 1 : 2;
        size_t chromaWidth = static_cast<size_t>(width + 1) / 2;
        size_t chromaHeight = layout == kBxVideoLayoutYCbCr422_10
            ? static_cast<size_t>(height)
            : static_cast<size_t>(height + 1) / 2;
        size_t widths[2] = {static_cast<size_t>(width), chromaWidth};
        size_t heights[2] = {static_cast<size_t>(height), chromaHeight};
        size_t elements[2] = {sample, sample * 2};
        CFMutableArrayRef planes = CFArrayCreateMutable(nullptr, 2, &kCFTypeArrayCallBacks);
        size_t offset = 0;
        for (int plane = 0; plane < 2; ++plane) {
            size_t row = IOSurfaceAlignProperty(kIOSurfacePlaneBytesPerRow, widths[plane] * elements[plane]);
            size_t size = bxVideoAlign(row * heights[plane], 4096);
            CFMutableDictionaryRef info = bxVideoProperties();
            bxVideoSetNumber(info, kIOSurfacePlaneWidth, static_cast<int64_t>(widths[plane]));
            bxVideoSetNumber(info, kIOSurfacePlaneHeight, static_cast<int64_t>(heights[plane]));
            bxVideoSetNumber(info, kIOSurfacePlaneBytesPerElement, static_cast<int64_t>(elements[plane]));
            bxVideoSetNumber(info, kIOSurfacePlaneBytesPerRow, static_cast<int64_t>(row));
            bxVideoSetNumber(info, kIOSurfacePlaneOffset, static_cast<int64_t>(offset));
            bxVideoSetNumber(info, kIOSurfacePlaneSize, static_cast<int64_t>(size));
            CFArrayAppendValue(planes, info);
            CFRelease(info);
            offset += size;
        }
        CFDictionarySetValue(properties, kIOSurfacePlaneInfo, planes);
        CFRelease(planes);
        bxVideoSetNumber(properties, kIOSurfaceAllocSize, static_cast<int64_t>(offset));
    }
    IOSurfaceRef surface = IOSurfaceCreate(properties);
    CFRelease(properties);
    return surface;
}

extern "C" void*
brixGraphicsVideoFrameCreate(
    void* surfacePointer,
    void* owner,
    BxVideoFrameRelease release,
    int32_t layout,
    int32_t range,
    int32_t matrix,
    int32_t primaries,
    int32_t transfer
) {
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(surfacePointer);
    if (!surface || layout < kBxVideoLayoutBGRA8 || layout > kBxVideoLayoutYCbCr422_10 ||
            !bxVideoSurfaceMatches(surface, layout)) {
        return nullptr;
    }
    BxVideoFrame* frame = static_cast<BxVideoFrame*>(calloc(1, sizeof(BxVideoFrame)));
    if (!frame) {
        return nullptr;
    }
    CFRetain(surface);
    frame->surface = surface;
    frame->owner = owner;
    frame->release = release;
    frame->color.layout = layout;
    frame->color.range = bxVideoClamp(range, 0, 1);
    frame->color.matrix = bxVideoClamp(matrix, 0, 2);
    frame->color.primaries = bxVideoClamp(primaries, 0, 2);
    frame->color.transfer = bxVideoClamp(transfer, 0, 5);
    frame->color.width = static_cast<int32_t>(IOSurfaceGetWidth(surface));
    frame->color.height = static_cast<int32_t>(IOSurfaceGetHeight(surface));
    frame->references = 1;
    return frame;
}

extern "C" void*
brixGraphicsVideoFrameAllocate(
    int32_t width,
    int32_t height,
    int32_t layout,
    int32_t range,
    int32_t matrix,
    int32_t primaries,
    int32_t transfer
) {
    if (width <= 0 || height <= 0 || width > kVideoImageLimit || height > kVideoImageLimit ||
            layout < kBxVideoLayoutBGRA8 || layout > kBxVideoLayoutYCbCr422_10) {
        return nullptr;
    }
    IOSurfaceRef surface = bxVideoCreateSurface(width, height, layout, range);
    if (!surface) {
        return nullptr;
    }
    void* frame = brixGraphicsVideoFrameCreate(surface, nullptr, nullptr, layout, range, matrix, primaries, transfer);
    CFRelease(surface);
    return frame;
}

extern "C" void*
brixGraphicsVideoFrameRetain(void* pointer) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    if (frame) {
        __atomic_fetch_add(&frame->references, 1, __ATOMIC_RELAXED);
    }
    return frame;
}

extern "C" void
brixGraphicsVideoFrameRelease(void* pointer) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    if (!frame || __atomic_sub_fetch(&frame->references, 1, __ATOMIC_ACQ_REL) != 0) {
        return;
    }
    if (frame->release) {
        frame->release(frame->owner);
    }
    if (frame->surface) {
        CFRelease(static_cast<IOSurfaceRef>(frame->surface));
    }
    free(frame);
}

extern "C" void*
brixGraphicsVideoFrameGetSurface(void* pointer) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    return frame ? frame->surface : nullptr;
}

extern "C" uint32_t
brixGraphicsVideoFrameGetSurfaceId(void* pointer) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    return frame && frame->surface ? IOSurfaceGetID(static_cast<IOSurfaceRef>(frame->surface)) : 0;
}

extern "C" void
brixGraphicsVideoFrameCopyColor(void* pointer, int32_t* values) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    if (!frame || !values) {
        return;
    }
    values[0] = frame->color.layout;
    values[1] = frame->color.range;
    values[2] = frame->color.matrix;
    values[3] = frame->color.primaries;
    values[4] = frame->color.transfer;
    values[5] = frame->color.width;
    values[6] = frame->color.height;
}

extern "C" uint32_t
brixGraphicsVideoFramePackedColor(void* pointer) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    if (!frame) {
        return 0;
    }
    const BxVideoColor& color = frame->color;
    return static_cast<uint32_t>(color.layout) | (static_cast<uint32_t>(color.range) << 2u) |
        (static_cast<uint32_t>(color.matrix) << 3u) | (static_cast<uint32_t>(color.primaries) << 5u) |
        (static_cast<uint32_t>(color.transfer) << 7u);
}

extern "C" int32_t
brixGraphicsVideoFramePlaneCount(void* pointer) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    return frame ? (frame->color.layout == kBxVideoLayoutBGRA8 ? 1 : 2) : 0;
}

static bool
bxVideoPlaneInfo(BxVideoFrame* frame, int32_t plane, size_t* width, size_t* height, size_t* element, size_t* stride) {
    if (!frame || plane < 0 || plane >= brixGraphicsVideoFramePlaneCount(frame)) {
        return false;
    }
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(frame->surface);
    if (IOSurfaceGetPlaneCount(surface) == 0) {
        *width = IOSurfaceGetWidth(surface);
        *height = IOSurfaceGetHeight(surface);
        *element = IOSurfaceGetBytesPerElement(surface);
        *stride = IOSurfaceGetBytesPerRow(surface);
        return true;
    }
    *width = IOSurfaceGetWidthOfPlane(surface, static_cast<size_t>(plane));
    *height = IOSurfaceGetHeightOfPlane(surface, static_cast<size_t>(plane));
    *element = IOSurfaceGetBytesPerElementOfPlane(surface, static_cast<size_t>(plane));
    *stride = IOSurfaceGetBytesPerRowOfPlane(surface, static_cast<size_t>(plane));
    return true;
}

static const uint8_t*
bxVideoPlaneBase(IOSurfaceRef surface, int32_t plane) {
    return static_cast<const uint8_t*>(IOSurfaceGetPlaneCount(surface) == 0
        ? IOSurfaceGetBaseAddress(surface)
        : IOSurfaceGetBaseAddressOfPlane(surface, static_cast<size_t>(plane)));
}

extern "C" int32_t
brixGraphicsVideoFramePlaneWidth(void* pointer, int32_t plane) {
    size_t width = 0, height = 0, element = 0, stride = 0;
    return bxVideoPlaneInfo(bxVideoFrame(pointer), plane, &width, &height, &element, &stride)
        ? static_cast<int32_t>(width)
        : 0;
}

extern "C" int32_t
brixGraphicsVideoFramePlaneHeight(void* pointer, int32_t plane) {
    size_t width = 0, height = 0, element = 0, stride = 0;
    return bxVideoPlaneInfo(bxVideoFrame(pointer), plane, &width, &height, &element, &stride)
        ? static_cast<int32_t>(height)
        : 0;
}

extern "C" int32_t
brixGraphicsVideoFramePlaneBytesPerElement(void* pointer, int32_t plane) {
    size_t width = 0, height = 0, element = 0, stride = 0;
    return bxVideoPlaneInfo(bxVideoFrame(pointer), plane, &width, &height, &element, &stride)
        ? static_cast<int32_t>(element)
        : 0;
}

extern "C" bool
brixGraphicsVideoFrameWritePlane(
    void* pointer,
    int32_t plane,
    const uint8_t* bytes,
    uint64_t bytesPerRow,
    int32_t rows
) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    size_t width = 0, height = 0, element = 0, stride = 0;
    if (!bytes || rows <= 0 || !bxVideoPlaneInfo(frame, plane, &width, &height, &element, &stride)) {
        return false;
    }
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(frame->surface);
    if (IOSurfaceLock(surface, 0, nullptr) != 0) {
        return false;
    }
    uint8_t* base = const_cast<uint8_t*>(bxVideoPlaneBase(surface, plane));
    size_t span = std::min<size_t>(static_cast<size_t>(bytesPerRow), width * element);
    size_t count = std::min<size_t>(static_cast<size_t>(rows), height);
    for (size_t row = 0; row < count; ++row) {
        memcpy(base + row * stride, bytes + row * bytesPerRow, span);
    }
    IOSurfaceUnlock(surface, 0, nullptr);
    return true;
}

extern "C" void*
brixGraphicsVideoFramePlaneTexture(void* pointer, void* devicePointer, int32_t plane) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    id<MTLDevice> device = static_cast<id<MTLDevice>>(devicePointer);
    size_t width = 0, height = 0, element = 0, stride = 0;
    if (!device || !bxVideoPlaneInfo(frame, plane, &width, &height, &element, &stride)) {
        return nullptr;
    }
    int32_t layout = frame->color.layout;
    bool deep = layout != kBxVideoLayoutYCbCr420_8;
    MTLPixelFormat format = MTLPixelFormatBGRA8Unorm;
    if (layout != kBxVideoLayoutBGRA8) {
        format = plane == 0
            ? (deep ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm)
            : (deep ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm);
    }
    MTLTextureDescriptor* descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                                          width:width
                                                                                         height:height
                                                                                      mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    descriptor.storageMode = MTLStorageModeShared;
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(frame->surface);
    size_t index = IOSurfaceGetPlaneCount(surface) == 0 ? 0 : static_cast<size_t>(plane);
    return [device newTextureWithDescriptor:descriptor iosurface:surface plane:index];
}

extern "C" const char*
brixGraphicsShaderVideo() {
    return bxGraphicsVideoSource;
}

extern "C" const char*
brixGraphicsShaderFrame() {
    return bxGraphicsFrameSource;
}

static double
bxVideoPeak(int32_t transfer) {
    if (transfer == kBxVideoTransferHLG) {
        return kVideoHLGPeak / kVideoReferenceWhite;
    }
    if (transfer == kBxVideoTransferPQ) {
        return kVideoPQPeak / kVideoReferenceWhite;
    }
    if (transfer == kBxVideoTransferAppleLog) {
        return std::exp2((1.0 - kVideoLogDelta) / kVideoLogGamma) - kVideoLogBeta;
    }
    return 1.0;
}

static void
bxVideoDecoderSetup(BxVideoDecoder& decoder, const BxVideoColor& color, int32_t space, bool clamps) {
    space = bxVideoClamp<int32_t>(space, 0, BxGraphicsSpaceCount - 1);
    decoder.layout = color.layout;
    decoder.range = color.range;
    decoder.transfer = color.transfer;
    memcpy(decoder.luma, kVideoLuma[bxVideoClamp(color.matrix, 0, 2)], sizeof(decoder.luma));
    bxGraphicsPrimaryConversion(color.primaries, kVideoSpacePrimaries[space], decoder.conversion);
    decoder.peak = bxVideoPeak(color.transfer);
    decoder.encoded = kVideoSpaceEncoded[space];
    decoder.clamps = clamps;
}

static double
bxVideoSaturate(double value) {
    return bxVideoClamp(value, 0.0, 1.0);
}

static double
bxVideoLinearizeChannel(double e, int32_t transfer) {
    double magnitude = std::fabs(e);
    double sign = e < 0 ? -1.0 : 1.0;
    switch (transfer) {
        case kBxVideoTransferBT709:
            return sign * (magnitude < 0.081 ? magnitude / 4.5 : std::pow((magnitude + 0.099) / 1.099, 1.0 / 0.45));
        case kBxVideoTransferSRGB:
            return sign * (magnitude <= 0.04045 ? magnitude / 12.92 : std::pow((magnitude + 0.055) / 1.055, 2.4));
        case kBxVideoTransferHLG: {
            double v = bxVideoSaturate(e);
            return v <= 0.5 ? v * v / 3.0 : (std::exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12.0;
        }
        case kBxVideoTransferPQ: {
            double p = std::pow(bxVideoSaturate(e), 1.0 / 78.84375);
            double n = std::pow(std::max(p - 0.8359375, 0.0) / (18.8515625 - 18.6875 * p), 1.0 / 0.1593017578125);
            return n * (10000.0 / kVideoReferenceWhite);
        }
        case kBxVideoTransferAppleLog:
            return e >= kVideoLogBreak
                ? std::exp2((e - kVideoLogDelta) / kVideoLogGamma) - kVideoLogBeta
                : std::sqrt(std::max(e, 0.0) / kVideoLogToe) + kVideoLogBlack;
        default:
            return e;
    }
}

static double
bxVideoEncodeSRGB(double value) {
    double magnitude = std::fabs(value);
    double encoded = magnitude <= 0.0031308 ? magnitude * 12.92 : 1.055 * std::pow(magnitude, 1.0 / 2.4) - 0.055;
    return value < 0 ? -encoded : encoded;
}

static void
bxVideoDecode(const BxVideoDecoder& decoder, double first, double second, double third, double* out) {
    double rgb[3] = {first, second, third};
    if (decoder.layout != kBxVideoLayoutBGRA8) {
        double depth = decoder.layout == kBxVideoLayoutYCbCr420_8 ? 255.0 : 65535.0 / 64.0;
        double unit = decoder.layout == kBxVideoLayoutYCbCr420_8 ? 1.0 : 4.0;
        double y = first * depth;
        double cb = second * depth;
        double cr = third * depth;
        if (decoder.range == kBxVideoRangeVideo) {
            y = (y - 16.0 * unit) / (219.0 * unit);
            cb = (cb - 128.0 * unit) / (224.0 * unit);
            cr = (cr - 128.0 * unit) / (224.0 * unit);
        } else {
            double top = decoder.layout == kBxVideoLayoutYCbCr420_8 ? 255.0 : 1023.0;
            y /= top;
            cb = (cb - 128.0 * unit) / top;
            cr = (cr - 128.0 * unit) / top;
        }
        const double* k = decoder.luma;
        rgb[0] = y + 2.0 * (1.0 - k[0]) * cr;
        rgb[2] = y + 2.0 * (1.0 - k[2]) * cb;
        rgb[1] = (y - k[0] * rgb[0] - k[2] * rgb[2]) / k[1];
    }
    for (double& channel : rgb) {
        channel = bxVideoLinearizeChannel(channel, decoder.transfer);
    }
    if (decoder.transfer == kBxVideoTransferHLG) {
        double scene = std::max(0.2627 * rgb[0] + 0.6780 * rgb[1] + 0.0593 * rgb[2], 1.0e-6);
        double gain = kVideoHLGPeak / kVideoReferenceWhite * std::pow(scene, 0.2);
        for (double& channel : rgb) {
            channel *= gain;
        }
    }
    const double* m = decoder.conversion;
    double converted[3] = {
        m[0] * rgb[0] + m[1] * rgb[1] + m[2] * rgb[2],
        m[3] * rgb[0] + m[4] * rgb[1] + m[5] * rgb[2],
        m[6] * rgb[0] + m[7] * rgb[1] + m[8] * rgb[2],
    };
    double top = std::max({converted[0], converted[1], converted[2]});
    if (decoder.peak > 1.0 && top > kVideoKnee) {
        double t = (top - kVideoKnee) / (1.0 - kVideoKnee);
        double w = (decoder.peak - kVideoKnee) / (1.0 - kVideoKnee);
        double mapped = std::min(kVideoKnee + (1.0 - kVideoKnee) * t * (1.0 + t / (w * w)) / (1.0 + t), 1.0);
        for (double& channel : converted) {
            channel *= mapped / top;
        }
    }
    for (int channel = 0; channel < 3; ++channel) {
        double value = decoder.encoded ? bxVideoEncodeSRGB(converted[channel]) : converted[channel];
        out[channel] = decoder.clamps ? bxVideoSaturate(value) : value;
    }
}

static double
bxVideoPlaneValue(const BxVideoPlane& plane, bool deep, int32_t channel, int32_t x, int32_t y) {
    x = bxVideoClamp(x, 0, plane.width - 1);
    y = bxVideoClamp(y, 0, plane.height - 1);
    const uint8_t* row = plane.base + static_cast<size_t>(y) * plane.stride;
    if (deep) {
        uint16_t value;
        memcpy(&value, row + (static_cast<size_t>(x) * 2 + static_cast<size_t>(channel)) * 2, sizeof(value));
        return value / 65535.0;
    }
    return row[static_cast<size_t>(x) * 2 + static_cast<size_t>(channel)] / 255.0;
}

static void
bxVideoSample(
    const BxVideoFrame* frame,
    const BxVideoPlane* planes,
    double x,
    double y,
    double* values
) {
    const BxVideoColor& color = frame->color;
    const BxVideoPlane& luma = planes[0];
    int32_t column = static_cast<int32_t>(std::floor(x));
    int32_t row = static_cast<int32_t>(std::floor(y));
    column = bxVideoClamp(column, 0, luma.width - 1);
    row = bxVideoClamp(row, 0, luma.height - 1);
    const uint8_t* pixel = luma.base + static_cast<size_t>(row) * luma.stride;
    if (color.layout == kBxVideoLayoutBGRA8) {
        pixel += static_cast<size_t>(column) * 4;
        values[0] = pixel[2] / 255.0;
        values[1] = pixel[1] / 255.0;
        values[2] = pixel[0] / 255.0;
        return;
    }
    bool deep = color.layout != kBxVideoLayoutYCbCr420_8;
    if (deep) {
        uint16_t value;
        memcpy(&value, pixel + static_cast<size_t>(column) * 2, sizeof(value));
        values[0] = value / 65535.0;
    } else {
        values[0] = pixel[column] / 255.0;
    }
    const BxVideoPlane& chroma = planes[1];
    double cx = x * chroma.width / luma.width - 0.5;
    double cy = y * chroma.height / luma.height - 0.5;
    int32_t left = static_cast<int32_t>(std::floor(cx));
    int32_t top = static_cast<int32_t>(std::floor(cy));
    double fx = cx - left;
    double fy = cy - top;
    for (int32_t channel = 0; channel < 2; ++channel) {
        double upper = bxVideoPlaneValue(chroma, deep, channel, left, top) * (1 - fx) +
            bxVideoPlaneValue(chroma, deep, channel, left + 1, top) * fx;
        double lower = bxVideoPlaneValue(chroma, deep, channel, left, top + 1) * (1 - fx) +
            bxVideoPlaneValue(chroma, deep, channel, left + 1, top + 1) * fx;
        values[1 + channel] = upper * (1 - fy) + lower * fy;
    }
}

static bool
bxVideoLockPlanes(BxVideoFrame* frame, BxVideoPlane* planes) {
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(frame->surface);
    if (IOSurfaceLock(surface, kIOSurfaceLockReadOnly, nullptr) != 0) {
        return false;
    }
    int32_t count = brixGraphicsVideoFramePlaneCount(frame);
    for (int32_t plane = 0; plane < count; ++plane) {
        size_t width = 0, height = 0, element = 0, stride = 0;
        bxVideoPlaneInfo(frame, plane, &width, &height, &element, &stride);
        planes[plane] = {
            bxVideoPlaneBase(surface, plane),
            stride,
            static_cast<int32_t>(width),
            static_cast<int32_t>(height),
        };
        if (!planes[plane].base || !width || !height) {
            IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, nullptr);
            return false;
        }
    }
    return true;
}

static void
bxVideoUnlockPlanes(BxVideoFrame* frame) {
    IOSurfaceUnlock(static_cast<IOSurfaceRef>(frame->surface), kIOSurfaceLockReadOnly, nullptr);
}

static void
bxVideoBufferPoint(double u, double v, int32_t turns, bool mirrored, double* bu, double* bv) {
    if (mirrored) {
        u = 1 - u;
    }
    switch (turns) {
        case 1:
            *bu = v;
            *bv = 1 - u;
            break;
        case 2:
            *bu = 1 - u;
            *bv = 1 - v;
            break;
        case 3:
            *bu = 1 - v;
            *bv = u;
            break;
        default:
            *bu = u;
            *bv = v;
            break;
    }
}

extern "C" bool
brixGraphicsVideoFrameReadColor(void* pointer, double x, double y, int32_t space, double* color) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    BxVideoPlane planes[2] = {};
    if (!frame || !color || !bxVideoLockPlanes(frame, planes)) {
        return false;
    }
    BxVideoDecoder decoder;
    bxVideoDecoderSetup(decoder, frame->color, space, false);
    double values[3];
    bxVideoSample(frame, planes, x, y, values);
    bxVideoUnlockPlanes(frame);
    bxVideoDecode(decoder, values[0], values[1], values[2], color);
    color[3] = 1;
    return true;
}

static void
bxVideoReleaseImageData(void* info, const void* data, size_t size) {
    free(const_cast<void*>(data));
}

CGImageRef
bxGraphicsVideoFrameImage(
    void* pointer,
    const double* crop,
    int32_t turns,
    bool mirrored,
    int32_t space,
    int32_t format,
    CGColorSpaceRef colorSpace,
    double* region
) {
    BxVideoFrame* frame = bxVideoFrame(pointer);
    if (!frame || !crop || !colorSpace || !region) {
        return nullptr;
    }
    turns = ((turns % 4) + 4) % 4;
    bool sideways = (turns & 1) != 0;
    int32_t width = frame->color.width;
    int32_t height = frame->color.height;
    double uprightWidth = sideways ? height : width;
    double uprightHeight = sideways ? width : height;
    int32_t left = static_cast<int32_t>(std::floor(bxVideoSaturate(crop[0]) * uprightWidth));
    int32_t top = static_cast<int32_t>(std::floor(bxVideoSaturate(crop[1]) * uprightHeight));
    int32_t right = static_cast<int32_t>(std::ceil(bxVideoSaturate(crop[2]) * uprightWidth));
    int32_t bottom = static_cast<int32_t>(std::ceil(bxVideoSaturate(crop[3]) * uprightHeight));
    int32_t columns = right - left;
    int32_t rows = bottom - top;
    if (columns <= 0 || rows <= 0 || columns > kVideoImageLimit || rows > kVideoImageLimit) {
        return nullptr;
    }
    region[0] = left / uprightWidth;
    region[1] = top / uprightHeight;
    region[2] = right / uprightWidth;
    region[3] = bottom / uprightHeight;
    bool wide = format == BxGraphicsFormatRGBA16Float;
    size_t bytesPerPixel = wide ? 8 : 4;
    size_t bytesPerRow = static_cast<size_t>(columns) * bytesPerPixel;
    size_t size = bytesPerRow * static_cast<size_t>(rows);
    uint8_t* pixels = static_cast<uint8_t*>(malloc(size));
    if (!pixels) {
        return nullptr;
    }
    BxVideoPlane planes[2] = {};
    if (!bxVideoLockPlanes(frame, planes)) {
        free(pixels);
        return nullptr;
    }
    BxVideoDecoder decoder;
    bxVideoDecoderSetup(decoder, frame->color, space, !wide);
    for (int32_t row = 0; row < rows; ++row) {
        uint8_t* out = pixels + static_cast<size_t>(row) * bytesPerRow;
        double v = (top + row + 0.5) / uprightHeight;
        for (int32_t column = 0; column < columns; ++column) {
            double u = (left + column + 0.5) / uprightWidth;
            double bu = 0;
            double bv = 0;
            bxVideoBufferPoint(u, v, turns, mirrored, &bu, &bv);
            double values[3];
            double rgb[3];
            bxVideoSample(frame, planes, bu * width, bv * height, values);
            bxVideoDecode(decoder, values[0], values[1], values[2], rgb);
            if (wide) {
                _Float16 halves[4] = {
                    static_cast<_Float16>(rgb[0]),
                    static_cast<_Float16>(rgb[1]),
                    static_cast<_Float16>(rgb[2]),
                    static_cast<_Float16>(1.0),
                };
                memcpy(out + static_cast<size_t>(column) * 8, halves, sizeof(halves));
            } else {
                uint8_t* pixel = out + static_cast<size_t>(column) * 4;
                pixel[0] = static_cast<uint8_t>(std::lround(rgb[2] * 255.0));
                pixel[1] = static_cast<uint8_t>(std::lround(rgb[1] * 255.0));
                pixel[2] = static_cast<uint8_t>(std::lround(rgb[0] * 255.0));
                pixel[3] = 255;
            }
        }
    }
    bxVideoUnlockPlanes(frame);
    CGDataProviderRef provider = CGDataProviderCreateWithData(nullptr, pixels, size, bxVideoReleaseImageData);
    if (!provider) {
        free(pixels);
        return nullptr;
    }
    CGBitmapInfo info = wide
        ? kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little
        : kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;
    CGImageRef image = CGImageCreate(
        static_cast<size_t>(columns),
        static_cast<size_t>(rows),
        wide ? 16 : 8,
        wide ? 64 : 32,
        bytesPerRow,
        colorSpace,
        info,
        provider,
        nullptr,
        true,
        kCGRenderingIntentDefault
    );
    CGDataProviderRelease(provider);
    return image;
}

struct BxLumaHistogram {
    int32_t bins;
    int32_t stride;
    std::mutex workMutex;
    std::mutex publishMutex;
    std::vector<uint32_t> work;
    std::vector<uint32_t> ready;
    std::vector<uint32_t> front;
    uint32_t workPeak = 0;
    uint32_t readyPeak = 0;
    uint32_t frontPeak = 0;
    uint64_t workTotal = 0;
    uint64_t readyTotal = 0;
    uint64_t frontTotal = 0;
    uint64_t readySerial = 0;
    uint64_t frontSerial = 0;
    std::atomic<bool> busy;
    std::atomic<int32_t> references;
};

static const int32_t kLumaHistogramBinLimit = 4096;

static BxLumaHistogram*
bxLumaHistogram(void* pointer) {
    return static_cast<BxLumaHistogram*>(pointer);
}

static dispatch_queue_t
bxLumaHistogramQueue() {
    static dispatch_queue_t queue = dispatch_queue_create(
        "brix.graphics.luma-histogram",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)
    );
    return queue;
}

static void
bxLumaHistogramDrop(BxLumaHistogram* histogram) {
    if (histogram->references.fetch_sub(1, std::memory_order_acq_rel) == 1) {
        delete histogram;
    }
}

static int32_t
bxLumaHistogramBin(double luma, int32_t bins) {
    int32_t bin = static_cast<int32_t>(std::floor(bxVideoSaturate(luma) * bins));
    return std::min(bin, bins - 1);
}

static bool
bxLumaHistogramCount(BxLumaHistogram* histogram, BxVideoFrame* frame) {
    BxVideoPlane planes[2] = {};
    if (!frame || !frame->surface || !bxVideoLockPlanes(frame, planes)) {
        return false;
    }
    const int32_t bins = histogram->bins;
    const int32_t stride = histogram->stride;
    uint32_t* counts = histogram->work.data();
    std::fill(histogram->work.begin(), histogram->work.end(), 0u);
    const BxVideoColor& color = frame->color;
    const BxVideoPlane& luma = planes[0];
    uint64_t total = 0;
    if (color.layout == kBxVideoLayoutBGRA8) {
        const double* k = kVideoLuma[bxVideoClamp(color.matrix, 0, 2)];
        const uint32_t weights[3] = {
            static_cast<uint32_t>(std::lround(k[0] * 65536.0)),
            static_cast<uint32_t>(std::lround(k[1] * 65536.0)),
            static_cast<uint32_t>(std::lround(k[2] * 65536.0)),
        };
        uint16_t table[256];
        for (int32_t value = 0; value < 256; ++value) {
            table[value] = static_cast<uint16_t>(bxLumaHistogramBin(value / 255.0, bins));
        }
        for (int32_t y = 0; y < luma.height; y += stride) {
            const uint8_t* row = luma.base + static_cast<size_t>(y) * luma.stride;
            for (int32_t x = 0; x < luma.width; x += stride) {
                const uint8_t* pixel = row + static_cast<size_t>(x) * 4;
                uint32_t mixed = (weights[0] * pixel[2] + weights[1] * pixel[1] + weights[2] * pixel[0] + 32768u) >> 16;
                ++counts[table[std::min(mixed, 255u)]];
                ++total;
            }
        }
    } else if (color.layout == kBxVideoLayoutYCbCr420_8) {
        uint16_t table[256];
        for (int32_t value = 0; value < 256; ++value) {
            double level = color.range == kBxVideoRangeVideo ? (value - 16.0) / 219.0 : value / 255.0;
            table[value] = static_cast<uint16_t>(bxLumaHistogramBin(level, bins));
        }
        for (int32_t y = 0; y < luma.height; y += stride) {
            const uint8_t* row = luma.base + static_cast<size_t>(y) * luma.stride;
            for (int32_t x = 0; x < luma.width; x += stride) {
                ++counts[table[row[x]]];
                ++total;
            }
        }
    } else {
        uint16_t table[1024];
        for (int32_t value = 0; value < 1024; ++value) {
            double level = color.range == kBxVideoRangeVideo ? (value - 64.0) / 876.0 : value / 1023.0;
            table[value] = static_cast<uint16_t>(bxLumaHistogramBin(level, bins));
        }
        for (int32_t y = 0; y < luma.height; y += stride) {
            const uint8_t* row = luma.base + static_cast<size_t>(y) * luma.stride;
            for (int32_t x = 0; x < luma.width; x += stride) {
                uint16_t value;
                memcpy(&value, row + static_cast<size_t>(x) * 2, sizeof(value));
                ++counts[table[value >> 6]];
                ++total;
            }
        }
    }
    bxVideoUnlockPlanes(frame);
    histogram->workPeak = *std::max_element(histogram->work.begin(), histogram->work.end());
    histogram->workTotal = total;
    return true;
}

static void
bxLumaHistogramPublish(BxLumaHistogram* histogram) {
    std::lock_guard<std::mutex> lock(histogram->publishMutex);
    histogram->ready.swap(histogram->work);
    histogram->readyPeak = histogram->workPeak;
    histogram->readyTotal = histogram->workTotal;
    ++histogram->readySerial;
}

static bool
bxLumaHistogramRun(BxLumaHistogram* histogram, BxVideoFrame* frame) {
    std::lock_guard<std::mutex> lock(histogram->workMutex);
    if (!bxLumaHistogramCount(histogram, frame)) {
        return false;
    }
    bxLumaHistogramPublish(histogram);
    return true;
}

extern "C" void*
brixGraphicsLumaHistogramCreate(int32_t bins, int32_t stride) {
    if (bins <= 0 || bins > kLumaHistogramBinLimit) {
        return nullptr;
    }
    BxLumaHistogram* histogram = new BxLumaHistogram();
    histogram->bins = bins;
    histogram->stride = std::max(stride, 1);
    histogram->work.assign(static_cast<size_t>(bins), 0u);
    histogram->ready.assign(static_cast<size_t>(bins), 0u);
    histogram->front.assign(static_cast<size_t>(bins), 0u);
    histogram->busy.store(false);
    histogram->references.store(1);
    return histogram;
}

extern "C" void
brixGraphicsLumaHistogramRelease(void* pointer) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    if (histogram) {
        bxLumaHistogramDrop(histogram);
    }
}

extern "C" bool
brixGraphicsLumaHistogramSubmit(void* pointer, void* framePointer) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    BxVideoFrame* frame = bxVideoFrame(framePointer);
    if (!histogram || !frame || !frame->surface || histogram->busy.exchange(true, std::memory_order_acq_rel)) {
        return false;
    }
    histogram->references.fetch_add(1, std::memory_order_relaxed);
    brixGraphicsVideoFrameRetain(frame);
    dispatch_async(bxLumaHistogramQueue(), ^{
        bxLumaHistogramRun(histogram, frame);
        brixGraphicsVideoFrameRelease(frame);
        histogram->busy.store(false, std::memory_order_release);
        bxLumaHistogramDrop(histogram);
    });
    return true;
}

extern "C" bool
brixGraphicsLumaHistogramAnalyze(void* pointer, void* framePointer) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    return histogram && bxLumaHistogramRun(histogram, bxVideoFrame(framePointer));
}

extern "C" bool
brixGraphicsLumaHistogramUpdate(void* pointer) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    if (!histogram) {
        return false;
    }
    std::lock_guard<std::mutex> lock(histogram->publishMutex);
    if (histogram->readySerial == histogram->frontSerial) {
        return false;
    }
    histogram->front.swap(histogram->ready);
    histogram->frontPeak = histogram->readyPeak;
    histogram->frontTotal = histogram->readyTotal;
    histogram->frontSerial = histogram->readySerial;
    return true;
}

extern "C" uint32_t
brixGraphicsLumaHistogramCount(void* pointer, int32_t bin) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    return histogram && bin >= 0 && bin < histogram->bins ? histogram->front[static_cast<size_t>(bin)] : 0;
}

extern "C" uint32_t
brixGraphicsLumaHistogramPeak(void* pointer) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    return histogram ? histogram->frontPeak : 0;
}

extern "C" uint64_t
brixGraphicsLumaHistogramTotal(void* pointer) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    return histogram ? histogram->frontTotal : 0;
}

extern "C" uint64_t
brixGraphicsLumaHistogramSerial(void* pointer) {
    BxLumaHistogram* histogram = bxLumaHistogram(pointer);
    return histogram ? histogram->frontSerial : 0;
}
