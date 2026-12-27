#include "include/BxCamera.h"
#include "include/BxCameraDepth.h"
#include "BxCameraDepth.h"
#include "BxCameraInternal.h"
#include "BxGraphics/BxGraphics.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <TargetConditionals.h>
#include <dispatch/dispatch.h>
#include <os/lock.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <mutex>

static const int32_t kBxSyntheticDepthWidth = 320;
static const int64_t kBxSyntheticDepthInterval = 31000000;

struct BxDepthConfig {
    bool enabled = false;
    bool filtering = true;
    bool synchronized = true;
};

#if TARGET_OS_IPHONE
@interface BxCameraDepthReceiver : NSObject <AVCaptureDepthDataOutputDelegate, AVCaptureDataOutputSynchronizerDelegate> {
@public
    std::weak_ptr<BxCameraState> state;
}
@property(atomic, weak) AVCaptureVideoDataOutput* video;
@property(atomic, weak) AVCaptureDepthDataOutput* depthOutput;
@end
#endif

struct BxCameraDepth {
    std::mutex configLock;
    BxDepthConfig config;
    std::atomic<int32_t> mode{kBxCameraDepthOff};
    std::atomic<uint64_t> published{0};
    std::atomic<uint64_t> dropped{0};
    os_unfair_lock slotLock = OS_UNFAIR_LOCK_INIT;
    void* slot = nullptr;
    void* calibration = nullptr;
    CVPixelBufferPoolRef pool = nullptr;
    int32_t poolWidth = 0;
    int32_t poolHeight = 0;
    int64_t lastSynthetic = 0;
#if TARGET_OS_IPHONE
    AVCaptureDepthDataOutput* output = nil;
    AVCaptureDataOutputSynchronizer* synchronizer = nil;
    BxCameraDepthReceiver* receiver = nil;
#endif

    ~BxCameraDepth() {
        if (slot) {
            brixGraphicsDepthMapRelease(slot);
        }
        brixGraphicsDepthCalibrationRelease(calibration);
        if (pool) {
            CVPixelBufferPoolRelease(pool);
        }
    }
};

std::shared_ptr<BxCameraDepth>
bxCameraDepthCreate() {
    return std::make_shared<BxCameraDepth>();
}

static BxDepthConfig
configOf(BxCameraDepth& depth) {
    std::lock_guard<std::mutex> guard(depth.configLock);
    return depth.config;
}

bool
bxCameraDepthIsEnabled(BxCameraState& state) {
    return configOf(bxCameraDepthOf(state)).enabled;
}

static void
releaseDepthBuffer(void* owner) {
    CVPixelBufferRef buffer = static_cast<CVPixelBufferRef>(owner);
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferRelease(buffer);
}

static void
storeDepth(BxCameraDepth& depth, void* map) {
    os_unfair_lock_lock(&depth.slotLock);
    void* replaced = depth.slot;
    depth.slot = map;
    os_unfair_lock_unlock(&depth.slotLock);
    if (replaced) {
        brixGraphicsDepthMapRelease(replaced);
    }
}

static void
clearDepth(BxCameraDepth& depth) {
    storeDepth(depth, nullptr);
}

static void*
wrapDepth(CVPixelBufferRef buffer) {
    if (!buffer || CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_DepthFloat32) {
        return nullptr;
    }
    CVPixelBufferRetain(buffer);
    CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    void* map = brixGraphicsDepthMapCreate(
        static_cast<const float*>(CVPixelBufferGetBaseAddress(buffer)),
        static_cast<int64_t>(CVPixelBufferGetBytesPerRow(buffer)),
        nullptr,
        0,
        static_cast<int32_t>(CVPixelBufferGetWidth(buffer)),
        static_cast<int32_t>(CVPixelBufferGetHeight(buffer)),
        buffer,
        releaseDepthBuffer
    );
    if (!map) {
        releaseDepthBuffer(buffer);
    }
    return map;
}

static void
publishDepth(BxCameraDepth& depth, void* map, int64_t time, uint64_t frameSerial, int32_t accuracy, bool filtered) {
    uint64_t serial = depth.published.load(std::memory_order_relaxed) + 1;
    brixGraphicsDepthMapDescribe(map, serial, time, frameSerial, accuracy, filtered, depth.calibration);
    storeDepth(depth, map);
    depth.published.store(serial, std::memory_order_release);
}

static bool
keepsCalibration(BxCameraDepth& depth, const double* intrinsics, double width, double height) {
    return depth.calibration && brixGraphicsDepthCalibrationMatches(depth.calibration, intrinsics, width, height);
}

static void
replaceCalibration(BxCameraDepth& depth, void* made) {
    if (!made) {
        return;
    }
    brixGraphicsDepthCalibrationRelease(depth.calibration);
    depth.calibration = made;
}

static int32_t
syntheticMode(const BxDepthConfig& config) {
    if (!config.enabled) {
        return kBxCameraDepthOff;
    }
    return config.synchronized ? kBxCameraDepthSynchronized : kBxCameraDepthStreaming;
}

static bool
prepareDepthPool(BxCameraDepth& depth, int32_t width, int32_t height) {
    if (depth.pool && depth.poolWidth == width && depth.poolHeight == height) {
        return true;
    }
    if (depth.pool) {
        CVPixelBufferPoolRelease(depth.pool);
        depth.pool = nullptr;
    }
    NSDictionary* attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_DepthFloat32),
        (id)kCVPixelBufferWidthKey: @(width),
        (id)kCVPixelBufferHeightKey: @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };
    NSDictionary* options = @{(id)kCVPixelBufferPoolMinimumBufferCountKey: @4};
    CVPixelBufferPoolRef pool = nullptr;
    if (CVPixelBufferPoolCreate(nullptr, (__bridge CFDictionaryRef)options, (__bridge CFDictionaryRef)attributes, &pool) != kCVReturnSuccess) {
        return false;
    }
    depth.pool = pool;
    depth.poolWidth = width;
    depth.poolHeight = height;
    return true;
}

static double
syntheticMeters(double x, double y, double seconds) {
    double floor = 1 + 0.8 * y;
    double meters = floor > 0.05 ? 2.5 / floor : 50;
    double cx = 0.35 * std::sin(seconds * 0.8);
    double cy = 0.12;
    double cz = 1.4;
    double radius = 0.3;
    double along = x * cx + y * cy + cz;
    double square = x * x + y * y + 1;
    double reach = along * along - square * (cx * cx + cy * cy + cz * cz - radius * radius);
    if (reach >= 0) {
        double hit = (along - std::sqrt(reach)) / square;
        if (hit > 0) {
            meters = std::min(meters, hit);
        }
    }
    return std::min(meters, 8.0);
}

static void
uprightRay(int32_t turns, double& x, double& y) {
    for (int32_t turn = 0; turn < turns; ++turn) {
        double turned = -y;
        y = x;
        x = turned;
    }
}

void
bxCameraDepthPublishSynthetic(BxCameraState& state, int64_t time) {
    BxCameraDepth& depth = bxCameraDepthOf(state);
    BxDepthConfig config = configOf(depth);
    int32_t mode = syntheticMode(config);
    depth.mode.store(mode, std::memory_order_release);
    if (mode == kBxCameraDepthOff) {
        clearDepth(depth);
        return;
    }
    if (time - depth.lastSynthetic < kBxSyntheticDepthInterval) {
        return;
    }
    int32_t frameWidth = bxCameraFrameWidth(state);
    int32_t frameHeight = bxCameraFrameHeight(state);
    if (frameWidth <= 0 || frameHeight <= 0) {
        return;
    }
    depth.lastSynthetic = time;
    int32_t width = std::min(kBxSyntheticDepthWidth, frameWidth);
    int32_t height = std::max(2, static_cast<int32_t>(std::lround(static_cast<double>(width) * frameHeight / frameWidth)));
    if (!prepareDepthPool(depth, width, height)) {
        depth.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    CVPixelBufferRef buffer = nullptr;
    if (CVPixelBufferPoolCreatePixelBuffer(nullptr, depth.pool, &buffer) != kCVReturnSuccess || !buffer) {
        depth.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    double fieldOfView = bxCameraCapability(state, kBxCameraCapabilityFieldOfView);
    if (fieldOfView <= 0 || fieldOfView >= 180) {
        fieldOfView = 73;
    }
    double focal = (frameWidth / 2.0) / std::tan(fieldOfView * M_PI / 360.0);
    double intrinsics[9] = {focal, 0, frameWidth / 2.0, 0, focal, frameHeight / 2.0, 0, 0, 1};
    if (!keepsCalibration(depth, intrinsics, frameWidth, frameHeight)) {
        replaceCalibration(
            depth,
            brixGraphicsDepthCalibrationCreate(
                intrinsics,
                nullptr,
                frameWidth,
                frameHeight,
                0.0014,
                frameWidth / 2.0,
                frameHeight / 2.0,
                nullptr,
                0,
                nullptr,
                0
            )
        );
    }
    int32_t turns = ((bxCameraAngle(state) + 45) / 90 % 4 + 4) % 4;
    double seconds = time / 1e9;
    double scale = static_cast<double>(frameWidth) / width;
    CVPixelBufferLockBaseAddress(buffer, 0);
    uint8_t* base = static_cast<uint8_t*>(CVPixelBufferGetBaseAddress(buffer));
    size_t stride = CVPixelBufferGetBytesPerRow(buffer);
    for (int32_t row = 0; base && row < height; ++row) {
        float* line = reinterpret_cast<float*>(base + stride * static_cast<size_t>(row));
        for (int32_t column = 0; column < width; ++column) {
            double x = ((column + 0.5) * scale - intrinsics[2]) / focal;
            double y = ((row + 0.5) * scale - intrinsics[5]) / focal;
            uprightRay(turns, x, y);
            line[column] = static_cast<float>(syntheticMeters(x, y, seconds));
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    void* map = wrapDepth(buffer);
    CVPixelBufferRelease(buffer);
    if (!map) {
        depth.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    uint64_t frameSerial = mode == kBxCameraDepthSynchronized ? bxCameraFrameSerial(state) : 0;
    publishDepth(depth, map, time, frameSerial, kBxDepthAccuracyAbsolute, config.filtering);
}

#if TARGET_OS_IPHONE
static int64_t
nanosOf(CMTime time) {
    return CMTIME_IS_NUMERIC(time) ? CMTimeConvertScale(time, 1000000000, kCMTimeRoundingMethod_Default).value : 0;
}

static void
calibrateFrom(BxCameraDepth& depth, AVCameraCalibrationData* calibration) {
    if (!calibration) {
        return;
    }
    matrix_float3x3 matrix = calibration.intrinsicMatrix;
    double intrinsics[9];
    for (int row = 0; row < 3; ++row) {
        for (int column = 0; column < 3; ++column) {
            intrinsics[row * 3 + column] = matrix.columns[column][row];
        }
    }
    CGSize reference = calibration.intrinsicMatrixReferenceDimensions;
    if (keepsCalibration(depth, intrinsics, reference.width, reference.height)) {
        return;
    }
    matrix_float4x3 placed = calibration.extrinsicMatrix;
    double extrinsics[12];
    for (int row = 0; row < 3; ++row) {
        for (int column = 0; column < 4; ++column) {
            extrinsics[row * 4 + column] = placed.columns[column][row];
        }
    }
    NSData* forward = calibration.lensDistortionLookupTable;
    NSData* inverse = calibration.inverseLensDistortionLookupTable;
    replaceCalibration(
        depth,
        brixGraphicsDepthCalibrationCreate(
            intrinsics,
            extrinsics,
            reference.width,
            reference.height,
            calibration.pixelSize,
            calibration.lensDistortionCenter.x,
            calibration.lensDistortionCenter.y,
            static_cast<const float*>(forward.bytes),
            static_cast<int32_t>(forward.length / sizeof(float)),
            static_cast<const float*>(inverse.bytes),
            static_cast<int32_t>(inverse.length / sizeof(float))
        )
    );
}

static void
receiveDepth(BxCameraState& state, AVDepthData* data, CMTime timestamp, uint64_t frameSerial) {
    if (bxCameraIsClosing(state) || !data) {
        return;
    }
    BxCameraDepth& depth = bxCameraDepthOf(state);
    AVDepthData* converted = data.depthDataType == kCVPixelFormatType_DepthFloat32
        ? data
        : [data depthDataByConvertingToDepthDataType:kCVPixelFormatType_DepthFloat32];
    void* map = wrapDepth(converted.depthDataMap);
    if (!map) {
        depth.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    calibrateFrom(depth, converted.cameraCalibrationData);
    int32_t accuracy = converted.depthDataAccuracy == AVDepthDataAccuracyAbsolute ? kBxDepthAccuracyAbsolute : kBxDepthAccuracyRelative;
    publishDepth(depth, map, nanosOf(timestamp), frameSerial, accuracy, converted.depthDataFiltered);
}

@implementation BxCameraDepthReceiver

- (void)depthDataOutput:(AVCaptureDepthDataOutput*)output
     didOutputDepthData:(AVDepthData*)depthData
              timestamp:(CMTime)timestamp
             connection:(AVCaptureConnection*)connection {
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (owner) {
        receiveDepth(*owner, depthData, timestamp, 0);
    }
}

- (void)depthDataOutput:(AVCaptureDepthDataOutput*)output
       didDropDepthData:(AVDepthData*)depthData
              timestamp:(CMTime)timestamp
             connection:(AVCaptureConnection*)connection
                 reason:(AVCaptureOutputDataDroppedReason)reason {
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (owner) {
        bxCameraDepthOf(*owner).dropped.fetch_add(1, std::memory_order_relaxed);
    }
}

- (void)dataOutputSynchronizer:(AVCaptureDataOutputSynchronizer*)synchronizer
    didOutputSynchronizedDataCollection:(AVCaptureSynchronizedDataCollection*)collection {
    std::shared_ptr<BxCameraState> owner = state.lock();
    AVCaptureVideoDataOutput* video = self.video;
    AVCaptureDepthDataOutput* depthOutput = self.depthOutput;
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    uint64_t frameSerial = 0;
    AVCaptureSynchronizedData* picture = video ? [collection synchronizedDataForCaptureOutput:video] : nil;
    id<AVCaptureVideoDataOutputSampleBufferDelegate> forward = bxCameraVideoDelegate(*owner);
    if ([picture isKindOfClass:AVCaptureSynchronizedSampleBufferData.class]) {
        AVCaptureSynchronizedSampleBufferData* sample = static_cast<AVCaptureSynchronizedSampleBufferData*>(picture);
        AVCaptureConnection* connection = [video connectionWithMediaType:AVMediaTypeVideo];
        if (sample.sampleBufferWasDropped) {
            [forward captureOutput:video didDropSampleBuffer:sample.sampleBuffer fromConnection:connection];
        } else {
            [forward captureOutput:video didOutputSampleBuffer:sample.sampleBuffer fromConnection:connection];
            frameSerial = bxCameraFrameSerial(*owner);
        }
    }
    AVCaptureSynchronizedData* measured = depthOutput ? [collection synchronizedDataForCaptureOutput:depthOutput] : nil;
    if ([measured isKindOfClass:AVCaptureSynchronizedDepthData.class]) {
        AVCaptureSynchronizedDepthData* data = static_cast<AVCaptureSynchronizedDepthData*>(measured);
        if (data.depthDataWasDropped) {
            bxCameraDepthOf(*owner).dropped.fetch_add(1, std::memory_order_relaxed);
        } else {
            receiveDepth(*owner, data.depthData, data.timestamp, frameSerial);
        }
    }
}

@end

static AVCaptureDeviceFormat*
streamingDepthFormat(AVCaptureDevice* device) {
    AVCaptureDeviceFormat* chosen = nil;
    int64_t chosenArea = 0;
    bool chosenDepth = false;
    for (AVCaptureDeviceFormat* format in device.activeFormat.supportedDepthDataFormats) {
        OSType type = CMFormatDescriptionGetMediaSubType(format.formatDescription);
        bool metric = type == kCVPixelFormatType_DepthFloat16 || type == kCVPixelFormatType_DepthFloat32;
        bool disparity = type == kCVPixelFormatType_DisparityFloat16 || type == kCVPixelFormatType_DisparityFloat32;
        if (!metric && !disparity) {
            continue;
        }
        CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format.formatDescription);
        int64_t area = static_cast<int64_t>(size.width) * size.height;
        if (size.width > 640) {
            area = -area;
        }
        bool better = !chosen || (metric && !chosenDepth) || (metric == chosenDepth && area > chosenArea);
        if (better) {
            chosen = format;
            chosenArea = area;
            chosenDepth = metric;
        }
    }
    return chosen;
}

static void
detachSynchronizer(BxCameraDepth& depth) {
    [depth.synchronizer setDelegate:nil queue:nil];
    depth.synchronizer = nil;
}

static void
restoreVideo(BxCameraState& state) {
    AVCaptureVideoDataOutput* video = bxCameraVideoOutput(state);
    id<AVCaptureVideoDataOutputSampleBufferDelegate> delegate = bxCameraVideoDelegate(state);
    if (video && delegate) {
        [video setSampleBufferDelegate:delegate queue:bxCameraOutputQueue(state)];
    }
}

static void
removeDepthOutput(BxCameraDepth& depth, AVCaptureSession* session) {
    detachSynchronizer(depth);
    if (depth.output) {
        [depth.output setDelegate:nil callbackQueue:nil];
        if (session && [session.outputs containsObject:depth.output]) {
            [session removeOutput:depth.output];
        }
    }
    depth.output = nil;
    depth.receiver = nil;
}

static void
applyDepth(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device) {
    BxCameraState& state = *owner;
    BxCameraDepth& depth = bxCameraDepthOf(state);
    BxDepthConfig config = configOf(depth);
    bool synchronized = depth.synchronizer != nil;
    if (!config.enabled || !device || device.activeFormat.supportedDepthDataFormats.count == 0) {
        removeDepthOutput(depth, session);
        if (synchronized) {
            restoreVideo(state);
        }
        clearDepth(depth);
        depth.mode.store(config.enabled ? kBxCameraDepthUnsupported : kBxCameraDepthOff, std::memory_order_release);
        return;
    }
    if (!depth.output) {
        AVCaptureDepthDataOutput* output = [AVCaptureDepthDataOutput new];
        if (![session canAddOutput:output]) {
            depth.mode.store(kBxCameraDepthUnsupported, std::memory_order_release);
            return;
        }
        [session addOutput:output];
        BxCameraDepthReceiver* receiver = [BxCameraDepthReceiver new];
        receiver->state = owner;
        depth.output = output;
        depth.receiver = receiver;
    }
    AVCaptureDepthDataOutput* output = depth.output;
    output.alwaysDiscardsLateDepthData = YES;
    output.filteringEnabled = config.filtering;
    AVCaptureConnection* connection = [output connectionWithMediaType:AVMediaTypeDepthData];
    connection.enabled = YES;
    if (!device.activeDepthDataFormat) {
        AVCaptureDeviceFormat* format = streamingDepthFormat(device);
        NSError* error = nil;
        if (format && [device lockForConfiguration:&error]) {
            @try {
                device.activeDepthDataFormat = format;
            } @catch (NSException* exception) {
                (void)exception;
            }
            [device unlockForConfiguration];
        }
    }
    AVCaptureVideoDataOutput* video = bxCameraVideoOutput(state);
    depth.receiver.video = video;
    depth.receiver.depthOutput = output;
    detachSynchronizer(depth);
    if (config.synchronized && video) {
        AVCaptureDataOutputSynchronizer* synchronizer = [[AVCaptureDataOutputSynchronizer alloc] initWithDataOutputs:@[video, output]];
        [synchronizer setDelegate:depth.receiver queue:bxCameraOutputQueue(state)];
        [output setDelegate:nil callbackQueue:nil];
        depth.synchronizer = synchronizer;
        depth.mode.store(kBxCameraDepthSynchronized, std::memory_order_release);
        return;
    }
    if (synchronized) {
        restoreVideo(state);
    }
    [output setDelegate:depth.receiver callbackQueue:bxCameraOutputQueue(state)];
    depth.mode.store(kBxCameraDepthStreaming, std::memory_order_release);
}
#endif

void
bxCameraDepthConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device) {
#if TARGET_OS_IPHONE
    applyDepth(owner, session, device);
#else
    (void)session;
    (void)device;
    BxCameraDepth& depth = bxCameraDepthOf(*owner);
    BxDepthConfig config = configOf(depth);
    clearDepth(depth);
    depth.mode.store(config.enabled ? kBxCameraDepthUnsupported : kBxCameraDepthOff, std::memory_order_release);
#endif
}

void
bxCameraDepthTeardown(BxCameraState& state, AVCaptureSession* session) {
#if TARGET_OS_IPHONE
    removeDepthOutput(bxCameraDepthOf(state), session);
#else
    (void)state;
    (void)session;
#endif
}

extern "C" void
brixCameraSessionConfigureDepth(void* session, bool enabled, bool filtering, bool synchronized) {
    std::shared_ptr<BxCameraState> owner = session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
    if (!owner) {
        return;
    }
    BxCameraDepth& depth = bxCameraDepthOf(*owner);
    {
        std::lock_guard<std::mutex> guard(depth.configLock);
        if (depth.config.enabled == enabled && depth.config.filtering == filtering && depth.config.synchronized == synchronized) {
            return;
        }
        depth.config.enabled = enabled;
        depth.config.filtering = filtering;
        depth.config.synchronized = synchronized;
    }
    dispatch_async(bxCameraSessionQueue(*owner), ^{
        if (bxCameraIsClosing(*owner)) {
            return;
        }
        BxCameraDepth& current = bxCameraDepthOf(*owner);
        if (bxCameraIsSynthetic(*owner)) {
            BxDepthConfig config = configOf(current);
            current.mode.store(syntheticMode(config), std::memory_order_release);
            if (!config.enabled) {
                clearDepth(current);
            }
            return;
        }
        AVCaptureSession* capture = bxCameraCaptureSession(*owner);
        if (!capture || bxCameraReselectFormat(owner)) {
            return;
        }
        [capture beginConfiguration];
        bxCameraDepthConfigure(owner, capture, bxCameraCaptureDevice(*owner));
        [capture commitConfiguration];
        bxCameraRefreshZoom(*owner);
    });
}

extern "C" int32_t
brixCameraSessionGetDepthState(void* session) {
    std::shared_ptr<BxCameraState> owner = session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
    return owner ? bxCameraDepthOf(*owner).mode.load(std::memory_order_acquire) : kBxCameraDepthOff;
}

extern "C" uint64_t
brixCameraSessionGetDepthSerial(void* session) {
    std::shared_ptr<BxCameraState> owner = session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
    return owner ? bxCameraDepthOf(*owner).published.load(std::memory_order_acquire) : 0;
}

extern "C" uint64_t
brixCameraSessionGetDepthDropped(void* session) {
    std::shared_ptr<BxCameraState> owner = session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
    return owner ? bxCameraDepthOf(*owner).dropped.load(std::memory_order_relaxed) : 0;
}

extern "C" void*
brixCameraSessionTakeDepth(void* session) {
    std::shared_ptr<BxCameraState> owner = session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
    if (!owner) {
        return nullptr;
    }
    BxCameraDepth& depth = bxCameraDepthOf(*owner);
    os_unfair_lock_lock(&depth.slotLock);
    void* map = depth.slot ? brixGraphicsDepthMapRetain(depth.slot) : nullptr;
    os_unfair_lock_unlock(&depth.slotLock);
    return map;
}
