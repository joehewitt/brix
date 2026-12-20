#include "include/BxAR.h"
#include "BxARInternal.h"
#include "BxGraphics/BxGraphics.h"

#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#include <IOSurface/IOSurfaceRef.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

static const int32_t kBxSyntheticVideoWidth = 640;
static const int32_t kBxSyntheticVideoHeight = 480;
static const int32_t kBxSyntheticDepthWidth = 256;
static const int32_t kBxSyntheticDepthHeight = 192;
static const double kBxSyntheticFocal = 500;
static const int64_t kBxSyntheticInterval = 33333333;
static const double kBxRoomHalf = 3;
static const double kBxRoomHeight = 2.6;
static const double kBxSphereRadius = 0.35;

struct BxARHandle {
    std::shared_ptr<BxARState> state;
    int eventRead = -1;
    BxAREvent current;
    BxARFrameSlot taken;
    std::vector<std::shared_ptr<const BxARMesh>> meshes;

    ~BxARHandle() {
        brixGraphicsDepthCalibrationRelease(taken.calibration);
    }
};

struct BxARDepthOwner {
    CVPixelBufferRef depth = nullptr;
    CVPixelBufferRef confidence = nullptr;
};

struct BxVector {
    double x;
    double y;
    double z;
};

struct BxSyntheticView {
    BxVector position;
    BxVector right;
    BxVector up;
    BxVector forward;
};

struct BxSyntheticHit {
    double distance = std::numeric_limits<double>::infinity();
    int32_t surface = 0;
    BxVector point = {0, 0, 0};
    BxVector normal = {0, 1, 0};
};

enum {
    kBxSurfaceFloor = 0,
    kBxSurfaceWallX = 1,
    kBxSurfaceWallZ = 2,
    kBxSurfaceCeiling = 3,
    kBxSurfaceSphere = 4,
};

BxARState::~BxARState() {
    if (slot.frame) {
        brixGraphicsVideoFrameRelease(slot.frame);
    }
    brixGraphicsDepthCalibrationRelease(slot.calibration);
    if (depth) {
        brixGraphicsDepthMapRelease(depth);
    }
    brixGraphicsDepthCalibrationRelease(calibration);
    CVPixelBufferPoolRef pools[4] = {copyPool, videoPool, depthPool, confidencePool};
    for (CVPixelBufferPoolRef pool : pools) {
        if (pool) {
            CVPixelBufferPoolRelease(pool);
        }
    }
    if (eventWrite >= 0) {
        close(eventWrite);
    }
}

static BxARHandle*
handleOf(void* pointer) {
    return static_cast<BxARHandle*>(pointer);
}

int64_t
bxARHostNanos() {
    static mach_timebase_info_data_t timebase;
    if (timebase.denom == 0) {
        mach_timebase_info(&timebase);
    }
    return static_cast<int64_t>(mach_absolute_time() * timebase.numer / timebase.denom);
}

BxARConfig
bxARConfigOf(BxARState& state) {
    std::lock_guard<std::mutex> guard(state.configLock);
    return state.config;
}

static void
postEvent(BxARState& state, BxAREvent event) {
    {
        std::lock_guard<std::mutex> guard(state.eventLock);
        state.events.push_back(std::move(event));
    }
    if (state.eventWrite >= 0) {
        uint8_t signal = 1;
        ssize_t written = write(state.eventWrite, &signal, 1);
        (void)written;
    }
}

void
bxARPost(BxARState& state, int32_t kind, int32_t code) {
    BxAREvent event;
    event.kind = kind;
    event.code = code;
    postEvent(state, event);
}

void
bxARSetStatus(BxARState& state, int32_t status) {
    if (state.status.exchange(status, std::memory_order_acq_rel) != status) {
        bxARPost(state, kBxAREventStatus, status);
    }
}

void
bxARFail(BxARState& state, int32_t code, NSString* message) {
    BxAREvent event;
    event.kind = kBxAREventError;
    event.code = code;
    event.message = message ? std::string(message.UTF8String ?: "") : std::string();
    postEvent(state, event);
    bxARSetStatus(state, kBxARStatusFailed);
}

void
bxARSetTracking(BxARState& state, int32_t tracking, int32_t reason) {
    bool changed = state.tracking.exchange(tracking, std::memory_order_acq_rel) != tracking;
    changed = state.reason.exchange(reason, std::memory_order_acq_rel) != reason || changed;
    if (changed) {
        bxARPost(state, kBxAREventTracking, tracking);
    }
}

static bool
matches(CFTypeRef value, CFStringRef key) {
    return value && CFGetTypeID(value) == CFStringGetTypeID() && CFEqual(value, key);
}

static int32_t
attachmentOf(CVPixelBufferRef buffer, CFStringRef key, int32_t fallback, int32_t (^map)(CFTypeRef value)) {
    CFTypeRef value = CVBufferCopyAttachment(buffer, key, nullptr);
    int32_t found = value ? map(value) : fallback;
    if (value) {
        CFRelease(value);
    }
    return found;
}

static bool
describeImage(CVPixelBufferRef buffer, BxVideoColor& color) {
    switch (CVPixelBufferGetPixelFormatType(buffer)) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            color.layout = kBxVideoLayoutYCbCr420_8;
            color.range = kBxVideoRangeVideo;
            break;
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            color.layout = kBxVideoLayoutYCbCr420_8;
            color.range = kBxVideoRangeFull;
            break;
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            color.layout = kBxVideoLayoutYCbCr420_10;
            color.range = kBxVideoRangeVideo;
            break;
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            color.layout = kBxVideoLayoutYCbCr420_10;
            color.range = kBxVideoRangeFull;
            break;
        case kCVPixelFormatType_32BGRA:
            color.layout = kBxVideoLayoutBGRA8;
            color.range = kBxVideoRangeFull;
            break;
        default:
            return false;
    }
    color.width = static_cast<int32_t>(CVPixelBufferGetWidth(buffer));
    color.height = static_cast<int32_t>(CVPixelBufferGetHeight(buffer));
    color.matrix = attachmentOf(buffer, kCVImageBufferYCbCrMatrixKey, kBxVideoMatrixBT601, ^int32_t(CFTypeRef value) {
        if (matches(value, kCVImageBufferYCbCrMatrix_ITU_R_709_2)) {
            return kBxVideoMatrixBT709;
        }
        return matches(value, kCVImageBufferYCbCrMatrix_ITU_R_2020) ? kBxVideoMatrixBT2020 : kBxVideoMatrixBT601;
    });
    color.primaries = attachmentOf(buffer, kCVImageBufferColorPrimariesKey, kBxVideoPrimariesBT709, ^int32_t(CFTypeRef value) {
        if (matches(value, kCVImageBufferColorPrimaries_P3_D65) || matches(value, kCVImageBufferColorPrimaries_DCI_P3)) {
            return kBxVideoPrimariesDisplayP3;
        }
        return matches(value, kCVImageBufferColorPrimaries_ITU_R_2020) ? kBxVideoPrimariesBT2020 : kBxVideoPrimariesBT709;
    });
    int32_t fallback = color.layout == kBxVideoLayoutBGRA8 ? kBxVideoTransferSRGB : kBxVideoTransferBT709;
    color.transfer = attachmentOf(buffer, kCVImageBufferTransferFunctionKey, fallback, ^int32_t(CFTypeRef value) {
        if (matches(value, kCVImageBufferTransferFunction_sRGB)) {
            return kBxVideoTransferSRGB;
        }
        if (matches(value, kCVImageBufferTransferFunction_ITU_R_2100_HLG)) {
            return kBxVideoTransferHLG;
        }
        if (matches(value, kCVImageBufferTransferFunction_Linear)) {
            return kBxVideoTransferLinear;
        }
        return kBxVideoTransferBT709;
    });
    return true;
}

static CVPixelBufferPoolRef
makePool(OSType pixel, int32_t width, int32_t height, int32_t minimum) {
    NSDictionary* attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(pixel),
        (id)kCVPixelBufferWidthKey: @(width),
        (id)kCVPixelBufferHeightKey: @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    NSDictionary* options = @{(id)kCVPixelBufferPoolMinimumBufferCountKey: @(minimum)};
    CVPixelBufferPoolRef pool = nullptr;
    if (CVPixelBufferPoolCreate(nullptr, (__bridge CFDictionaryRef)options, (__bridge CFDictionaryRef)attributes, &pool) != kCVReturnSuccess) {
        return nullptr;
    }
    return pool;
}

static bool
poolFits(CVPixelBufferPoolRef pool, OSType pixel, int32_t width, int32_t height) {
    NSDictionary* attributes = (__bridge NSDictionary*)CVPixelBufferPoolGetPixelBufferAttributes(pool);
    return [attributes[(id)kCVPixelBufferPixelFormatTypeKey] unsignedIntValue] == pixel &&
        [attributes[(id)kCVPixelBufferWidthKey] intValue] == width && [attributes[(id)kCVPixelBufferHeightKey] intValue] == height;
}

static CVPixelBufferRef
surfaceCopy(BxARState& state, CVPixelBufferRef image) {
    OSType pixel = CVPixelBufferGetPixelFormatType(image);
    int32_t width = static_cast<int32_t>(CVPixelBufferGetWidth(image));
    int32_t height = static_cast<int32_t>(CVPixelBufferGetHeight(image));
    if (state.copyPool && !poolFits(state.copyPool, pixel, width, height)) {
        CVPixelBufferPoolRelease(state.copyPool);
        state.copyPool = nullptr;
    }
    if (!state.copyPool) {
        state.copyPool = makePool(pixel, width, height, 6);
    }
    CVPixelBufferRef copy = nullptr;
    if (!state.copyPool || CVPixelBufferPoolCreatePixelBuffer(nullptr, state.copyPool, &copy) != kCVReturnSuccess || !copy) {
        return nullptr;
    }
    CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(copy, 0);
    size_t planes = std::max<size_t>(CVPixelBufferGetPlaneCount(image), 1);
    for (size_t plane = 0; plane < planes; ++plane) {
        bool planar = CVPixelBufferIsPlanar(image);
        const uint8_t* from = static_cast<const uint8_t*>(planar ? CVPixelBufferGetBaseAddressOfPlane(image, plane) : CVPixelBufferGetBaseAddress(image));
        uint8_t* to = static_cast<uint8_t*>(planar ? CVPixelBufferGetBaseAddressOfPlane(copy, plane) : CVPixelBufferGetBaseAddress(copy));
        size_t fromRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(image, plane) : CVPixelBufferGetBytesPerRow(image);
        size_t toRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(copy, plane) : CVPixelBufferGetBytesPerRow(copy);
        size_t rows = planar ? CVPixelBufferGetHeightOfPlane(image, plane) : CVPixelBufferGetHeight(image);
        for (size_t row = 0; from && to && row < rows; ++row) {
            std::memcpy(to + row * toRow, from + row * fromRow, std::min(fromRow, toRow));
        }
    }
    CVPixelBufferUnlockBaseAddress(copy, 0);
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    CVBufferPropagateAttachments(image, copy);
    return copy;
}

static void
releaseImage(void* owner) {
    CVPixelBufferRelease(static_cast<CVPixelBufferRef>(owner));
}

static void*
wrapImage(BxARState& state, CVPixelBufferRef image) {
    BxVideoColor color;
    if (!image || !describeImage(image, color)) {
        return nullptr;
    }
    CVPixelBufferRef held = CVPixelBufferGetIOSurface(image) ? CVPixelBufferRetain(image) : surfaceCopy(state, image);
    if (!held) {
        return nullptr;
    }
    void* frame = brixGraphicsVideoFrameCreate(
        CVPixelBufferGetIOSurface(held),
        held,
        releaseImage,
        color.layout,
        color.range,
        color.matrix,
        color.primaries,
        color.transfer
    );
    if (!frame) {
        CVPixelBufferRelease(held);
    }
    return frame;
}

static void
releaseDepthOwner(void* pointer) {
    BxARDepthOwner* owner = static_cast<BxARDepthOwner*>(pointer);
    CVPixelBufferRef buffers[2] = {owner->depth, owner->confidence};
    for (CVPixelBufferRef buffer : buffers) {
        if (buffer) {
            CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
            CVPixelBufferRelease(buffer);
        }
    }
    delete owner;
}

static void*
wrapDepth(CVPixelBufferRef depth, CVPixelBufferRef confidence) {
    if (!depth || CVPixelBufferGetPixelFormatType(depth) != kCVPixelFormatType_DepthFloat32) {
        return nullptr;
    }
    if (confidence && (CVPixelBufferGetPixelFormatType(confidence) != kCVPixelFormatType_OneComponent8 ||
            CVPixelBufferGetWidth(confidence) != CVPixelBufferGetWidth(depth) ||
            CVPixelBufferGetHeight(confidence) != CVPixelBufferGetHeight(depth))) {
        confidence = nullptr;
    }
    BxARDepthOwner* owner = new BxARDepthOwner();
    owner->depth = CVPixelBufferRetain(depth);
    CVPixelBufferLockBaseAddress(depth, kCVPixelBufferLock_ReadOnly);
    if (confidence) {
        owner->confidence = CVPixelBufferRetain(confidence);
        CVPixelBufferLockBaseAddress(confidence, kCVPixelBufferLock_ReadOnly);
    }
    void* map = brixGraphicsDepthMapCreate(
        static_cast<const float*>(CVPixelBufferGetBaseAddress(depth)),
        static_cast<int64_t>(CVPixelBufferGetBytesPerRow(depth)),
        confidence ? static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(confidence)) : nullptr,
        confidence ? static_cast<int64_t>(CVPixelBufferGetBytesPerRow(confidence)) : 0,
        static_cast<int32_t>(CVPixelBufferGetWidth(depth)),
        static_cast<int32_t>(CVPixelBufferGetHeight(depth)),
        owner,
        releaseDepthOwner
    );
    if (!map) {
        releaseDepthOwner(owner);
    }
    return map;
}

static void
keepCalibration(BxARState& state, const double* intrinsics, double width, double height) {
    if (state.calibration && brixGraphicsDepthCalibrationMatches(state.calibration, intrinsics, width, height)) {
        return;
    }
    void* made = brixGraphicsDepthCalibrationCreate(intrinsics, nullptr, width, height, 0, width / 2, height / 2, nullptr, 0, nullptr, 0);
    if (made) {
        brixGraphicsDepthCalibrationRelease(state.calibration);
        state.calibration = made;
    }
}

void
bxARPublish(BxARState& state, const BxARPicture& picture) {
    if (state.closing.load(std::memory_order_acquire)) {
        return;
    }
    void* frame = wrapImage(state, picture.image);
    if (!frame) {
        state.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    keepCalibration(state, picture.intrinsics, picture.width, picture.height);
    uint64_t serial = state.published.load(std::memory_order_relaxed) + 1;
    void* map = picture.depth ? wrapDepth(picture.depth, picture.confidence) : nullptr;
    uint64_t depthSerial = state.depthPublished.load(std::memory_order_relaxed);
    if (map) {
        depthSerial += 1;
        brixGraphicsDepthMapDescribe(map, depthSerial, picture.time, serial, kBxDepthAccuracyAbsolute, picture.smoothed, state.calibration);
    }
    state.width.store(static_cast<int32_t>(CVPixelBufferGetWidth(picture.image)), std::memory_order_release);
    state.height.store(static_cast<int32_t>(CVPixelBufferGetHeight(picture.image)), std::memory_order_release);
    brixGraphicsDepthCalibrationRetain(state.calibration);
    os_unfair_lock_lock(&state.slotLock);
    void* replacedFrame = state.slot.frame;
    void* replacedCalibration = state.slot.calibration;
    void* replacedDepth = map ? state.depth : nullptr;
    state.slot.frame = frame;
    state.slot.calibration = state.calibration;
    state.slot.serial = serial;
    state.slot.time = picture.time;
    state.slot.angle = picture.angle;
    state.slot.tracking = picture.tracking;
    state.slot.reason = picture.reason;
    std::copy(picture.pose, picture.pose + 16, state.slot.pose);
    if (map) {
        state.depth = map;
    }
    os_unfair_lock_unlock(&state.slotLock);
    state.published.store(serial, std::memory_order_release);
    if (map) {
        state.depthPublished.store(depthSerial, std::memory_order_release);
    }
    if (replacedFrame) {
        brixGraphicsVideoFrameRelease(replacedFrame);
    }
    brixGraphicsDepthCalibrationRelease(replacedCalibration);
    if (replacedDepth) {
        brixGraphicsDepthMapRelease(replacedDepth);
    }
    bxARSetTracking(state, picture.tracking, picture.reason);
}

static void
clearDepthSlot(BxARState& state) {
    os_unfair_lock_lock(&state.slotLock);
    void* replaced = state.depth;
    state.depth = nullptr;
    os_unfair_lock_unlock(&state.slotLock);
    if (replaced) {
        brixGraphicsDepthMapRelease(replaced);
    }
}

void
bxARPutMesh(BxARState& state, const std::shared_ptr<const BxARMesh>& mesh) {
    {
        std::lock_guard<std::mutex> guard(state.meshLock);
        state.meshes[mesh->id] = mesh;
    }
    state.meshSerial.fetch_add(1, std::memory_order_acq_rel);
    bxARPost(state, kBxAREventMesh, 0);
}

void
bxARRemoveMesh(BxARState& state, const std::string& identifier) {
    {
        std::lock_guard<std::mutex> guard(state.meshLock);
        if (!state.meshes.erase(identifier)) {
            return;
        }
    }
    state.meshSerial.fetch_add(1, std::memory_order_acq_rel);
    bxARPost(state, kBxAREventMesh, 0);
}

void
bxARClearMeshes(BxARState& state) {
    {
        std::lock_guard<std::mutex> guard(state.meshLock);
        if (state.meshes.empty()) {
            return;
        }
        state.meshes.clear();
    }
    state.meshSerial.fetch_add(1, std::memory_order_acq_rel);
    bxARPost(state, kBxAREventMesh, 0);
}

static BxVector
plus(BxVector left, BxVector right) {
    BxVector sum = {left.x + right.x, left.y + right.y, left.z + right.z};
    return sum;
}

static BxVector
minus(BxVector left, BxVector right) {
    BxVector difference = {left.x - right.x, left.y - right.y, left.z - right.z};
    return difference;
}

static BxVector
times(BxVector vector, double scale) {
    BxVector scaled = {vector.x * scale, vector.y * scale, vector.z * scale};
    return scaled;
}

static double
dot(BxVector left, BxVector right) {
    return left.x * right.x + left.y * right.y + left.z * right.z;
}

static BxVector
cross(BxVector left, BxVector right) {
    BxVector product = {
        left.y * right.z - left.z * right.y,
        left.z * right.x - left.x * right.z,
        left.x * right.y - left.y * right.x,
    };
    return product;
}

static BxVector
unit(BxVector vector) {
    double length = std::sqrt(dot(vector, vector));
    return length > 0 ? times(vector, 1 / length) : vector;
}

static BxSyntheticView
syntheticView(double seconds, int32_t angle) {
    double theta = 0.35 * seconds;
    BxVector position = {1.7 * std::sin(theta), 1.35 + 0.08 * std::sin(seconds * 0.9), 1.7 * std::cos(theta)};
    BxVector target = {0, kBxSphereRadius, 0};
    BxVector worldUp = {0, 1, 0};
    BxVector forward = unit(minus(target, position));
    BxVector right = unit(cross(forward, worldUp));
    BxVector up = cross(right, forward);
    double radians = angle * M_PI / 180;
    BxSyntheticView view;
    view.position = position;
    view.forward = forward;
    view.right = minus(times(right, std::cos(radians)), times(up, std::sin(radians)));
    view.up = plus(times(right, std::sin(radians)), times(up, std::cos(radians)));
    return view;
}

static void
poseOf(const BxSyntheticView& view, double* pose) {
    BxVector back = times(view.forward, -1);
    double values[16] = {
        view.right.x, view.right.y, view.right.z, 0,
        view.up.x, view.up.y, view.up.z, 0,
        back.x, back.y, back.z, 0,
        view.position.x, view.position.y, view.position.z, 1,
    };
    std::copy(values, values + 16, pose);
}

static BxVector
rayOf(const BxSyntheticView& view, double x, double y) {
    return plus(plus(times(view.right, x), times(view.up, -y)), view.forward);
}

static BxSyntheticHit
trace(BxVector origin, BxVector direction) {
    BxSyntheticHit hit;
    double limits[3][2] = {{-kBxRoomHalf, kBxRoomHalf}, {0, kBxRoomHeight}, {-kBxRoomHalf, kBxRoomHalf}};
    double starts[3] = {origin.x, origin.y, origin.z};
    double steps[3] = {direction.x, direction.y, direction.z};
    for (int axis = 0; axis < 3; ++axis) {
        if (steps[axis] == 0) {
            continue;
        }
        double bound = steps[axis] > 0 ? limits[axis][1] : limits[axis][0];
        double distance = (bound - starts[axis]) / steps[axis];
        if (distance > 0 && distance < hit.distance) {
            hit.distance = distance;
            BxVector normal = {0, 0, 0};
            if (axis == 0) {
                normal.x = steps[axis] > 0 ? -1 : 1;
                hit.surface = kBxSurfaceWallX;
            } else if (axis == 1) {
                normal.y = steps[axis] > 0 ? -1 : 1;
                hit.surface = steps[axis] > 0 ? kBxSurfaceCeiling : kBxSurfaceFloor;
            } else {
                normal.z = steps[axis] > 0 ? -1 : 1;
                hit.surface = kBxSurfaceWallZ;
            }
            hit.normal = normal;
        }
    }
    BxVector center = {0, kBxSphereRadius, 0};
    BxVector offset = minus(origin, center);
    double a = dot(direction, direction);
    double b = dot(offset, direction);
    double c = dot(offset, offset) - kBxSphereRadius * kBxSphereRadius;
    double reach = b * b - a * c;
    if (reach > 0) {
        double distance = (-b - std::sqrt(reach)) / a;
        if (distance > 0 && distance < hit.distance) {
            hit.distance = distance;
            hit.surface = kBxSurfaceSphere;
            hit.normal = unit(minus(plus(origin, times(direction, distance)), center));
        }
    }
    hit.point = plus(origin, times(direction, hit.distance));
    return hit;
}

static void
shade(const BxSyntheticHit& hit, double* rgb) {
    double red = 200;
    double green = 200;
    double blue = 200;
    switch (hit.surface) {
        case kBxSurfaceFloor: {
            bool light = (static_cast<int64_t>(std::floor(hit.point.x / 0.5)) + static_cast<int64_t>(std::floor(hit.point.z / 0.5))) & 1;
            red = light ? 196 : 92;
            green = light ? 184 : 86;
            blue = light ? 168 : 80;
            break;
        }
        case kBxSurfaceWallX:
        case kBxSurfaceWallZ: {
            double along = hit.surface == kBxSurfaceWallX ? hit.point.z : hit.point.x;
            double seam = std::fabs(along - std::round(along)) < 0.02 ? 0.7 : 1.0;
            red = (hit.surface == kBxSurfaceWallX ? 112 : 124) * seam;
            green = (hit.surface == kBxSurfaceWallX ? 142 : 164) * seam;
            blue = (hit.surface == kBxSurfaceWallX ? 176 : 124) * seam;
            break;
        }
        case kBxSurfaceCeiling:
            red = 226;
            green = 226;
            blue = 232;
            break;
        default: {
            BxVector light = unit(BxVector{0.4, 1, 0.3});
            double lit = 0.35 + 0.65 * std::max(0.0, dot(hit.normal, light));
            red = 236 * lit;
            green = 124 * lit;
            blue = 44 * lit;
            break;
        }
    }
    rgb[0] = red;
    rgb[1] = green;
    rgb[2] = blue;
}

static uint8_t
byteOf(double value) {
    return static_cast<uint8_t>(std::lround(std::min(255.0, std::max(0.0, value))));
}

static void
drawVideo(CVPixelBufferRef buffer, const BxSyntheticView& view) {
    CVPixelBufferLockBaseAddress(buffer, 0);
    uint8_t* luma = static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(buffer, 0));
    uint8_t* chroma = static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(buffer, 1));
    size_t lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0);
    size_t chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1);
    double rgb[3];
    for (int32_t row = 0; luma && chroma && row < kBxSyntheticVideoHeight; ++row) {
        for (int32_t column = 0; column < kBxSyntheticVideoWidth; ++column) {
            double x = (column + 0.5 - kBxSyntheticVideoWidth / 2.0) / kBxSyntheticFocal;
            double y = (row + 0.5 - kBxSyntheticVideoHeight / 2.0) / kBxSyntheticFocal;
            shade(trace(view.position, rayOf(view, x, y)), rgb);
            luma[lumaRow * row + column] = byteOf(0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]);
            if ((row & 1) == 0 && (column & 1) == 0) {
                uint8_t* pair = chroma + chromaRow * (row / 2) + column;
                pair[0] = byteOf(128 - 0.168736 * rgb[0] - 0.331264 * rgb[1] + 0.5 * rgb[2]);
                pair[1] = byteOf(128 + 0.5 * rgb[0] - 0.418688 * rgb[1] - 0.081312 * rgb[2]);
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
}

static void
drawDepth(CVPixelBufferRef depth, CVPixelBufferRef confidence, const BxSyntheticView& view) {
    CVPixelBufferLockBaseAddress(depth, 0);
    CVPixelBufferLockBaseAddress(confidence, 0);
    uint8_t* meters = static_cast<uint8_t*>(CVPixelBufferGetBaseAddress(depth));
    uint8_t* levels = static_cast<uint8_t*>(CVPixelBufferGetBaseAddress(confidence));
    size_t metersRow = CVPixelBufferGetBytesPerRow(depth);
    size_t levelsRow = CVPixelBufferGetBytesPerRow(confidence);
    double scale = static_cast<double>(kBxSyntheticVideoWidth) / kBxSyntheticDepthWidth;
    for (int32_t row = 0; meters && levels && row < kBxSyntheticDepthHeight; ++row) {
        float* line = reinterpret_cast<float*>(meters + metersRow * row);
        for (int32_t column = 0; column < kBxSyntheticDepthWidth; ++column) {
            double x = ((column + 0.5) * scale - kBxSyntheticVideoWidth / 2.0) / kBxSyntheticFocal;
            double y = ((row + 0.5) * scale - kBxSyntheticVideoHeight / 2.0) / kBxSyntheticFocal;
            BxVector ray = rayOf(view, x, y);
            BxSyntheticHit hit = trace(view.position, ray);
            line[column] = static_cast<float>(hit.distance);
            int32_t level = kBxDepthConfidenceHigh;
            if (hit.distance > 4.5) {
                level = kBxDepthConfidenceLow;
            } else if (hit.surface == kBxSurfaceSphere && std::fabs(dot(hit.normal, unit(ray))) < 0.35) {
                level = kBxDepthConfidenceMedium;
            }
            levels[levelsRow * row + column] = static_cast<uint8_t>(level);
        }
    }
    CVPixelBufferUnlockBaseAddress(confidence, 0);
    CVPixelBufferUnlockBaseAddress(depth, 0);
}

static void
addQuad(BxARMesh& mesh, BxVector a, BxVector b, BxVector c, BxVector d, BxVector normal, uint8_t kind) {
    uint32_t base = static_cast<uint32_t>(mesh.vertices.size() / 3);
    BxVector corners[4] = {a, b, c, d};
    for (const BxVector& corner : corners) {
        float position[3] = {static_cast<float>(corner.x), static_cast<float>(corner.y), static_cast<float>(corner.z)};
        float facing[3] = {static_cast<float>(normal.x), static_cast<float>(normal.y), static_cast<float>(normal.z)};
        mesh.vertices.insert(mesh.vertices.end(), position, position + 3);
        mesh.normals.insert(mesh.normals.end(), facing, facing + 3);
    }
    uint32_t faces[6] = {base, base + 1, base + 2, base, base + 2, base + 3};
    mesh.faces.insert(mesh.faces.end(), faces, faces + 6);
    mesh.classes.push_back(kind);
    mesh.classes.push_back(kind);
}

static std::shared_ptr<const BxARMesh>
roomMesh(bool classified) {
    std::shared_ptr<BxARMesh> mesh = std::make_shared<BxARMesh>();
    mesh->id = "synthetic-room";
    mesh->version = 1;
    double h = kBxRoomHalf;
    double top = kBxRoomHeight;
    addQuad(*mesh, {-h, 0, -h}, {-h, 0, h}, {h, 0, h}, {h, 0, -h}, {0, 1, 0}, kBxARMeshClassFloor);
    addQuad(*mesh, {-h, top, -h}, {h, top, -h}, {h, top, h}, {-h, top, h}, {0, -1, 0}, kBxARMeshClassCeiling);
    addQuad(*mesh, {-h, 0, -h}, {h, 0, -h}, {h, top, -h}, {-h, top, -h}, {0, 0, 1}, kBxARMeshClassWall);
    addQuad(*mesh, {h, 0, h}, {-h, 0, h}, {-h, top, h}, {h, top, h}, {0, 0, -1}, kBxARMeshClassWall);
    addQuad(*mesh, {-h, 0, h}, {-h, 0, -h}, {-h, top, -h}, {-h, top, h}, {1, 0, 0}, kBxARMeshClassWall);
    addQuad(*mesh, {h, 0, -h}, {h, 0, h}, {h, top, h}, {h, top, -h}, {-1, 0, 0}, kBxARMeshClassWall);
    if (!classified) {
        mesh->classes.clear();
    }
    return mesh;
}

static std::shared_ptr<const BxARMesh>
sphereMesh(bool classified) {
    std::shared_ptr<BxARMesh> mesh = std::make_shared<BxARMesh>();
    mesh->id = "synthetic-sphere";
    mesh->version = 1;
    mesh->transform[13] = kBxSphereRadius;
    const int32_t rings = 8;
    const int32_t segments = 16;
    for (int32_t ring = 0; ring <= rings; ++ring) {
        double polar = M_PI * ring / rings;
        for (int32_t segment = 0; segment <= segments; ++segment) {
            double around = 2 * M_PI * segment / segments;
            float normal[3] = {
                static_cast<float>(std::sin(polar) * std::cos(around)),
                static_cast<float>(std::cos(polar)),
                static_cast<float>(std::sin(polar) * std::sin(around)),
            };
            for (int axis = 0; axis < 3; ++axis) {
                mesh->vertices.push_back(static_cast<float>(normal[axis] * kBxSphereRadius));
                mesh->normals.push_back(normal[axis]);
            }
        }
    }
    for (int32_t ring = 0; ring < rings; ++ring) {
        for (int32_t segment = 0; segment < segments; ++segment) {
            uint32_t a = static_cast<uint32_t>(ring * (segments + 1) + segment);
            uint32_t b = a + static_cast<uint32_t>(segments + 1);
            uint32_t faces[6] = {a, a + 1, b, a + 1, b + 1, b};
            mesh->faces.insert(mesh->faces.end(), faces, faces + 6);
            if (classified) {
                mesh->classes.push_back(kBxARMeshClassNone);
                mesh->classes.push_back(kBxARMeshClassNone);
            }
        }
    }
    return mesh;
}

static bool
preparePools(BxARState& state) {
    if (!state.videoPool) {
        state.videoPool = makePool(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kBxSyntheticVideoWidth, kBxSyntheticVideoHeight, 6);
    }
    if (!state.depthPool) {
        state.depthPool = makePool(kCVPixelFormatType_DepthFloat32, kBxSyntheticDepthWidth, kBxSyntheticDepthHeight, 4);
    }
    if (!state.confidencePool) {
        state.confidencePool = makePool(kCVPixelFormatType_OneComponent8, kBxSyntheticDepthWidth, kBxSyntheticDepthHeight, 4);
    }
    return state.videoPool && state.depthPool && state.confidencePool;
}

static void
renderSynthetic(BxARState& state) {
    if (state.closing.load(std::memory_order_acquire) || !preparePools(state)) {
        return;
    }
    BxARConfig config = bxARConfigOf(state);
    int64_t now = bxARHostNanos();
    double seconds = (now - state.started) / 1e9;
    BxARPicture picture;
    picture.time = now;
    picture.angle = state.angle.load(std::memory_order_acquire);
    picture.width = kBxSyntheticVideoWidth;
    picture.height = kBxSyntheticVideoHeight;
    picture.tracking = seconds < 0.6 ? kBxARTrackingLimited : kBxARTrackingNormal;
    picture.reason = seconds < 0.6 ? kBxARTrackingReasonInitializing : kBxARTrackingReasonNone;
    double intrinsics[9] = {
        kBxSyntheticFocal, 0, kBxSyntheticVideoWidth / 2.0,
        0, kBxSyntheticFocal, kBxSyntheticVideoHeight / 2.0,
        0, 0, 1,
    };
    std::copy(intrinsics, intrinsics + 9, picture.intrinsics);
    BxSyntheticView view = syntheticView(seconds, picture.angle);
    poseOf(view, picture.pose);
    if (CVPixelBufferPoolCreatePixelBuffer(nullptr, state.videoPool, &picture.image) != kCVReturnSuccess || !picture.image) {
        state.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    drawVideo(picture.image, view);
    if (config.depth != kBxARDepthNone &&
            CVPixelBufferPoolCreatePixelBuffer(nullptr, state.depthPool, &picture.depth) == kCVReturnSuccess &&
            CVPixelBufferPoolCreatePixelBuffer(nullptr, state.confidencePool, &picture.confidence) == kCVReturnSuccess) {
        drawDepth(picture.depth, picture.confidence, view);
        picture.smoothed = config.depth == kBxARDepthSmoothed;
    }
    bxARPublish(state, picture);
    CVPixelBufferRef buffers[3] = {picture.image, picture.depth, picture.confidence};
    for (CVPixelBufferRef buffer : buffers) {
        if (buffer) {
            CVPixelBufferRelease(buffer);
        }
    }
    if (config.depth == kBxARDepthNone) {
        clearDepthSlot(state);
    }
    if (config.mesh && !state.meshPublished && seconds >= 1.0) {
        state.meshPublished = true;
        bxARPutMesh(state, roomMesh(config.classification));
        bxARPutMesh(state, sphereMesh(config.classification));
    } else if (!config.mesh && state.meshPublished) {
        state.meshPublished = false;
        bxARClearMeshes(state);
    }
}

static void
stopSynthetic(BxARState& state) {
    if (state.timer) {
        dispatch_source_cancel(state.timer);
        state.timer = nil;
    }
}

static void
startSynthetic(const std::shared_ptr<BxARState>& owner, bool reset) {
    BxARState& state = *owner;
    if (reset || !state.timer) {
        int64_t now = bxARHostNanos();
        dispatch_sync(state.frameQueue, ^{
            if (reset || state.started == 0) {
                state.started = now;
                state.meshPublished = false;
            }
        });
        if (reset) {
            bxARClearMeshes(state);
        }
    }
    if (state.timer) {
        return;
    }
    std::weak_ptr<BxARState> weak = owner;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, state.frameQueue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), kBxSyntheticInterval, 1000000);
    dispatch_source_set_event_handler(timer, ^{
        std::shared_ptr<BxARState> current = weak.lock();
        if (current) {
            renderSynthetic(*current);
        }
    });
    state.timer = timer;
    dispatch_resume(timer);
    bxARSetStatus(state, kBxARStatusRunning);
}

static bool
lacksUsageDescription() {
#if TARGET_OS_IPHONE
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"NSCameraUsageDescription"] == nil;
#else
    return false;
#endif
}

static void
run(const std::shared_ptr<BxARState>& owner, bool reset) {
    BxARState& state = *owner;
    if (state.closing.load(std::memory_order_acquire) || !state.wantsRunning) {
        return;
    }
    if (state.synthetic.load(std::memory_order_acquire)) {
        startSynthetic(owner, reset);
        return;
    }
    if (!(bxARKitSupport() & kBxARSupportsWorldTracking)) {
        bxARFail(state, kBxARErrorUnsupported, @"World tracking is not supported on this device");
        return;
    }
    if (lacksUsageDescription()) {
        bxARFail(state, kBxARErrorAccessDenied, @"The app has no camera usage description");
        return;
    }
    if (state.status.load(std::memory_order_acquire) != kBxARStatusRunning) {
        bxARSetStatus(state, kBxARStatusStarting);
    }
    if (reset) {
        bxARClearMeshes(state);
    }
    bxARKitRun(owner, bxARConfigOf(state), reset);
}

#if TARGET_OS_IPHONE
static int32_t
interfaceAngle(CALayer* layer) {
    UIInterfaceOrientation orientation = UIInterfaceOrientationPortrait;
    for (CALayer* current = layer; current; current = current.superlayer) {
        id delegate = current.delegate;
        if ([delegate isKindOfClass:UIView.class]) {
            UIWindowScene* scene = static_cast<UIView*>(delegate).window.windowScene;
            if (scene) {
                orientation = scene.effectiveGeometry.interfaceOrientation;
            }
            break;
        }
    }
    switch (orientation) {
        case UIInterfaceOrientationPortraitUpsideDown:
            return 270;
        case UIInterfaceOrientationLandscapeLeft:
            return 180;
        case UIInterfaceOrientationLandscapeRight:
            return 0;
        default:
            return 90;
    }
}
#endif

static void
refreshAngle(BxARState& state) {
#if TARGET_OS_IPHONE
    CALayer* layer = state.layer;
    if (layer && NSThread.isMainThread) {
        state.angle.store(interfaceAngle(layer), std::memory_order_release);
    }
#else
    (void)state;
#endif
}

extern "C" bool
brixARPrefersSynthetic(void) {
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
    return false;
#else
    return true;
#endif
}

extern "C" int32_t
brixARGetSupport(bool synthetic) {
    if (synthetic || brixARPrefersSynthetic()) {
        return kBxARSupportsWorldTracking | kBxARSupportsSceneDepth | kBxARSupportsSmoothedDepth | kBxARSupportsSceneMesh |
            kBxARSupportsMeshClassification;
    }
    return bxARKitSupport();
}

extern "C" void*
brixARSessionCreate(bool synthetic) {
    BxARHandle* handle = new BxARHandle();
    std::shared_ptr<BxARState> state = std::make_shared<BxARState>();
    state->sessionQueue = dispatch_queue_create("brix.ar.session", DISPATCH_QUEUE_SERIAL);
    state->frameQueue = dispatch_queue_create(
        "brix.ar.frames",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0)
    );
    state->synthetic.store(synthetic || brixARPrefersSynthetic(), std::memory_order_release);
    int ends[2];
    if (pipe(ends) == 0) {
        for (int end : ends) {
            fcntl(end, F_SETFD, FD_CLOEXEC);
            fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK);
        }
        fcntl(ends[1], F_SETNOSIGPIPE, 1);
        handle->eventRead = ends[0];
        state->eventWrite = ends[1];
    }
    handle->state = state;
    return handle;
}

extern "C" void
brixARSessionRelease(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxARState> owner = handle->state;
    owner->closing.store(true, std::memory_order_release);
    dispatch_async(owner->sessionQueue, ^{
        owner->wantsRunning = false;
        stopSynthetic(*owner);
        bxARKitRelease(*owner);
    });
    delete handle;
}

extern "C" bool
brixARSessionIsSynthetic(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle && handle->state->synthetic.load(std::memory_order_acquire);
}

extern "C" int32_t
brixARSessionGetSupport(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? brixARGetSupport(handle->state->synthetic.load(std::memory_order_acquire)) : 0;
}

extern "C" void
brixARSessionConfigure(void* pointer, int32_t depth, bool mesh, bool classification) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxARState> owner = handle->state;
    {
        std::lock_guard<std::mutex> guard(owner->configLock);
        if (owner->config.depth == depth && owner->config.mesh == mesh && owner->config.classification == classification) {
            return;
        }
        owner->config.depth = depth;
        owner->config.mesh = mesh;
        owner->config.classification = classification && mesh;
    }
    dispatch_async(owner->sessionQueue, ^{
        if (!owner->synthetic.load(std::memory_order_acquire) && owner->wantsRunning) {
            run(owner, false);
        }
    });
}

extern "C" void
brixARSessionStart(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxARState> owner = handle->state;
    dispatch_async(owner->sessionQueue, ^{
        owner->wantsRunning = true;
        run(owner, false);
    });
}

extern "C" void
brixARSessionStop(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxARState> owner = handle->state;
    dispatch_async(owner->sessionQueue, ^{
        owner->wantsRunning = false;
        stopSynthetic(*owner);
        bxARKitPause(*owner);
        int32_t status = owner->status.load(std::memory_order_acquire);
        if (status != kBxARStatusIdle && status != kBxARStatusFailed) {
            bxARSetStatus(*owner, kBxARStatusStopped);
        }
    });
}

extern "C" void
brixARSessionReset(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxARState> owner = handle->state;
    dispatch_async(owner->sessionQueue, ^{
        run(owner, true);
    });
}

extern "C" void
brixARSessionSetPreviewLayer(void* pointer, void* layer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    handle->state->layer = (__bridge CALayer*)layer;
    refreshAngle(*handle->state);
}

extern "C" int32_t
brixARSessionGetEventDescriptor(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->eventRead : -1;
}

extern "C" int32_t
brixARSessionDrainEvents(int32_t descriptor) {
    uint8_t bytes[64];
    int32_t total = 0;
    bool any = false;
    while (true) {
        ssize_t count = read(descriptor, bytes, sizeof(bytes));
        if (count > 0) {
            any = true;
            total += static_cast<int32_t>(count);
        } else if (count == 0) {
            return any ? total : -1;
        } else if (errno != EINTR) {
            return total;
        }
    }
}

extern "C" bool
brixARSessionNextEvent(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return false;
    }
    BxARState& state = *handle->state;
    std::lock_guard<std::mutex> guard(state.eventLock);
    if (state.events.empty()) {
        return false;
    }
    handle->current = std::move(state.events.front());
    state.events.pop_front();
    return true;
}

extern "C" int32_t
brixARSessionGetEventKind(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->current.kind : 0;
}

extern "C" int32_t
brixARSessionGetEventCode(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->current.code : 0;
}

extern "C" const char*
brixARSessionGetEventMessage(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->current.message.c_str() : "";
}

extern "C" int32_t
brixARSessionGetStatus(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->status.load(std::memory_order_acquire) : kBxARStatusIdle;
}

extern "C" int32_t
brixARSessionGetTracking(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->tracking.load(std::memory_order_acquire) : kBxARTrackingNotAvailable;
}

extern "C" int32_t
brixARSessionGetTrackingReason(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->reason.load(std::memory_order_acquire) : kBxARTrackingReasonNone;
}

extern "C" uint64_t
brixARSessionGetFrameSerial(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->published.load(std::memory_order_acquire) : 0;
}

extern "C" uint64_t
brixARSessionGetFramesDropped(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->dropped.load(std::memory_order_relaxed) : 0;
}

extern "C" int32_t
brixARSessionGetFrameWidth(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->width.load(std::memory_order_acquire) : 0;
}

extern "C" int32_t
brixARSessionGetFrameHeight(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->height.load(std::memory_order_acquire) : 0;
}

static uint64_t
takeSlot(BxARHandle& handle, bool withFrame, void** frame) {
    BxARState& state = *handle.state;
    refreshAngle(state);
    void* previous = handle.taken.calibration;
    os_unfair_lock_lock(&state.slotLock);
    BxARFrameSlot slot = state.slot;
    if (withFrame && slot.frame) {
        brixGraphicsVideoFrameRetain(slot.frame);
    }
    brixGraphicsDepthCalibrationRetain(slot.calibration);
    os_unfair_lock_unlock(&state.slotLock);
    brixGraphicsDepthCalibrationRelease(previous);
    if (frame) {
        *frame = withFrame ? slot.frame : nullptr;
    }
    slot.frame = nullptr;
    handle.taken = slot;
    return slot.serial;
}

extern "C" void*
brixARSessionTakeFrame(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return nullptr;
    }
    void* frame = nullptr;
    takeSlot(*handle, true, &frame);
    return frame;
}

extern "C" uint64_t
brixARSessionPeek(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? takeSlot(*handle, false, nullptr) : 0;
}

extern "C" uint64_t
brixARSessionGetTakenSerial(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->taken.serial : 0;
}

extern "C" int64_t
brixARSessionGetTakenTime(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->taken.time : 0;
}

extern "C" int32_t
brixARSessionGetTakenAngle(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->taken.angle : 0;
}

extern "C" int32_t
brixARSessionGetTakenTracking(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->taken.tracking : kBxARTrackingNotAvailable;
}

extern "C" int32_t
brixARSessionGetTakenTrackingReason(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->taken.reason : kBxARTrackingReasonNone;
}

extern "C" double
brixARSessionGetTakenPose(void* pointer, int32_t index) {
    BxARHandle* handle = handleOf(pointer);
    return handle && index >= 0 && index < 16 ? handle->taken.pose[index] : 0;
}

extern "C" void*
brixARSessionGetTakenCalibration(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->taken.calibration : nullptr;
}

extern "C" uint64_t
brixARSessionGetDepthSerial(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->depthPublished.load(std::memory_order_acquire) : 0;
}

extern "C" void*
brixARSessionTakeDepth(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return nullptr;
    }
    BxARState& state = *handle->state;
    os_unfair_lock_lock(&state.slotLock);
    void* map = state.depth ? brixGraphicsDepthMapRetain(state.depth) : nullptr;
    os_unfair_lock_unlock(&state.slotLock);
    return map;
}

extern "C" uint64_t
brixARSessionGetMeshSerial(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    return handle ? handle->state->meshSerial.load(std::memory_order_acquire) : 0;
}

extern "C" int32_t
brixARSessionCopyMeshes(void* pointer) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle) {
        return 0;
    }
    BxARState& state = *handle->state;
    handle->meshes.clear();
    std::lock_guard<std::mutex> guard(state.meshLock);
    for (const auto& entry : state.meshes) {
        handle->meshes.push_back(entry.second);
    }
    return static_cast<int32_t>(handle->meshes.size());
}

static const BxARMesh*
meshAt(void* pointer, int32_t mesh) {
    BxARHandle* handle = handleOf(pointer);
    if (!handle || mesh < 0 || static_cast<size_t>(mesh) >= handle->meshes.size()) {
        return nullptr;
    }
    return handle->meshes[static_cast<size_t>(mesh)].get();
}

template <typename Value>
static int64_t
copyValues(const std::vector<Value>& from, Value* into, int64_t count) {
    if (!into || count < static_cast<int64_t>(from.size())) {
        return 0;
    }
    std::copy(from.begin(), from.end(), into);
    return static_cast<int64_t>(from.size());
}

extern "C" const char*
brixARSessionGetMeshId(void* pointer, int32_t mesh) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? found->id.c_str() : "";
}

extern "C" uint64_t
brixARSessionGetMeshVersion(void* pointer, int32_t mesh) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? found->version : 0;
}

extern "C" double
brixARSessionGetMeshTransform(void* pointer, int32_t mesh, int32_t index) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found && index >= 0 && index < 16 ? found->transform[index] : 0;
}

extern "C" int32_t
brixARSessionGetMeshVertexCount(void* pointer, int32_t mesh) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? static_cast<int32_t>(found->vertices.size() / 3) : 0;
}

extern "C" int32_t
brixARSessionGetMeshFaceCount(void* pointer, int32_t mesh) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? static_cast<int32_t>(found->faces.size() / 3) : 0;
}

extern "C" bool
brixARSessionHasMeshClassification(void* pointer, int32_t mesh) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found && !found->classes.empty();
}

extern "C" int64_t
brixARSessionCopyMeshVertices(void* pointer, int32_t mesh, float* values, int64_t count) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? copyValues(found->vertices, values, count) : 0;
}

extern "C" int64_t
brixARSessionCopyMeshNormals(void* pointer, int32_t mesh, float* values, int64_t count) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? copyValues(found->normals, values, count) : 0;
}

extern "C" int64_t
brixARSessionCopyMeshFaces(void* pointer, int32_t mesh, uint32_t* values, int64_t count) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? copyValues(found->faces, values, count) : 0;
}

extern "C" int64_t
brixARSessionCopyMeshClassification(void* pointer, int32_t mesh, uint8_t* values, int64_t count) {
    const BxARMesh* found = meshAt(pointer, mesh);
    return found ? copyValues(found->classes, values, count) : 0;
}
