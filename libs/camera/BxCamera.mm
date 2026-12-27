#include "include/BxCamera.h"
#include "BxCameraControl.h"
#include "BxCameraInternal.h"
#include "BxCameraDepth.h"
#include "BxCameraMetadata.h"
#include "BxCameraRecorder.h"
#include "BxGraphics/BxGraphics.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurfaceRef.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#include <dispatch/dispatch.h>
#include <errno.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

static const char* kBxSyntheticBack = "synthetic-back";
static const char* kBxSyntheticFront = "synthetic-front";
static const double kBxSyntheticExposure = 100.0 / 60.0;
static const int64_t kBxSyntheticSettle = 120000000;

enum {
    kBxControlZoom = 1,
    kBxControlFocus = 2,
    kBxControlExposure = 4,
    kBxControlWhiteBalance = 8,
    kBxControlTorch = 16,
    kBxControlAll = 31,
};

struct BxCameraEvent {
    int32_t kind = 0;
    int32_t code = 0;
    std::string message;
};

struct BxCameraMeter {
    double values[kBxCameraMeterCount];
};

struct BxCameraSlot {
    void* frame = nullptr;
    uint64_t serial = 0;
    int64_t time = 0;
    int32_t angle = 0;
    bool mirrored = false;
    BxCameraMeter meter;
};

struct BxCameraControls {
    double zoom = 1;
    double zoomRate = 0;
    int32_t focusMode = kBxCameraFocusContinuous;
    double lens = -1;
    bool focusPointed = false;
    double focusX = 0.5;
    double focusY = 0.5;
    int32_t focusRange = kBxCameraFocusRangeNone;
    uint64_t focusTrigger = 0;
    int32_t exposureMode = kBxCameraExposureContinuous;
    int64_t duration = 0;
    double iso = 0;
    double bias = 0;
    bool exposurePointed = false;
    double exposureX = 0.5;
    double exposureY = 0.5;
    int64_t longest = 0;
    uint64_t exposureTrigger = 0;
    int32_t whiteBalanceMode = kBxCameraWhiteBalanceContinuous;
    double temperature = 5000;
    double tint = 0;
    double red = 1;
    double green = 1;
    double blue = 1;
    uint64_t whiteBalanceTrigger = 0;
    double torch = 0;
};

struct BxCameraConfig {
    double values[kBxCameraCapabilityCount];
    std::vector<std::pair<int32_t, double>> lenses;
};

struct BxSyntheticFormat {
    int32_t width;
    int32_t height;
    OSType pixel;
    double minRate;
    double maxRate;
    uint32_t spaces;
    bool binned;
    bool hdr;
    double fieldOfView;
    double maxZoom;
    uint32_t stabilizations;
};

struct BxSyntheticSetup {
    int32_t width = 0;
    int32_t height = 0;
    OSType pixel = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
    int32_t space = kBxCameraColorSRGB;
    bool front = false;
    double minZoom = 1;
    double maxZoom = 1;
    int64_t interval = 33333333;
};

struct BxSyntheticModel {
    double seconds = 0;
    double zoom = 1;
    double lens = 0.62;
    double lensGoal = 0.62;
    uint64_t focusTrigger = 0;
    double iso = 100;
    double duration = 1.0 / 60.0;
    double heldIso = 100;
    double heldDuration = 1.0 / 60.0;
    uint64_t exposureTrigger = 0;
    double temperature = 5200;
    double tint = 0;
    double whiteGoal = 5200;
    double tintGoal = 0;
    uint64_t whiteBalanceTrigger = 0;
};

struct BxCameraState;

@interface BxCameraOutput : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate> {
@public
    std::weak_ptr<BxCameraState> state;
    AVCaptureDevice* constituent;
    int32_t constituentKind;
}
@property(atomic, strong) AVCaptureDevice* device;
@end

@interface BxCameraRotationObserver : NSObject {
@public
    std::weak_ptr<BxCameraState> state;
    NSObject* target;
    NSString* keyPath;
}
- (void)detach;
@end

@interface BxCameraKeyObserver : NSObject {
@public
    void (^handler)(void);
    NSObject* target;
    NSString* keyPath;
}
- (void)detach;
@end

struct BxCameraState {
    std::atomic<int32_t> status{kBxCameraStatusIdle};
    std::atomic<int32_t> angle{0};
    std::atomic<bool> mirrored{false};
    std::atomic<bool> synthetic{false};
    std::atomic<bool> closing{false};
    std::atomic<bool> paused{false};
    std::atomic<int32_t> width{0};
    std::atomic<int32_t> height{0};
    std::atomic<uint64_t> published{0};
    std::atomic<uint64_t> dropped{0};
    std::atomic<int32_t> systemLevel{kBxCameraPressureNominal};
    std::atomic<int32_t> systemFactors{0};
    std::atomic<int32_t> thermal{kBxCameraPressureNominal};

    os_unfair_lock slotLock = OS_UNFAIR_LOCK_INIT;
    BxCameraSlot slot;

    std::mutex eventLock;
    std::deque<BxCameraEvent> events;
    int eventWrite = -1;

    std::mutex deviceLock;
    std::string deviceId;

    std::mutex controlLock;
    BxCameraControls controls;
    uint32_t dirty = 0;
    bool applyQueued = false;

    std::mutex configLock;
    BxCameraConfig config;

    std::mutex setupLock;
    BxSyntheticSetup setup;

    dispatch_queue_t sessionQueue;
    dispatch_queue_t outputQueue;
    std::shared_ptr<BxCameraRecorder> recorder;

    bool wantsRunning = false;
    bool forcesSynthetic = false;
    std::string requestedId;
    int32_t requestedPosition = kBxCameraPositionBack;
    int32_t activePosition = kBxCameraPositionBack;
    std::string requestedFormatDevice;
    int32_t requestedFormat = -1;
    int32_t requestedSpace = kBxCameraColorAutomatic;
    int32_t requestedStabilization = kBxCameraStabilizationOff;
    int64_t rateNumerator = 0;
    int64_t rateDenominator = 0;
    int32_t pressureInterruption = 0;
    uint64_t generation = 0;

    AVCaptureSession* session = nil;
    AVCaptureDevice* device = nil;
    AVCaptureDeviceFormat* chosenFormat = nil;
    AVCaptureDeviceInput* input = nil;
    AVCaptureVideoDataOutput* output = nil;
    BxCameraOutput* delegate = nil;
    NSMutableArray* observers = nil;
    BxCameraKeyObserver* pressureObserver = nil;
    id thermalObserver = nil;

    dispatch_source_t timer = nil;
    int64_t timerInterval = 0;
    int32_t syntheticFormat = -1;
    int32_t syntheticSpace = kBxCameraColorSRGB;
    int32_t syntheticStabilization = kBxCameraStabilizationOff;
    int64_t syntheticInterval = 33333333;
    bool syntheticFront = false;
    CVPixelBufferPoolRef pool = nullptr;
    int32_t poolWidth = 0;
    int32_t poolHeight = 0;
    OSType poolPixel = 0;
    uint64_t tick = 0;
    BxSyntheticModel model;
    std::shared_ptr<BxCameraPhoto> photo = bxCameraPhotoCreate();
    std::shared_ptr<BxCameraControl> control = bxCameraControlCreate();
    std::shared_ptr<BxCameraDepth> depth = bxCameraDepthCreate();
    std::shared_ptr<BxCameraMetadata> metadata = bxCameraMetadataCreate();

    __weak CALayer* layer = nil;
    AVCaptureDevice* rotationDevice = nil;
    bool rotationSynthetic = false;
    BxCameraRotationObserver* rotationObserver = nil;
#if TARGET_OS_IPHONE
    AVCaptureDeviceRotationCoordinator* coordinator = nil;
#endif

    ~BxCameraState() {
        if (slot.frame) {
            brixGraphicsVideoFrameRelease(slot.frame);
        }
        if (pool) {
            CVPixelBufferPoolRelease(pool);
        }
        if (eventWrite >= 0) {
            close(eventWrite);
        }
    }
};

struct BxCameraHandle {
    std::shared_ptr<BxCameraState> state;
    int eventRead = -1;
    BxCameraEvent current;
    BxCameraSlot taken;
    BxCameraMeter meter;
    BxCameraConfig config;
    std::string deviceId;
};

struct BxCameraDeviceInfo {
    std::string id;
    std::string name;
    int32_t position = kBxCameraPositionUnspecified;
    int32_t kind = kBxCameraKindOther;
};

struct BxCameraDeviceList {
    std::vector<BxCameraDeviceInfo> devices;
};

struct BxCameraFormatInfo {
    double values[kBxCameraFormatValueCount];
    std::vector<std::pair<double, double>> rates;
};

struct BxCameraFormatList {
    std::vector<BxCameraFormatInfo> formats;
    std::vector<std::pair<int32_t, double>> lenses;
};

static const BxSyntheticFormat kBxSyntheticBackFormats[] = {
    {640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 30, 3, true, false, 73, 30, 3},
    {1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 60, 3, true, false, 73, 30, 23},
    {1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 60, 3, false, true, 73, 30, 31},
    {1920, 1080, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange, 1, 30, 15, false, true, 73, 30, 15},
    {3840, 2160, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 30, 3, false, false, 73, 30, 7},
};

static const BxSyntheticFormat kBxSyntheticFrontFormats[] = {
    {640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 30, 3, true, false, 82, 4, 3},
    {1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 60, 3, true, false, 82, 4, 19},
    {1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 30, 3, false, true, 82, 4, 19},
};

static BxCameraHandle*
getHandle(void* pointer) {
    return static_cast<BxCameraHandle*>(pointer);
}

std::shared_ptr<BxCameraRecorder>
bxCameraRecorderOf(void* session) {
    BxCameraHandle* handle = getHandle(session);
    return handle ? handle->state->recorder : nullptr;
}

static int64_t
hostNanos() {
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info(&timebase);
    });
    return static_cast<int64_t>(mach_absolute_time() * timebase.numer / timebase.denom);
}

static double
clampValue(double value, double low, double high) {
    return std::min(high, std::max(low, value));
}

static double
secondsOf(CMTime time) {
    return CMTIME_IS_NUMERIC(time) ? CMTimeGetSeconds(time) : 0;
}

static bool
isSyntheticId(const std::string& identifier) {
    return identifier == kBxSyntheticBack || identifier == kBxSyntheticFront;
}

static const BxSyntheticFormat*
syntheticFormats(bool front, size_t& count) {
    if (front) {
        count = sizeof(kBxSyntheticFrontFormats) / sizeof(kBxSyntheticFrontFormats[0]);
        return kBxSyntheticFrontFormats;
    }
    count = sizeof(kBxSyntheticBackFormats) / sizeof(kBxSyntheticBackFormats[0]);
    return kBxSyntheticBackFormats;
}

static BxCameraMeter
restingMeter() {
    BxCameraMeter meter;
    std::fill(meter.values, meter.values + kBxCameraMeterCount, 0.0);
    meter.values[kBxCameraMeterZoom] = 1;
    meter.values[kBxCameraMeterGainRed] = 1;
    meter.values[kBxCameraMeterGainGreen] = 1;
    meter.values[kBxCameraMeterGainBlue] = 1;
    meter.values[kBxCameraMeterLens] = kBxCameraKindOther;
    return meter;
}

static BxCameraConfig
restingConfig() {
    BxCameraConfig config;
    std::fill(config.values, config.values + kBxCameraCapabilityCount, 0.0);
    config.values[kBxCameraCapabilityFormat] = -1;
    config.values[kBxCameraCapabilityMinZoom] = 1;
    config.values[kBxCameraCapabilityMaxZoom] = 1;
    config.values[kBxCameraCapabilityDisplayMultiplier] = 1;
    config.values[kBxCameraCapabilityMinFocusDistance] = -1;
    return config;
}

static void
postEvent(BxCameraState& state, BxCameraEvent event) {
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

static void
postKind(BxCameraState& state, int32_t kind, int32_t code) {
    BxCameraEvent event;
    event.kind = kind;
    event.code = code;
    postEvent(state, event);
}

static void
setStatus(BxCameraState& state, int32_t status) {
    if (state.status.exchange(status, std::memory_order_acq_rel) == status) {
        return;
    }
    if (status == kBxCameraStatusInterrupted || status == kBxCameraStatusStopped || status == kBxCameraStatusFailed) {
        bxCameraRecorderFinish(*state.recorder);
    }
    BxCameraEvent event;
    event.kind = kBxCameraEventStatus;
    postEvent(state, event);
}

static void
fail(BxCameraState& state, int32_t code, NSString* message) {
    BxCameraEvent event;
    event.kind = kBxCameraEventError;
    event.code = code;
    event.message = message ? std::string(message.UTF8String ?: "") : std::string();
    postEvent(state, event);
    setStatus(state, kBxCameraStatusFailed);
}

static void
setDeviceId(BxCameraState& state, const std::string& identifier) {
    {
        std::lock_guard<std::mutex> guard(state.deviceLock);
        if (state.deviceId == identifier) {
            return;
        }
        state.deviceId = identifier;
    }
    postKind(state, kBxCameraEventDevice, 0);
}

static void
publishConfig(BxCameraState& state, const BxCameraConfig& config) {
    {
        std::lock_guard<std::mutex> guard(state.configLock);
        state.config = config;
    }
    postKind(state, kBxCameraEventConfiguration, 0);
}

std::shared_ptr<BxCameraState>
bxCameraOwner(void* handle) {
    BxCameraHandle* found = getHandle(handle);
    return found ? found->state : std::shared_ptr<BxCameraState>();
}

BxCameraPhoto&
bxCameraPhotoOf(BxCameraState& state) {
    return *state.photo;
}

BxCameraControl&
bxCameraControlOf(BxCameraState& state) {
    return *state.control;
}

BxCameraMetadata&
bxCameraMetadataOf(BxCameraState& state) {
    return *state.metadata;
}

void
bxCameraNoteZoom(BxCameraState& state, double factor) {
    std::lock_guard<std::mutex> guard(state.controlLock);
    state.controls.zoom = factor;
    state.controls.zoomRate = 0;
}

void
bxCameraNoteBias(BxCameraState& state, double bias) {
    std::lock_guard<std::mutex> guard(state.controlLock);
    state.controls.bias = bias;
}

void
bxCameraPost(BxCameraState& state, int32_t kind, int32_t code) {
    postKind(state, kind, code);
}

dispatch_queue_t
bxCameraSessionQueue(BxCameraState& state) {
    return state.sessionQueue;
}

AVCaptureSession*
bxCameraCaptureSession(BxCameraState& state) {
    return state.session;
}

AVCaptureDevice*
bxCameraCaptureDevice(BxCameraState& state) {
    return state.device;
}

bool
bxCameraIsSynthetic(BxCameraState& state) {
    return state.synthetic.load(std::memory_order_acquire);
}

bool
bxCameraIsClosing(BxCameraState& state) {
    return state.closing.load(std::memory_order_acquire);
}

bool
bxCameraIsFront(BxCameraState& state) {
    return state.mirrored.load(std::memory_order_acquire);
}

int32_t
bxCameraStatus(BxCameraState& state) {
    return state.status.load(std::memory_order_acquire);
}

int32_t
bxCameraAngle(BxCameraState& state) {
    return state.angle.load(std::memory_order_acquire);
}

BxCameraDepth&
bxCameraDepthOf(BxCameraState& state) {
    return *state.depth;
}

dispatch_queue_t
bxCameraOutputQueue(BxCameraState& state) {
    return state.outputQueue;
}

AVCaptureVideoDataOutput*
bxCameraVideoOutput(BxCameraState& state) {
    return state.output;
}

id<AVCaptureVideoDataOutputSampleBufferDelegate>
bxCameraVideoDelegate(BxCameraState& state) {
    return state.delegate;
}

uint64_t
bxCameraFrameSerial(BxCameraState& state) {
    return state.published.load(std::memory_order_acquire);
}

int32_t
bxCameraFrameWidth(BxCameraState& state) {
    return state.width.load(std::memory_order_acquire);
}

int32_t
bxCameraFrameHeight(BxCameraState& state) {
    return state.height.load(std::memory_order_acquire);
}

double
bxCameraCapability(BxCameraState& state, int32_t key) {
    std::lock_guard<std::mutex> guard(state.configLock);
    return key >= 0 && key < kBxCameraCapabilityCount ? state.config.values[key] : 0;
}

static int32_t
accessFromStatus(AVAuthorizationStatus status) {
    switch (status) {
        case AVAuthorizationStatusAuthorized:
            return kBxCameraAccessAuthorized;
        case AVAuthorizationStatusDenied:
            return kBxCameraAccessDenied;
        case AVAuthorizationStatusRestricted:
            return kBxCameraAccessRestricted;
        default:
            return kBxCameraAccessNotDetermined;
    }
}

static bool
lacksUsageDescription() {
    NSBundle* bundle = NSBundle.mainBundle;
    if (![bundle.bundlePath.pathExtension isEqualToString:@"app"]) {
        return false;
    }
    return [bundle objectForInfoDictionaryKey:@"NSCameraUsageDescription"] == nil;
}

static int32_t
positionOf(AVCaptureDevice* device) {
    switch (device.position) {
        case AVCaptureDevicePositionBack:
            return kBxCameraPositionBack;
        case AVCaptureDevicePositionFront:
            return kBxCameraPositionFront;
        default:
            return kBxCameraPositionUnspecified;
    }
}

static int32_t
kindOf(AVCaptureDevice* device) {
    AVCaptureDeviceType type = device.deviceType;
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInWideAngleCamera]) {
        return kBxCameraKindWide;
    }
#if TARGET_OS_IPHONE
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInUltraWideCamera]) {
        return kBxCameraKindUltraWide;
    }
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInTelephotoCamera]) {
        return kBxCameraKindTelephoto;
    }
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInDualCamera]) {
        return kBxCameraKindDual;
    }
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInDualWideCamera]) {
        return kBxCameraKindDualWide;
    }
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInTripleCamera]) {
        return kBxCameraKindTriple;
    }
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInTrueDepthCamera]) {
        return kBxCameraKindTrueDepth;
    }
    if ([type isEqualToString:AVCaptureDeviceTypeBuiltInLiDARDepthCamera]) {
        return kBxCameraKindLiDARDepth;
    }
#endif
    if (@available(macOS 14.0, iOS 17.0, *)) {
        if ([type isEqualToString:AVCaptureDeviceTypeExternal]) {
            return kBxCameraKindExternal;
        }
        if ([type isEqualToString:AVCaptureDeviceTypeContinuityCamera]) {
            return kBxCameraKindContinuity;
        }
    }
    return kBxCameraKindOther;
}

static NSArray<AVCaptureDeviceType>*
discoveryTypes() {
    NSMutableArray<AVCaptureDeviceType>* types = [NSMutableArray array];
    [types addObject:AVCaptureDeviceTypeBuiltInWideAngleCamera];
#if TARGET_OS_IPHONE
    [types addObjectsFromArray:@[
        AVCaptureDeviceTypeBuiltInUltraWideCamera,
        AVCaptureDeviceTypeBuiltInTelephotoCamera,
        AVCaptureDeviceTypeBuiltInDualCamera,
        AVCaptureDeviceTypeBuiltInDualWideCamera,
        AVCaptureDeviceTypeBuiltInTripleCamera,
        AVCaptureDeviceTypeBuiltInTrueDepthCamera,
        AVCaptureDeviceTypeBuiltInLiDARDepthCamera,
    ]];
#endif
    if (@available(macOS 14.0, iOS 17.0, *)) {
        [types addObject:AVCaptureDeviceTypeExternal];
        [types addObject:AVCaptureDeviceTypeContinuityCamera];
    }
    return types;
}

static NSArray<AVCaptureDevice*>*
discoverDevices() {
    AVCaptureDeviceDiscoverySession* discovery =
        [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:discoveryTypes()
                                                               mediaType:AVMediaTypeVideo
                                                                position:AVCaptureDevicePositionUnspecified];
    return discovery.devices ?: @[];
}

static int32_t
positionRank(int32_t position) {
    switch (position) {
        case kBxCameraPositionBack:
            return 0;
        case kBxCameraPositionFront:
            return 1;
        default:
            return 2;
    }
}

static bool
mirrorsPreview(AVCaptureDevice* device) {
#if TARGET_OS_IPHONE
    return device.position == AVCaptureDevicePositionFront;
#else
    return device.position != AVCaptureDevicePositionBack &&
        [device.deviceType isEqualToString:AVCaptureDeviceTypeBuiltInWideAngleCamera];
#endif
}

static AVCaptureDevice*
deviceWithIdentifier(const std::string& identifier) {
    if (identifier.empty()) {
        return nil;
    }
    NSString* wanted = @(identifier.c_str());
    AVCaptureDevice* found = [AVCaptureDevice deviceWithUniqueID:wanted];
    if (found) {
        return found;
    }
    for (AVCaptureDevice* candidate in discoverDevices()) {
        if ([candidate.uniqueID isEqualToString:wanted]) {
            return candidate;
        }
    }
    return nil;
}

static AVCaptureDevice*
findDevice(const std::string& identifier, int32_t position) {
    AVCaptureDevice* found = deviceWithIdentifier(identifier);
    if (found) {
        return found;
    }
    AVCaptureDevicePosition wanted = position == kBxCameraPositionFront ? AVCaptureDevicePositionFront
        : position == kBxCameraPositionBack ? AVCaptureDevicePositionBack
        : AVCaptureDevicePositionUnspecified;
    AVCaptureDevice* device = [AVCaptureDevice defaultDeviceWithDeviceType:AVCaptureDeviceTypeBuiltInWideAngleCamera
                                                                 mediaType:AVMediaTypeVideo
                                                                  position:wanted];
    if (!device && wanted != AVCaptureDevicePositionUnspecified) {
        for (AVCaptureDevice* candidate in discoverDevices()) {
            if (candidate.position == wanted) {
                device = candidate;
                break;
            }
        }
    }
    return device ?: [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
}

static bool
hasPhysicalCamera() {
    return [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo] != nil;
}

static int32_t
pixelKind(OSType pixel) {
    switch (pixel) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return kBxCameraPixel420Video;
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return kBxCameraPixel420Full;
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            return kBxCameraPixel420TenBitVideo;
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            return kBxCameraPixel420TenBitFull;
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange:
            return kBxCameraPixel422TenBitVideo;
        case kCVPixelFormatType_422YpCbCr10BiPlanarFullRange:
            return kBxCameraPixel422TenBitFull;
        case kCVPixelFormatType_422YpCbCr8:
        case kCVPixelFormatType_422YpCbCr8_yuvs:
            return kBxCameraPixel422;
        case kCVPixelFormatType_32BGRA:
            return kBxCameraPixelBGRA;
        default:
            return kBxCameraPixelOther;
    }
}

static bool
isTenBit(OSType pixel) {
    int32_t kind = pixelKind(pixel);
    return kind >= kBxCameraPixel420TenBitVideo && kind <= kBxCameraPixel422TenBitFull;
}

static uint32_t
spacesOf(AVCaptureDeviceFormat* format) {
    uint32_t spaces = 0;
    for (NSNumber* space in format.supportedColorSpaces) {
        NSInteger value = space.integerValue;
        if (value >= 0 && value < 31) {
            spaces |= 1u << value;
        }
    }
    return spaces;
}

static uint32_t
stabilizationsOf(AVCaptureDeviceFormat* format) {
    uint32_t modes = 1u << kBxCameraStabilizationOff;
#if TARGET_OS_IPHONE
    for (NSInteger mode = kBxCameraStabilizationStandard; mode <= kBxCameraStabilizationCinematicExtendedEnhanced; ++mode) {
        if ([format isVideoStabilizationModeSupported:static_cast<AVCaptureVideoStabilizationMode>(mode)]) {
            modes |= 1u << mode;
        }
    }
#else
    (void)format;
#endif
    return modes;
}

static void
rateBounds(AVCaptureDeviceFormat* format, double& low, double& high) {
    low = 0;
    high = 0;
    for (AVFrameRateRange* range in format.videoSupportedFrameRateRanges) {
        low = low > 0 ? std::min(low, range.minFrameRate) : range.minFrameRate;
        high = std::max(high, range.maxFrameRate);
    }
}

static int32_t
minimumFocusDistance(AVCaptureDevice* device) {
    if (@available(macOS 12.0, iOS 15.0, *)) {
        return static_cast<int32_t>(device.minimumFocusDistance);
    }
    return -1;
}

static void
describeFormat(AVCaptureDevice* device, AVCaptureDeviceFormat* format, BxCameraFormatInfo& info) {
    std::fill(info.values, info.values + kBxCameraFormatValueCount, 0.0);
    CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription);
    OSType pixel = CMFormatDescriptionGetMediaSubType(format.formatDescription);
    info.values[kBxCameraFormatWidth] = dimensions.width;
    info.values[kBxCameraFormatHeight] = dimensions.height;
    info.values[kBxCameraFormatPixel] = pixelKind(pixel);
    info.values[kBxCameraFormatFourCC] = pixel;
    double low = 0;
    double high = 0;
    rateBounds(format, low, high);
    info.values[kBxCameraFormatMinRate] = low;
    info.values[kBxCameraFormatMaxRate] = high;
    for (AVFrameRateRange* range in format.videoSupportedFrameRateRanges) {
        info.rates.push_back(std::make_pair(range.minFrameRate, range.maxFrameRate));
    }
    info.values[kBxCameraFormatColorSpaces] = spacesOf(format);
    info.values[kBxCameraFormatPhotoWidth] = dimensions.width;
    info.values[kBxCameraFormatPhotoHeight] = dimensions.height;
    if (@available(macOS 13.0, iOS 16.0, *)) {
        for (NSValue* value in format.supportedMaxPhotoDimensions) {
            CMVideoDimensions photo = value.CMVideoDimensionsValue;
            if (static_cast<double>(photo.width) * photo.height >
                    info.values[kBxCameraFormatPhotoWidth] * info.values[kBxCameraFormatPhotoHeight]) {
                info.values[kBxCameraFormatPhotoWidth] = photo.width;
                info.values[kBxCameraFormatPhotoHeight] = photo.height;
            }
        }
    }
    info.values[kBxCameraFormatMaxZoom] = 1;
#if TARGET_OS_IPHONE
    info.values[kBxCameraFormatBinned] = format.videoBinned ? 1 : 0;
    info.values[kBxCameraFormatHDR] = format.videoHDRSupported ? 1 : 0;
    info.values[kBxCameraFormatFieldOfView] = format.videoFieldOfView;
    info.values[kBxCameraFormatMaxZoom] = format.videoMaxZoomFactor;
    info.values[kBxCameraFormatMinISO] = format.minISO;
    info.values[kBxCameraFormatMaxISO] = format.maxISO;
    info.values[kBxCameraFormatMinExposure] = secondsOf(format.minExposureDuration) * 1e9;
    info.values[kBxCameraFormatMaxExposure] = secondsOf(format.maxExposureDuration) * 1e9;
#endif
    info.values[kBxCameraFormatStabilizations] = stabilizationsOf(format);
    info.values[kBxCameraFormatMinFocusDistance] = minimumFocusDistance(device);
}

static std::vector<std::pair<int32_t, double>>
lensesOf(AVCaptureDevice* device) {
    std::vector<std::pair<int32_t, double>> lenses;
#if TARGET_OS_IPHONE
    NSArray<AVCaptureDevice*>* constituents = device.constituentDevices;
    NSArray<NSNumber*>* switches = device.virtualDeviceSwitchOverVideoZoomFactors;
    if (constituents.count > 1) {
        for (NSUInteger index = 0; index < constituents.count; ++index) {
            double zoom = index == 0 ? 1.0 : (index - 1 < switches.count ? switches[index - 1].doubleValue : 1.0);
            lenses.push_back(std::make_pair(kindOf(constituents[index]), zoom));
        }
        return lenses;
    }
#endif
    lenses.push_back(std::make_pair(kindOf(device), 1.0));
    return lenses;
}

static std::vector<std::pair<int32_t, double>>
syntheticLenses(bool front) {
    std::vector<std::pair<int32_t, double>> lenses;
    if (front) {
        lenses.push_back(std::make_pair(static_cast<int32_t>(kBxCameraKindTrueDepth), 1.0));
    } else {
        lenses.push_back(std::make_pair(static_cast<int32_t>(kBxCameraKindUltraWide), 1.0));
        lenses.push_back(std::make_pair(static_cast<int32_t>(kBxCameraKindWide), 2.0));
        lenses.push_back(std::make_pair(static_cast<int32_t>(kBxCameraKindTelephoto), 6.0));
    }
    return lenses;
}

static void
describeSynthetic(const BxSyntheticFormat& format, bool front, BxCameraFormatInfo& info) {
    std::fill(info.values, info.values + kBxCameraFormatValueCount, 0.0);
    info.values[kBxCameraFormatWidth] = format.width;
    info.values[kBxCameraFormatHeight] = format.height;
    info.values[kBxCameraFormatPixel] = pixelKind(format.pixel);
    info.values[kBxCameraFormatFourCC] = format.pixel;
    info.values[kBxCameraFormatMinRate] = format.minRate;
    info.values[kBxCameraFormatMaxRate] = format.maxRate;
    info.rates.push_back(std::make_pair(format.minRate, format.maxRate));
    info.values[kBxCameraFormatColorSpaces] = format.spaces;
    info.values[kBxCameraFormatBinned] = format.binned ? 1 : 0;
    info.values[kBxCameraFormatHDR] = format.hdr ? 1 : 0;
    info.values[kBxCameraFormatPhotoWidth] = front ? 3088 : 4032;
    info.values[kBxCameraFormatPhotoHeight] = front ? 2316 : 3024;
    info.values[kBxCameraFormatFieldOfView] = format.fieldOfView;
    info.values[kBxCameraFormatMaxZoom] = format.maxZoom;
    info.values[kBxCameraFormatMinISO] = 25;
    info.values[kBxCameraFormatMaxISO] = 3200;
    info.values[kBxCameraFormatMinExposure] = 125000;
    info.values[kBxCameraFormatMaxExposure] = 333333333;
    info.values[kBxCameraFormatStabilizations] = format.stabilizations;
    info.values[kBxCameraFormatMinFocusDistance] = front ? 200 : 150;
}

static bool
matches(CFTypeRef value, CFStringRef key) {
    return value && CFGetTypeID(value) == CFStringGetTypeID() && CFEqual(value, key);
}

static int32_t
matrixOf(CVPixelBufferRef buffer, int32_t height) {
    CFTypeRef value = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nullptr);
    int32_t matrix = height >= 720 ? kBxVideoMatrixBT709 : kBxVideoMatrixBT601;
    if (matches(value, kCVImageBufferYCbCrMatrix_ITU_R_601_4) || matches(value, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995)) {
        matrix = kBxVideoMatrixBT601;
    } else if (matches(value, kCVImageBufferYCbCrMatrix_ITU_R_2020)) {
        matrix = kBxVideoMatrixBT2020;
    } else if (value) {
        matrix = kBxVideoMatrixBT709;
    }
    if (value) {
        CFRelease(value);
    }
    return matrix;
}

static int32_t
primariesOf(CVPixelBufferRef buffer, int32_t matrix) {
    CFTypeRef value = CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nullptr);
    int32_t primaries = matrix == kBxVideoMatrixBT2020 ? kBxVideoPrimariesBT2020 : kBxVideoPrimariesBT709;
    if (matches(value, kCVImageBufferColorPrimaries_P3_D65) || matches(value, kCVImageBufferColorPrimaries_DCI_P3)) {
        primaries = kBxVideoPrimariesDisplayP3;
    } else if (matches(value, kCVImageBufferColorPrimaries_ITU_R_2020)) {
        primaries = kBxVideoPrimariesBT2020;
    } else if (value) {
        primaries = kBxVideoPrimariesBT709;
    }
    if (value) {
        CFRelease(value);
    }
    return primaries;
}

static int32_t
transferOf(CVPixelBufferRef buffer, int32_t fallback) {
    if (@available(macOS 14.2, iOS 17.2, *)) {
        CFTypeRef log = CVBufferCopyAttachment(buffer, kCVImageBufferLogTransferFunctionKey, nullptr);
        bool apple = matches(log, kCVImageBufferLogTransferFunction_AppleLog);
        if (log) {
            CFRelease(log);
        }
        if (apple) {
            return kBxVideoTransferAppleLog;
        }
    }
    CFTypeRef value = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nullptr);
    int32_t transfer = fallback;
    if (matches(value, kCVImageBufferTransferFunction_sRGB)) {
        transfer = kBxVideoTransferSRGB;
    } else if (matches(value, kCVImageBufferTransferFunction_ITU_R_2100_HLG)) {
        transfer = kBxVideoTransferHLG;
    } else if (matches(value, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)) {
        transfer = kBxVideoTransferPQ;
    } else if (matches(value, kCVImageBufferTransferFunction_Linear)) {
        transfer = kBxVideoTransferLinear;
    } else if (value) {
        transfer = kBxVideoTransferBT709;
    }
    if (value) {
        CFRelease(value);
    }
    return transfer;
}

static bool
describeBuffer(CVPixelBufferRef buffer, BxVideoColor& color) {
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
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange:
            color.layout = kBxVideoLayoutYCbCr422_10;
            color.range = kBxVideoRangeVideo;
            break;
        case kCVPixelFormatType_422YpCbCr10BiPlanarFullRange:
            color.layout = kBxVideoLayoutYCbCr422_10;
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
    color.matrix = matrixOf(buffer, color.height);
    color.primaries = primariesOf(buffer, color.matrix);
    color.transfer = transferOf(buffer, color.layout == kBxVideoLayoutBGRA8 ? kBxVideoTransferSRGB : kBxVideoTransferBT709);
    return true;
}

static void
releaseBuffer(void* owner) {
    CVPixelBufferRelease(static_cast<CVPixelBufferRef>(owner));
}

static void
publishBuffer(BxCameraState& state, CVPixelBufferRef buffer, int64_t time, int32_t angle, const BxCameraMeter& meter) {
    if (!buffer || state.closing.load(std::memory_order_acquire)) {
        return;
    }
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(buffer);
    BxVideoColor color;
    if (!surface || !describeBuffer(buffer, color)) {
        state.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    CVPixelBufferRetain(buffer);
    void* frame = brixGraphicsVideoFrameCreate(
        surface,
        buffer,
        releaseBuffer,
        color.layout,
        color.range,
        color.matrix,
        color.primaries,
        color.transfer
    );
    if (!frame) {
        CVPixelBufferRelease(buffer);
        state.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    bool widthChanged = state.width.exchange(color.width) != color.width;
    bool heightChanged = state.height.exchange(color.height) != color.height;
    if (widthChanged || heightChanged) {
        postKind(state, kBxCameraEventFormat, 0);
    }
    uint64_t serial = state.published.load(std::memory_order_relaxed) + 1;
    void* replaced = nullptr;
    os_unfair_lock_lock(&state.slotLock);
    replaced = state.slot.frame;
    state.slot.frame = frame;
    state.slot.serial = serial;
    state.slot.time = time;
    state.slot.angle = angle;
    state.slot.mirrored = state.mirrored.load(std::memory_order_acquire);
    state.slot.meter = meter;
    os_unfair_lock_unlock(&state.slotLock);
    state.published.store(serial, std::memory_order_release);
    if (replaced) {
        brixGraphicsVideoFrameRelease(replaced);
    }
}

static void
clearSlot(BxCameraState& state) {
    os_unfair_lock_lock(&state.slotLock);
    void* replaced = state.slot.frame;
    state.slot.frame = nullptr;
    os_unfair_lock_unlock(&state.slotLock);
    if (replaced) {
        brixGraphicsVideoFrameRelease(replaced);
    }
}

static BxCameraControls
currentControls(BxCameraState& state) {
    std::lock_guard<std::mutex> guard(state.controlLock);
    return state.controls;
}

static int32_t
focusModeOf(AVCaptureFocusMode mode) {
    switch (mode) {
        case AVCaptureFocusModeLocked:
            return kBxCameraFocusLocked;
        case AVCaptureFocusModeAutoFocus:
            return kBxCameraFocusOnce;
        default:
            return kBxCameraFocusContinuous;
    }
}

static int32_t
exposureModeOf(AVCaptureExposureMode mode) {
    switch (mode) {
        case AVCaptureExposureModeLocked:
            return kBxCameraExposureLocked;
        case AVCaptureExposureModeCustom:
            return kBxCameraExposureCustom;
        default:
            return kBxCameraExposureContinuous;
    }
}

static void
readMeter(BxCameraOutput* output, AVCaptureDevice* device, BxCameraMeter& meter) {
    meter = restingMeter();
    if (!device) {
        return;
    }
    double* values = meter.values;
    int32_t flags = 0;
    if (device.adjustingFocus) {
        flags |= kBxCameraMeterAdjustingFocus;
    }
    if (device.adjustingExposure) {
        flags |= kBxCameraMeterAdjustingExposure;
    }
    if (device.adjustingWhiteBalance) {
        flags |= kBxCameraMeterAdjustingWhiteBalance;
    }
    if (device.hasTorch && device.torchAvailable) {
        flags |= kBxCameraMeterTorchAvailable;
    }
    if (device.hasTorch && device.torchActive) {
        flags |= kBxCameraMeterTorchActive;
        values[kBxCameraMeterTorchLevel] = device.torchLevel;
    }
    values[kBxCameraMeterFocusMode] = focusModeOf(device.focusMode);
    values[kBxCameraMeterExposureMode] = exposureModeOf(device.exposureMode);
    values[kBxCameraMeterWhiteBalanceMode] =
        device.whiteBalanceMode == AVCaptureWhiteBalanceModeLocked ? kBxCameraWhiteBalanceLocked : kBxCameraWhiteBalanceContinuous;
    AVCaptureDevice* primary = nil;
    if (@available(macOS 12.0, iOS 15.0, *)) {
        primary = device.activePrimaryConstituentDevice;
    }
    AVCaptureDevice* lens = primary ?: device;
    if (lens != output->constituent) {
        output->constituent = lens;
        output->constituentKind = kindOf(lens);
    }
    values[kBxCameraMeterLens] = output->constituentKind;
#if TARGET_OS_IPHONE
    values[kBxCameraMeterISO] = device.ISO;
    values[kBxCameraMeterExposureDuration] = secondsOf(device.exposureDuration) * 1e9;
    values[kBxCameraMeterLensPosition] = device.lensPosition;
    values[kBxCameraMeterExposureOffset] = device.exposureTargetOffset;
    values[kBxCameraMeterExposureBias] = device.exposureTargetBias;
    values[kBxCameraMeterAperture] = device.lensAperture;
    AVCaptureWhiteBalanceGains gains = device.deviceWhiteBalanceGains;
    values[kBxCameraMeterGainRed] = gains.redGain;
    values[kBxCameraMeterGainGreen] = gains.greenGain;
    values[kBxCameraMeterGainBlue] = gains.blueGain;
    float ceiling = device.maxWhiteBalanceGain;
    if (gains.redGain >= 1 && gains.greenGain >= 1 && gains.blueGain >= 1 && gains.redGain <= ceiling &&
            gains.greenGain <= ceiling && gains.blueGain <= ceiling) {
        AVCaptureWhiteBalanceTemperatureAndTintValues balance = [device temperatureAndTintValuesForDeviceWhiteBalanceGains:gains];
        values[kBxCameraMeterTemperature] = balance.temperature;
        values[kBxCameraMeterTint] = balance.tint;
    }
    values[kBxCameraMeterZoom] = device.videoZoomFactor;
    if (device.rampingVideoZoom) {
        flags |= kBxCameraMeterRampingZoom;
    }
#endif
    values[kBxCameraMeterFlags] = flags;
}

@implementation BxCameraOutput

- (void)captureOutput:(AVCaptureOutput*)output
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
           fromConnection:(AVCaptureConnection*)connection {
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (!owner) {
        return;
    }
    CMTime presented = CMSampleBufferGetPresentationTimeStamp(sampleBuffer);
    int64_t time = CMTIME_IS_NUMERIC(presented) ? CMTimeConvertScale(presented, 1000000000, kCMTimeRoundingMethod_Default).value : hostNanos();
    BxCameraMeter meter;
    readMeter(self, self.device, meter);
    bxCameraRecorderAppendVideo(*owner->recorder, sampleBuffer);
    publishBuffer(*owner, CMSampleBufferGetImageBuffer(sampleBuffer), time, owner->angle.load(std::memory_order_acquire), meter);
}

- (void)captureOutput:(AVCaptureOutput*)output
      didDropSampleBuffer:(CMSampleBufferRef)sampleBuffer
           fromConnection:(AVCaptureConnection*)connection {
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (owner) {
        owner->dropped.fetch_add(1, std::memory_order_relaxed);
        bxCameraRecorderNoteDropped(*owner->recorder);
    }
}

@end

@implementation BxCameraKeyObserver

- (void)observeValueForKeyPath:(NSString*)path
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id>*)change
                       context:(void*)context {
    void (^work)(void) = handler;
    if (work) {
        work();
    }
}

- (void)detach {
    if (target) {
        [target removeObserver:self forKeyPath:keyPath];
        target = nil;
    }
    handler = nil;
}

@end

struct BxSyntheticCanvas {
    uint8_t* luma;
    size_t lumaRow;
    uint8_t* chroma;
    size_t chromaRow;
    int32_t width;
    int32_t height;
    int32_t turns;
    bool wide;
    double zoom;
    double gains[3];
};

struct BxSyntheticColor {
    uint8_t y;
    uint8_t cb;
    uint8_t cr;
};

static BxSyntheticColor
syntheticColor(double red, double green, double blue) {
    double luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue;
    double cb = (blue - luma) / 1.8556 + 0.5;
    double cr = (red - luma) / 1.5748 + 0.5;
    auto byte = [](double value) {
        return static_cast<uint8_t>(std::lround(std::min(1.0, std::max(0.0, value)) * 255.0));
    };
    return BxSyntheticColor{byte(luma), byte(cb), byte(cr)};
}

static BxSyntheticColor
shade(const BxSyntheticCanvas& canvas, double red, double green, double blue) {
    return syntheticColor(
        std::min(1.0, red * canvas.gains[0]),
        std::min(1.0, green * canvas.gains[1]),
        std::min(1.0, blue * canvas.gains[2])
    );
}

static int32_t
uprightWidth(const BxSyntheticCanvas& canvas) {
    return canvas.turns % 2 ? canvas.height : canvas.width;
}

static int32_t
uprightHeight(const BxSyntheticCanvas& canvas) {
    return canvas.turns % 2 ? canvas.width : canvas.height;
}

static uint16_t
wideSample(uint8_t value) {
    return static_cast<uint16_t>((static_cast<uint32_t>(value) * 1023u / 255u) << 6);
}

static void
fillBuffer(const BxSyntheticCanvas& canvas, int32_t left, int32_t top, int32_t right, int32_t bottom, BxSyntheticColor color) {
    left = std::max(0, left);
    top = std::max(0, top);
    right = std::min(canvas.width, right);
    bottom = std::min(canvas.height, bottom);
    if (left >= right || top >= bottom) {
        return;
    }
    if (canvas.wide) {
        uint16_t luma = wideSample(color.y);
        uint16_t cb = wideSample(color.cb);
        uint16_t cr = wideSample(color.cr);
        for (int32_t row = top; row < bottom; ++row) {
            uint16_t* line = reinterpret_cast<uint16_t*>(canvas.luma + static_cast<size_t>(row) * canvas.lumaRow);
            std::fill(line + left, line + right, luma);
        }
        for (int32_t row = top / 2; row < (bottom + 1) / 2; ++row) {
            uint16_t* line = reinterpret_cast<uint16_t*>(canvas.chroma + static_cast<size_t>(row) * canvas.chromaRow);
            for (int32_t column = left / 2; column < (right + 1) / 2; ++column) {
                line[column * 2] = cb;
                line[column * 2 + 1] = cr;
            }
        }
        return;
    }
    for (int32_t row = top; row < bottom; ++row) {
        memset(canvas.luma + static_cast<size_t>(row) * canvas.lumaRow + left, color.y, static_cast<size_t>(right - left));
    }
    for (int32_t row = top / 2; row < (bottom + 1) / 2; ++row) {
        uint8_t* line = canvas.chroma + static_cast<size_t>(row) * canvas.chromaRow;
        for (int32_t column = left / 2; column < (right + 1) / 2; ++column) {
            line[column * 2] = color.cb;
            line[column * 2 + 1] = color.cr;
        }
    }
}

static void
fillUpright(const BxSyntheticCanvas& canvas, double x, double y, double width, double height, BxSyntheticColor color) {
    double centerX = uprightWidth(canvas) / 2.0;
    double centerY = uprightHeight(canvas) / 2.0;
    double zoom = canvas.zoom;
    int32_t left = static_cast<int32_t>(std::lround(centerX + (x - centerX) * zoom));
    int32_t top = static_cast<int32_t>(std::lround(centerY + (y - centerY) * zoom));
    int32_t right = static_cast<int32_t>(std::lround(centerX + (x + width - centerX) * zoom));
    int32_t bottom = static_cast<int32_t>(std::lround(centerY + (y + height - centerY) * zoom));
    switch (canvas.turns) {
        case 1:
            fillBuffer(canvas, top, canvas.height - right, bottom, canvas.height - left, color);
            break;
        case 2:
            fillBuffer(canvas, canvas.width - right, canvas.height - bottom, canvas.width - left, canvas.height - top, color);
            break;
        case 3:
            fillBuffer(canvas, canvas.width - bottom, left, canvas.width - top, right, color);
            break;
        default:
            fillBuffer(canvas, left, top, right, bottom, color);
            break;
    }
}

static void
drawSynthetic(const BxSyntheticCanvas& canvas, uint64_t tick) {
    double width = uprightWidth(canvas);
    double height = uprightHeight(canvas);
    double unit = std::min(width, height);
    BxSyntheticColor black = shade(canvas, 0, 0, 0);
    BxSyntheticColor white = shade(canvas, 1, 1, 1);
    BxSyntheticColor gloom = shade(canvas, 0.1, 0.1, 0.1);
    BxSyntheticColor dim = shade(canvas, 0.25, 0.25, 0.25);
    BxSyntheticColor accent = shade(canvas, 1, 0.8, 0.1);
    BxSyntheticCanvas flat = canvas;
    flat.zoom = 1;
    fillUpright(flat, 0, 0, width, height, black);

    const double bars[7][3] = {
        {0.75, 0.75, 0.75},
        {0.75, 0.75, 0},
        {0, 0.75, 0.75},
        {0, 0.75, 0},
        {0.75, 0, 0.75},
        {0.75, 0, 0},
        {0, 0, 0.75},
    };
    const int castellations[7] = {6, -1, 4, -1, 2, -1, 0};
    double barsBottom = height * 0.58;
    double stripBottom = height * 0.66;
    double rampBottom = height * 0.8;
    for (int index = 0; index < 7; ++index) {
        double left = std::floor(width * index / 7);
        double right = std::floor(width * (index + 1) / 7);
        fillUpright(canvas, left, 0, right - left, barsBottom, shade(canvas, bars[index][0], bars[index][1], bars[index][2]));
        int reverse = castellations[index];
        BxSyntheticColor strip = reverse < 0 ? gloom : shade(canvas, bars[reverse][0], bars[reverse][1], bars[reverse][2]);
        fillUpright(canvas, left, barsBottom, right - left, stripBottom - barsBottom, strip);
    }
    int32_t columns = static_cast<int32_t>(width);
    for (int32_t column = 0; column < columns; ++column) {
        double level = columns > 1 ? static_cast<double>(column) / (columns - 1) : 0;
        fillUpright(canvas, column, stripBottom, 1, rampBottom - stripBottom, shade(canvas, level, level, level));
    }
    fillUpright(canvas, 0, rampBottom, width, height - rampBottom, gloom);

    double sweep = std::fmod(static_cast<double>(tick) / 90.0, 1.0) * width;
    fillUpright(canvas, sweep - unit * 0.01, rampBottom, unit * 0.02, height - rampBottom, accent);

    double block = unit * 0.035;
    double gap = block * 0.35;
    double run = 16 * block + 15 * gap;
    double rowTop = rampBottom + (height - rampBottom - block) / 2;
    for (int bit = 0; bit < 16; ++bit) {
        bool on = ((tick >> (15 - bit)) & 1u) != 0;
        fillUpright(canvas, (width - run) / 2 + bit * (block + gap), rowTop, block, block, on ? white : dim);
    }

    double centerX = width / 2;
    double centerY = height / 2;
    double line = std::max(2.0, unit * 0.006);
    double arm = unit * 0.09;
    fillUpright(canvas, centerX - arm, centerY - line / 2, arm * 2, line, white);
    fillUpright(canvas, centerX - line / 2, centerY - arm, line, arm * 2, white);
    double box = unit * 0.28;
    double corner = box * 0.3;
    for (int sx = -1; sx <= 1; sx += 2) {
        for (int sy = -1; sy <= 1; sy += 2) {
            double cornerX = centerX + sx * box;
            double cornerY = centerY + sy * box;
            fillUpright(canvas, sx < 0 ? cornerX : cornerX - corner, sy < 0 ? cornerY : cornerY - line, corner, line, white);
            fillUpright(canvas, sx < 0 ? cornerX : cornerX - line, sy < 0 ? cornerY : cornerY - corner, line, corner, white);
        }
    }
    double turn = static_cast<double>(tick % 60) / 60.0 * 2 * M_PI;
    double orbit = box * 0.7;
    double dot = unit * 0.03;
    fillUpright(canvas, centerX + std::sin(turn) * orbit - dot / 2, centerY - std::cos(turn) * orbit - dot / 2, dot, dot, accent);

    double marker = unit * 0.05;
    double markerTop = height * 0.04;
    for (int step = 0; step < 4; ++step) {
        double span = marker * (step + 1) / 2;
        fillUpright(canvas, centerX - span / 2, markerTop + step * marker / 4, span, marker / 4, white);
    }
}

static int32_t
syntheticTurns(int32_t angle) {
    return ((angle + 45) / 90 % 4 + 4) % 4;
}

static double
approach(double current, double goal, double rate, double elapsed) {
    return goal + (current - goal) * std::exp(-rate * elapsed);
}

static void
syntheticGains(double temperature, double tint, double* gains) {
    double red = 1.0 + 0.00025 * (temperature - 2000);
    double blue = 0.4 + 6000.0 / temperature;
    double green = 1.0 - 0.004 * tint;
    double least = std::min(red, std::min(green, blue));
    gains[0] = red / least;
    gains[1] = green / least;
    gains[2] = blue / least;
}

static void
syntheticBalance(double red, double green, double blue, double& temperature, double& tint) {
    double wanted = red / std::max(0.001, blue);
    double low = 2000;
    double high = 12000;
    for (int step = 0; step < 40; ++step) {
        double middle = (low + high) / 2;
        double ratio = (1.0 + 0.00025 * (middle - 2000)) / (0.4 + 6000.0 / middle);
        if (ratio < wanted) {
            low = middle;
        } else {
            high = middle;
        }
    }
    temperature = (low + high) / 2;
    double scale = (1.0 + 0.00025 * (temperature - 2000)) / std::max(0.001, red);
    tint = clampValue((1.0 - green * scale) / 0.004, -150, 150);
}

static double
sceneTemperature(const BxSyntheticModel& model) {
    return 5200 + 350 * std::sin(model.seconds * 0.13);
}

static double
sceneTint(const BxSyntheticModel& model) {
    return 6 * std::sin(model.seconds * 0.09);
}

static double
sceneFocus(const BxSyntheticModel& model, const BxCameraControls& controls) {
    double x = controls.focusPointed ? controls.focusX : 0.5;
    double goal = clampValue(0.3 + 0.45 * x + 0.04 * std::sin(model.seconds * 0.27), 0, 1);
    if (controls.focusRange == kBxCameraFocusRangeNear) {
        return std::min(goal, 0.5);
    }
    if (controls.focusRange == kBxCameraFocusRangeFar) {
        return std::max(goal, 0.5);
    }
    return goal;
}

static double
sceneLight(const BxSyntheticModel& model, const BxCameraControls& controls, double torch) {
    double y = controls.exposurePointed ? controls.exposureY : 0.5;
    return (0.75 + 0.5 * (1 - y)) * (1 + 0.12 * std::sin(model.seconds * 0.35)) * (1 + torch * 0.6);
}

static int32_t
pressureLevel(BxCameraState& state) {
    return std::max(state.systemLevel.load(std::memory_order_acquire), state.thermal.load(std::memory_order_acquire));
}

static void
advanceSynthetic(BxCameraState& state, const BxSyntheticSetup& setup, const BxCameraControls& controls, BxCameraMeter& meter, double* look) {
    BxSyntheticModel& model = state.model;
    double elapsed = setup.interval / 1e9;
    model.seconds += elapsed;

    double target = clampValue(controls.zoom, setup.minZoom, setup.maxZoom);
    bool ramping = false;
    if (controls.zoomRate > 0 && std::fabs(model.zoom - target) > 1e-4) {
        double factor = std::pow(2.0, controls.zoomRate * elapsed);
        model.zoom = model.zoom < target ? std::min(model.zoom * factor, target) : std::max(model.zoom / factor, target);
        ramping = std::fabs(model.zoom - target) > 1e-4;
    } else {
        model.zoom = target;
    }

    if (controls.focusTrigger != model.focusTrigger) {
        model.focusTrigger = controls.focusTrigger;
        if (controls.focusMode == kBxCameraFocusOnce) {
            model.lensGoal = sceneFocus(model, controls);
        } else if (controls.focusMode == kBxCameraFocusLocked) {
            model.lensGoal = controls.lens >= 0 ? clampValue(controls.lens, 0, 1) : model.lens;
        }
    }
    if (controls.focusMode == kBxCameraFocusContinuous) {
        model.lensGoal = sceneFocus(model, controls);
    }
    double travel = model.lensGoal - model.lens;
    double step = clampValue(travel * 10 * elapsed, -1.8 * elapsed, 1.8 * elapsed);
    model.lens = std::fabs(travel) < 0.002 ? model.lensGoal : model.lens + step;

    bool torchAvailable = !setup.front && pressureLevel(state) < kBxCameraPressureSerious;
    double torch = torchAvailable ? clampValue(controls.torch, 0, 1) : 0;
    double light = sceneLight(model, controls, torch);
    double bias = clampValue(controls.bias, -8, 8);
    double needed = kBxSyntheticExposure * std::pow(2.0, bias) / light;
    double longest = elapsed;
    if (controls.longest > 0) {
        longest = std::min(longest, controls.longest / 1e9);
    }
    if (controls.exposureTrigger != model.exposureTrigger) {
        model.exposureTrigger = controls.exposureTrigger;
        model.heldIso = model.iso;
        model.heldDuration = model.duration;
    }
    double isoGoal = model.iso;
    double durationGoal = model.duration;
    double speed = 6;
    if (controls.exposureMode == kBxCameraExposureContinuous) {
        durationGoal = std::min(1.0 / 60.0, longest);
        if (needed / durationGoal > 3200) {
            durationGoal = std::min(needed / 3200, longest);
        }
        isoGoal = clampValue(needed / durationGoal, 25, 3200);
    } else if (controls.exposureMode == kBxCameraExposureLocked) {
        isoGoal = model.heldIso;
        durationGoal = model.heldDuration;
        speed = 30;
    } else {
        durationGoal = controls.duration > 0 ? clampValue(controls.duration / 1e9, 1.0 / 8000.0, 1.0 / 3.0) : model.heldDuration;
        isoGoal = controls.iso > 0 ? clampValue(controls.iso, 25, 3200) : model.heldIso;
        speed = 30;
    }
    model.iso = std::exp(approach(std::log(model.iso), std::log(isoGoal), speed, elapsed));
    model.duration = std::exp(approach(std::log(model.duration), std::log(durationGoal), speed, elapsed));
    double exposure = model.iso * model.duration;
    double offset = std::log2(exposure * light / (kBxSyntheticExposure * std::pow(2.0, bias)));
    double brightness = clampValue(exposure * light / kBxSyntheticExposure, 0.05, 8);

    double sceneT = sceneTemperature(model);
    double sceneTi = sceneTint(model);
    if (controls.whiteBalanceTrigger != model.whiteBalanceTrigger) {
        model.whiteBalanceTrigger = controls.whiteBalanceTrigger;
        if (controls.whiteBalanceMode == kBxCameraWhiteBalanceGrayWorld) {
            model.whiteGoal = sceneT;
            model.tintGoal = sceneTi;
        } else if (controls.whiteBalanceMode == kBxCameraWhiteBalanceLocked) {
            model.whiteGoal = model.temperature;
            model.tintGoal = model.tint;
        } else if (controls.whiteBalanceMode == kBxCameraWhiteBalanceTemperature) {
            model.whiteGoal = clampValue(controls.temperature, 2000, 12000);
            model.tintGoal = clampValue(controls.tint, -150, 150);
        } else if (controls.whiteBalanceMode == kBxCameraWhiteBalanceGains) {
            syntheticBalance(controls.red, controls.green, controls.blue, model.whiteGoal, model.tintGoal);
        }
    }
    double balanceSpeed = 10;
    if (controls.whiteBalanceMode == kBxCameraWhiteBalanceContinuous) {
        model.whiteGoal = sceneT;
        model.tintGoal = sceneTi;
        balanceSpeed = 3;
    }
    model.temperature = approach(model.temperature, model.whiteGoal, balanceSpeed, elapsed);
    model.tint = approach(model.tint, model.tintGoal, balanceSpeed, elapsed);
    double gains[3];
    double neutral[3];
    syntheticGains(model.temperature, model.tint, gains);
    syntheticGains(sceneT, sceneTi, neutral);
    double balance[3] = {gains[0] / neutral[0], gains[1] / neutral[1], gains[2] / neutral[2]};
    for (int channel = 0; channel < 3; ++channel) {
        look[channel] = brightness * balance[channel] / balance[1];
    }

    int32_t flags = 0;
    if (std::fabs(model.lensGoal - model.lens) > 0.004) {
        flags |= kBxCameraMeterAdjustingFocus;
    }
    if (std::fabs(std::log2(model.iso / isoGoal)) > 0.03 || std::fabs(std::log2(model.duration / durationGoal)) > 0.03) {
        flags |= kBxCameraMeterAdjustingExposure;
    }
    if (std::fabs(model.temperature - model.whiteGoal) > 20 || std::fabs(model.tint - model.tintGoal) > 0.5) {
        flags |= kBxCameraMeterAdjustingWhiteBalance;
    }
    if (torchAvailable) {
        flags |= kBxCameraMeterTorchAvailable;
    }
    if (torch > 0) {
        flags |= kBxCameraMeterTorchActive;
    }
    if (ramping) {
        flags |= kBxCameraMeterRampingZoom;
    }
    int32_t lens = kBxCameraKindTrueDepth;
    if (!setup.front) {
        lens = model.zoom < 2 ? kBxCameraKindUltraWide : model.zoom < 6 ? kBxCameraKindWide : kBxCameraKindTelephoto;
    }
    double* values = meter.values;
    values[kBxCameraMeterISO] = model.iso;
    values[kBxCameraMeterExposureDuration] = model.duration * 1e9;
    values[kBxCameraMeterLensPosition] = model.lens;
    values[kBxCameraMeterExposureOffset] = offset;
    values[kBxCameraMeterExposureBias] = bias;
    values[kBxCameraMeterGainRed] = gains[0];
    values[kBxCameraMeterGainGreen] = gains[1];
    values[kBxCameraMeterGainBlue] = gains[2];
    values[kBxCameraMeterTemperature] = model.temperature;
    values[kBxCameraMeterTint] = model.tint;
    values[kBxCameraMeterZoom] = model.zoom;
    values[kBxCameraMeterLens] = lens;
    values[kBxCameraMeterFlags] = flags;
    values[kBxCameraMeterTorchLevel] = torch;
    values[kBxCameraMeterAperture] = setup.front ? 2.2 : 1.78;
    values[kBxCameraMeterFocusMode] = controls.focusMode;
    values[kBxCameraMeterExposureMode] = controls.exposureMode;
    values[kBxCameraMeterWhiteBalanceMode] =
        controls.whiteBalanceMode == kBxCameraWhiteBalanceContinuous ? kBxCameraWhiteBalanceContinuous : kBxCameraWhiteBalanceLocked;
}

static bool
preparePool(BxCameraState& state, const BxSyntheticSetup& setup) {
    if (state.pool && state.poolWidth == setup.width && state.poolHeight == setup.height && state.poolPixel == setup.pixel) {
        return true;
    }
    if (state.pool) {
        CVPixelBufferPoolRelease(state.pool);
        state.pool = nullptr;
    }
    if (setup.width <= 0 || setup.height <= 0) {
        return false;
    }
    NSDictionary* attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(setup.pixel),
        (id)kCVPixelBufferWidthKey: @(setup.width),
        (id)kCVPixelBufferHeightKey: @(setup.height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    NSDictionary* options = @{(id)kCVPixelBufferPoolMinimumBufferCountKey: @6};
    CVPixelBufferPoolRef pool = nullptr;
    if (CVPixelBufferPoolCreate(nullptr, (__bridge CFDictionaryRef)options, (__bridge CFDictionaryRef)attributes, &pool) != kCVReturnSuccess) {
        return false;
    }
    state.pool = pool;
    state.poolWidth = setup.width;
    state.poolHeight = setup.height;
    state.poolPixel = setup.pixel;
    return true;
}

static void
tagSynthetic(CVPixelBufferRef buffer, int32_t space) {
    CFStringRef matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2;
    CFStringRef primaries = kCVImageBufferColorPrimaries_ITU_R_709_2;
    CFStringRef transfer = kCVImageBufferTransferFunction_ITU_R_709_2;
    if (space == kBxCameraColorDisplayP3) {
        primaries = kCVImageBufferColorPrimaries_P3_D65;
    } else if (space == kBxCameraColorHLG) {
        matrix = kCVImageBufferYCbCrMatrix_ITU_R_2020;
        primaries = kCVImageBufferColorPrimaries_ITU_R_2020;
        transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG;
    } else if (space == kBxCameraColorAppleLog) {
        matrix = kCVImageBufferYCbCrMatrix_ITU_R_2020;
        primaries = kCVImageBufferColorPrimaries_ITU_R_2020;
        transfer = kCVImageBufferTransferFunction_ITU_R_2020;
        if (@available(macOS 14.2, iOS 17.2, *)) {
            CVBufferSetAttachment(
                buffer,
                kCVImageBufferLogTransferFunctionKey,
                kCVImageBufferLogTransferFunction_AppleLog,
                kCVAttachmentMode_ShouldPropagate
            );
        }
    }
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer, kCVAttachmentMode_ShouldPropagate);
}

static void
renderSynthetic(BxCameraState& state) {
    if (state.closing.load(std::memory_order_acquire) || state.paused.load(std::memory_order_acquire)) {
        return;
    }
    BxSyntheticSetup setup;
    {
        std::lock_guard<std::mutex> guard(state.setupLock);
        setup = state.setup;
    }
    if (!preparePool(state, setup)) {
        state.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    BxCameraControls controls = currentControls(state);
    BxCameraMeter meter = restingMeter();
    double look[3] = {1, 1, 1};
    advanceSynthetic(state, setup, controls, meter, look);
    CVPixelBufferRef buffer = nullptr;
    if (CVPixelBufferPoolCreatePixelBuffer(nullptr, state.pool, &buffer) != kCVReturnSuccess || !buffer) {
        state.dropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    tagSynthetic(buffer, setup.space);
    int32_t angle = state.angle.load(std::memory_order_acquire);
    CVPixelBufferLockBaseAddress(buffer, 0);
    BxSyntheticCanvas canvas;
    canvas.luma = static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(buffer, 0));
    canvas.lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0);
    canvas.chroma = static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(buffer, 1));
    canvas.chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1);
    canvas.width = static_cast<int32_t>(CVPixelBufferGetWidth(buffer));
    canvas.height = static_cast<int32_t>(CVPixelBufferGetHeight(buffer));
    canvas.turns = syntheticTurns(angle);
    canvas.wide = isTenBit(setup.pixel);
    canvas.zoom = meter.values[kBxCameraMeterZoom];
    canvas.gains[0] = look[0];
    canvas.gains[1] = look[1];
    canvas.gains[2] = look[2];
    if (canvas.luma && canvas.chroma) {
        drawSynthetic(canvas, state.tick);
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    bxCameraMetadataSynthetic(
        state,
        state.model.seconds,
        state.tick,
        canvas.zoom,
        canvas.width,
        canvas.height,
        angle,
        state.mirrored.load(std::memory_order_acquire)
    );
    state.tick += 1;
    int64_t time = hostNanos();
    bxCameraRecorderAppendSynthetic(*state.recorder, buffer, time, angle);
    publishBuffer(state, buffer, time, angle, meter);
    bxCameraDepthPublishSynthetic(state, time);
    CVPixelBufferRelease(buffer);
}

static void
stopSynthetic(BxCameraState& state) {
    if (state.timer) {
        dispatch_source_cancel(state.timer);
        state.timer = nil;
    }
}

static void startSynthetic(const std::shared_ptr<BxCameraState>& owner);

static void
stopCapture(BxCameraState& state) {
    if (state.session && state.session.running) {
        [state.session stopRunning];
    }
}

static void
watchPressure(const std::shared_ptr<BxCameraState>& owner, AVCaptureDevice* device) {
    BxCameraState& state = *owner;
    [state.pressureObserver detach];
    state.pressureObserver = nil;
    state.systemLevel.store(kBxCameraPressureNominal, std::memory_order_release);
    state.systemFactors.store(0, std::memory_order_release);
#if TARGET_OS_IPHONE
    if (!device) {
        postKind(state, kBxCameraEventPressure, 0);
        return;
    }
    std::weak_ptr<BxCameraState> weak = owner;
    __weak AVCaptureDevice* watched = device;
    void (^read)(void) = ^{
        std::shared_ptr<BxCameraState> current = weak.lock();
        AVCaptureDevice* source = watched;
        if (!current || !source || current->closing.load(std::memory_order_acquire)) {
            return;
        }
        AVCaptureSystemPressureState* pressure = source.systemPressureState;
        AVCaptureSystemPressureLevel level = pressure.level;
        int32_t value = kBxCameraPressureNominal;
        if ([level isEqualToString:AVCaptureSystemPressureLevelFair]) {
            value = kBxCameraPressureFair;
        } else if ([level isEqualToString:AVCaptureSystemPressureLevelSerious]) {
            value = kBxCameraPressureSerious;
        } else if ([level isEqualToString:AVCaptureSystemPressureLevelCritical]) {
            value = kBxCameraPressureCritical;
        } else if ([level isEqualToString:AVCaptureSystemPressureLevelShutdown]) {
            value = kBxCameraPressureShutdown;
        }
        int32_t factors = static_cast<int32_t>(pressure.factors & 15u);
        bool changed = current->systemLevel.exchange(value, std::memory_order_acq_rel) != value;
        changed = current->systemFactors.exchange(factors, std::memory_order_acq_rel) != factors || changed;
        if (changed) {
            postKind(*current, kBxCameraEventPressure, 0);
        }
    };
    BxCameraKeyObserver* observer = [BxCameraKeyObserver new];
    observer->handler = read;
    observer->target = device;
    observer->keyPath = @"systemPressureState";
    [device addObserver:observer forKeyPath:@"systemPressureState" options:0 context:nullptr];
    state.pressureObserver = observer;
    read();
#else
    (void)device;
#endif
    postKind(state, kBxCameraEventPressure, 0);
}

static void
teardownCapture(BxCameraState& state) {
    bxCameraRecorderDetach(*state.recorder);
    stopCapture(state);
    for (id observer in state.observers) {
        [NSNotificationCenter.defaultCenter removeObserver:observer];
    }
    state.observers = nil;
    [state.pressureObserver detach];
    state.pressureObserver = nil;
    if (state.output) {
        [state.output setSampleBufferDelegate:nil queue:nil];
    }
    if (state.session) {
        [state.session beginConfiguration];
        if (state.input) {
            [state.session removeInput:state.input];
        }
        if (state.output) {
            [state.session removeOutput:state.output];
        }
        bxCameraPhotoTeardown(state, state.session);
        bxCameraControlTeardown(state, state.session);
        bxCameraDepthTeardown(state, state.session);
        bxCameraMetadataTeardown(state, state.session);
        [state.session commitConfiguration];
    }
    state.delegate.device = nil;
    state.session = nil;
    state.input = nil;
    state.output = nil;
    state.delegate = nil;
    state.device = nil;
    state.chosenFormat = nil;
}

static bool
wantsSynthetic(BxCameraState& state) {
    if (state.forcesSynthetic || isSyntheticId(state.requestedId)) {
        return true;
    }
    return brixCameraPrefersSynthetic() && !hasPhysicalCamera();
}

static void reconcile(const std::shared_ptr<BxCameraState>& owner);

#if TARGET_OS_IPHONE
static int32_t
interfaceAngle(CALayer* layer, bool front) {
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
            return front ? 0 : 180;
        case UIInterfaceOrientationLandscapeRight:
            return front ? 180 : 0;
        default:
            return 90;
    }
}

static UIWindowScene*
sceneOf(CALayer* layer) {
    for (CALayer* current = layer; current; current = current.superlayer) {
        id delegate = current.delegate;
        if ([delegate isKindOfClass:UIView.class]) {
            return static_cast<UIView*>(delegate).window.windowScene;
        }
    }
    return nil;
}
#endif

static void
updateRotation(BxCameraState& state) {
#if TARGET_OS_IPHONE
    CALayer* layer = state.layer;
    if (state.rotationSynthetic) {
        if (layer) {
            state.angle.store(interfaceAngle(layer, state.mirrored.load(std::memory_order_acquire)), std::memory_order_release);
        }
        return;
    }
    AVCaptureDeviceRotationCoordinator* coordinator = state.coordinator;
    if (coordinator) {
        CGFloat degrees = layer ? coordinator.videoRotationAngleForHorizonLevelPreview
                                : coordinator.videoRotationAngleForHorizonLevelCapture;
        state.angle.store(static_cast<int32_t>(std::lround(degrees)) % 360, std::memory_order_release);
        bxCameraRecorderSetAngle(*state.recorder, static_cast<int32_t>(std::lround(coordinator.videoRotationAngleForHorizonLevelCapture)) % 360);
    }
#else
    state.angle.store(0, std::memory_order_release);
#endif
}

static void
refreshRotation(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    [state.rotationObserver detach];
    state.rotationObserver = nil;
#if TARGET_OS_IPHONE
    state.coordinator = nil;
    CALayer* layer = state.layer;
    NSObject* target = nil;
    NSString* keyPath = nil;
    if (state.rotationSynthetic) {
        target = sceneOf(layer);
        keyPath = @"effectiveGeometry";
    } else if (state.rotationDevice) {
        state.coordinator = [[AVCaptureDeviceRotationCoordinator alloc] initWithDevice:state.rotationDevice previewLayer:layer];
        target = state.coordinator;
        keyPath = layer ? @"videoRotationAngleForHorizonLevelPreview" : @"videoRotationAngleForHorizonLevelCapture";
    }
    updateRotation(state);
    if (target) {
        BxCameraRotationObserver* observer = [BxCameraRotationObserver new];
        observer->state = owner;
        observer->target = target;
        observer->keyPath = keyPath;
        [target addObserver:observer forKeyPath:keyPath options:0 context:nullptr];
        state.rotationObserver = observer;
    }
#else
    updateRotation(state);
#endif
}

static void
onMain(const std::shared_ptr<BxCameraState>& owner, void (^work)(const std::shared_ptr<BxCameraState>&)) {
#if TARGET_OS_IPHONE
    if (NSThread.isMainThread) {
        work(owner);
        return;
    }
    std::shared_ptr<BxCameraState> kept = owner;
    dispatch_async(dispatch_get_main_queue(), ^{
        work(kept);
    });
#else
    (void)owner;
    (void)work;
#endif
}

@implementation BxCameraRotationObserver

- (void)observeValueForKeyPath:(NSString*)path
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id>*)change
                       context:(void*)context {
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (owner) {
        updateRotation(*owner);
    }
}

- (void)detach {
    if (target) {
        [target removeObserver:self forKeyPath:keyPath];
        target = nil;
    }
}

@end

static void
noteRotationSource(const std::shared_ptr<BxCameraState>& owner, AVCaptureDevice* device, bool synthetic) {
    onMain(owner, ^(const std::shared_ptr<BxCameraState>& kept) {
        if (kept->closing.load(std::memory_order_acquire)) {
            return;
        }
        kept->rotationDevice = device;
        kept->rotationSynthetic = synthetic;
        refreshRotation(kept);
    });
}

static bool
syntheticFront(BxCameraState& state) {
    return state.requestedId == kBxSyntheticFront ||
        (!isSyntheticId(state.requestedId) && state.requestedPosition == kBxCameraPositionFront);
}

static void
configureSynthetic(BxCameraState& state) {
    bool front = syntheticFront(state);
    std::string identifier = front ? kBxSyntheticFront : kBxSyntheticBack;
    size_t count = 0;
    const BxSyntheticFormat* formats = syntheticFormats(front, count);
    int32_t space = state.requestedSpace;
    int32_t index = front ? 1 : 2;
    if (state.requestedFormat >= 0 && state.requestedFormatDevice == identifier && static_cast<size_t>(state.requestedFormat) < count) {
        index = state.requestedFormat;
    } else if (space >= 0 && !(formats[index].spaces & (1u << space))) {
        for (size_t candidate = 0; candidate < count; ++candidate) {
            if (formats[candidate].spaces & (1u << space)) {
                index = static_cast<int32_t>(candidate);
                break;
            }
        }
    }
    const BxSyntheticFormat& format = formats[index];
    if (space < 0 || !(format.spaces & (1u << space))) {
        space = kBxCameraColorSRGB;
    }
    double rate = std::min(30.0, format.maxRate);
    if (state.rateNumerator > 0 && state.rateDenominator > 0) {
        rate = clampValue(static_cast<double>(state.rateNumerator) / state.rateDenominator, format.minRate, format.maxRate);
    }
    int32_t stabilization = state.requestedStabilization;
    if (stabilization == kBxCameraStabilizationAuto) {
        stabilization = (format.stabilizations & (1u << kBxCameraStabilizationPreviewOptimized)) ? kBxCameraStabilizationPreviewOptimized
            : (format.stabilizations & (1u << kBxCameraStabilizationStandard)) ? kBxCameraStabilizationStandard
            : kBxCameraStabilizationOff;
    } else if (stabilization < 0 || !(format.stabilizations & (1u << stabilization))) {
        stabilization = kBxCameraStabilizationOff;
    }
    state.syntheticFront = front;
    state.syntheticFormat = index;
    state.syntheticSpace = space;
    state.syntheticStabilization = stabilization;
    state.syntheticInterval = static_cast<int64_t>(std::llround(1e9 / rate));
    {
        std::lock_guard<std::mutex> guard(state.setupLock);
        state.setup.width = format.width;
        state.setup.height = format.height;
        state.setup.pixel = format.pixel;
        state.setup.space = space;
        state.setup.front = front;
        state.setup.minZoom = 1;
        state.setup.maxZoom = format.maxZoom;
        state.setup.interval = state.syntheticInterval;
    }
    BxCameraConfig config = restingConfig();
    double* values = config.values;
    values[kBxCameraCapabilityFormat] = index;
    values[kBxCameraCapabilityColorSpace] = space;
    values[kBxCameraCapabilityStabilization] = stabilization;
    values[kBxCameraCapabilityMinRate] = rate;
    values[kBxCameraCapabilityMaxRate] = rate;
    values[kBxCameraCapabilityMinZoom] = 1;
    values[kBxCameraCapabilityMaxZoom] = format.maxZoom;
    values[kBxCameraCapabilityDisplayMultiplier] = front ? 1 : 0.5;
    values[kBxCameraCapabilityMinISO] = 25;
    values[kBxCameraCapabilityMaxISO] = 3200;
    values[kBxCameraCapabilityMinExposure] = 125000;
    values[kBxCameraCapabilityMaxExposure] = 333333333;
    values[kBxCameraCapabilityMinBias] = -8;
    values[kBxCameraCapabilityMaxBias] = 8;
    values[kBxCameraCapabilityMaxGain] = 4;
    values[kBxCameraCapabilityMinFocusDistance] = front ? 200 : 150;
    values[kBxCameraCapabilityFocusModes] = 7;
    values[kBxCameraCapabilityExposureModes] = 7;
    values[kBxCameraCapabilityWhiteBalanceModes] = 31;
    int32_t features = kBxCameraFeatureFocusPoint | kBxCameraFeatureExposurePoint | kBxCameraFeatureLensPosition |
        kBxCameraFeatureCustomGains | kBxCameraFeatureZoom | kBxCameraFeatureBias | kBxCameraFeatureMaxExposure;
    if (!front) {
        features |= kBxCameraFeatureFocusRange | kBxCameraFeatureTorch;
    }
    values[kBxCameraCapabilityFeatures] = features;
    values[kBxCameraCapabilityStabilizations] = format.stabilizations;
    values[kBxCameraCapabilityFieldOfView] = format.fieldOfView;
    values[kBxCameraCapabilityAperture] = front ? 2.2 : 1.78;
    values[kBxCameraCapabilityColorSpaces] = format.spaces;
    config.lenses = syntheticLenses(front);
    publishConfig(state, config);
}

static void
startSynthetic(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    bool front = syntheticFront(state);
    std::string identifier = front ? kBxSyntheticFront : kBxSyntheticBack;
    bool changed = !state.synthetic.load(std::memory_order_acquire) || state.mirrored.load(std::memory_order_acquire) != front;
    state.synthetic.store(true, std::memory_order_release);
    state.mirrored.store(front, std::memory_order_release);
    state.activePosition = front ? kBxCameraPositionFront : kBxCameraPositionBack;
    if (changed) {
        noteRotationSource(owner, nil, true);
    }
    configureSynthetic(state);
    setDeviceId(state, identifier);
    if (state.timer && state.timerInterval == state.syntheticInterval) {
        return;
    }
    if (state.timer) {
        state.timerInterval = state.syntheticInterval;
        dispatch_source_set_timer(state.timer, dispatch_time(DISPATCH_TIME_NOW, state.timerInterval), state.timerInterval, 1000000);
        return;
    }
    std::weak_ptr<BxCameraState> weak = owner;
    dispatch_sync(state.outputQueue, ^{
        std::shared_ptr<BxCameraState> current = weak.lock();
        if (current) {
            renderSynthetic(*current);
        }
    });
    if (!state.pool && !state.paused.load(std::memory_order_acquire)) {
        fail(state, kBxCameraErrorConfiguration, @"The synthetic camera could not allocate frames");
        return;
    }
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, state.outputQueue);
    state.timerInterval = state.syntheticInterval;
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, state.timerInterval), state.timerInterval, 1000000);
    dispatch_source_set_event_handler(timer, ^{
        std::shared_ptr<BxCameraState> current = weak.lock();
        if (current) {
            renderSynthetic(*current);
        }
    });
    state.timer = timer;
    dispatch_resume(timer);
    if (!state.paused.load(std::memory_order_acquire)) {
        setStatus(state, kBxCameraStatusRunning);
    }
}

static void
settleSynthetic(const std::shared_ptr<BxCameraState>& owner, int32_t status) {
    BxCameraState& state = *owner;
    uint64_t generation = ++state.generation;
    setStatus(state, status);
    stopSynthetic(state);
    std::weak_ptr<BxCameraState> weak = owner;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kBxSyntheticSettle), state.sessionQueue, ^{
        std::shared_ptr<BxCameraState> current = weak.lock();
        if (!current || current->closing.load(std::memory_order_acquire) || current->generation != generation) {
            return;
        }
        reconcile(current);
    });
}

static void
reconfigureSynthetic(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    int32_t format = state.syntheticFormat;
    int32_t space = state.syntheticSpace;
    int32_t stabilization = state.syntheticStabilization;
    bool front = state.syntheticFront;
    configureSynthetic(state);
    bool disruptive = format != state.syntheticFormat || space != state.syntheticSpace ||
        stabilization != state.syntheticStabilization || front != state.syntheticFront;
    if (!state.timer || !state.wantsRunning) {
        return;
    }
    if (disruptive && !state.paused.load(std::memory_order_acquire)) {
        settleSynthetic(owner, kBxCameraStatusReconfiguring);
        return;
    }
    startSynthetic(owner);
}

static OSType
chooseOutputPixel(OSType native, AVCaptureVideoDataOutput* output) {
    NSArray<NSNumber*>* available = output.availableVideoCVPixelFormatTypes;
    auto offers = [available](OSType pixel) {
        return [available containsObject:@(pixel)];
    };
    int32_t kind = pixelKind(native);
    if (kind >= kBxCameraPixel420Video && kind <= kBxCameraPixel422TenBitFull && offers(native)) {
        return native;
    }
    if (kind == kBxCameraPixel422TenBitVideo || kind == kBxCameraPixel422TenBitFull || kind == kBxCameraPixel420TenBitFull ||
            kind == kBxCameraPixel420TenBitVideo) {
        if (offers(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)) {
            return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
        }
        if (offers(kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)) {
            return kCVPixelFormatType_420YpCbCr10BiPlanarFullRange;
        }
    }
    if (offers(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)) {
        return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
    }
    return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
}

static AVCaptureDeviceFormat*
chooseDeviceFormat(BxCameraState& state, AVCaptureDevice* device, int32_t& chosen) {
    NSArray<AVCaptureDeviceFormat*>* formats = device.formats;
    std::string identifier = device.uniqueID.UTF8String ?: "";
    chosen = -1;
    if (state.requestedFormat >= 0 && state.requestedFormatDevice == identifier && static_cast<NSUInteger>(state.requestedFormat) < formats.count) {
        chosen = state.requestedFormat;
        return formats[static_cast<NSUInteger>(chosen)];
    }
    int32_t space = state.requestedSpace;
#if TARGET_OS_IPHONE
    bool wantsDepth = bxCameraPhotoWantsDepth(state) || bxCameraDepthIsEnabled(state);
#endif
    double best = HUGE_VAL;
    for (NSUInteger index = 0; index < formats.count; ++index) {
        AVCaptureDeviceFormat* format = formats[index];
        if (![format.mediaType isEqualToString:AVMediaTypeVideo]) {
            continue;
        }
        CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription);
        OSType pixel = CMFormatDescriptionGetMediaSubType(format.formatDescription);
        double area = static_cast<double>(dimensions.width) * dimensions.height;
        if (area <= 0) {
            continue;
        }
        double low = 0;
        double high = 0;
        rateBounds(format, low, high);
        uint32_t spaces = spacesOf(format);
        int32_t kind = pixelKind(pixel);
        double score = std::fabs(std::log2(area / (1920.0 * 1080.0))) * 100;
        if (high < 29.5) {
            score += 200;
        }
        if (space >= 0 && !(spaces & (1u << space))) {
            score += 1000;
        }
        bool needsTenBit = space == kBxCameraColorHLG || space == kBxCameraColorAppleLog;
        if (isTenBit(pixel) && !needsTenBit) {
            score += 20;
        }
        if (kind == kBxCameraPixel420Video || kind == kBxCameraPixel420TenBitVideo) {
            score += 5;
        }
        if (kind == kBxCameraPixelOther || kind == kBxCameraPixel422 || kind == kBxCameraPixelBGRA) {
            score += 10;
        }
#if TARGET_OS_IPHONE
        if (format.videoBinned) {
            score += 3;
        }
        if (wantsDepth && format.supportedDepthDataFormats.count == 0) {
            score += 500;
        }
#endif
        if (score < best) {
            best = score;
            chosen = static_cast<int32_t>(index);
        }
    }
    return chosen >= 0 ? formats[static_cast<NSUInteger>(chosen)] : device.activeFormat;
}

static int32_t
applyColorSpace(BxCameraState& state, AVCaptureDevice* device) {
    uint32_t spaces = spacesOf(device.activeFormat);
    int32_t space = state.requestedSpace;
    if (space < 0 || !(spaces & (1u << space))) {
#if TARGET_OS_IPHONE
        space = (spaces & (1u << kBxCameraColorDisplayP3)) ? kBxCameraColorDisplayP3 : kBxCameraColorSRGB;
#else
        space = static_cast<int32_t>(device.activeColorSpace);
#endif
    }
    if ((spaces & (1u << space)) && static_cast<int32_t>(device.activeColorSpace) != space) {
        device.activeColorSpace = static_cast<AVCaptureColorSpace>(space);
    }
    return static_cast<int32_t>(device.activeColorSpace);
}

static void
applyFrameRate(BxCameraState& state, AVCaptureDevice* device) {
    if (state.rateNumerator <= 0 || state.rateDenominator <= 0) {
        device.activeVideoMinFrameDuration = kCMTimeInvalid;
        device.activeVideoMaxFrameDuration = kCMTimeInvalid;
        return;
    }
    double wanted = static_cast<double>(state.rateNumerator) / state.rateDenominator;
    double rate = wanted;
    double nearest = HUGE_VAL;
    for (AVFrameRateRange* range in device.activeFormat.videoSupportedFrameRateRanges) {
        double clamped = clampValue(wanted, range.minFrameRate, range.maxFrameRate);
        if (std::fabs(clamped - wanted) < nearest) {
            nearest = std::fabs(clamped - wanted);
            rate = clamped;
        }
    }
    if (!(rate > 0)) {
        return;
    }
    CMTime duration = std::fabs(rate - wanted) < 1e-6 && state.rateNumerator <= INT32_MAX
        ? CMTimeMake(state.rateDenominator, static_cast<int32_t>(state.rateNumerator))
        : CMTimeMakeWithSeconds(1.0 / rate, 1000000);
    device.activeVideoMinFrameDuration = duration;
    device.activeVideoMaxFrameDuration = duration;
}

static void
attempt(void (^work)(void)) {
    @try {
        work();
    } @catch (NSException* exception) {
        (void)exception;
    }
}

static void
applyZoom(AVCaptureDevice* device, const BxCameraControls& controls) {
#if TARGET_OS_IPHONE
    {
        double lowest = device.minAvailableVideoZoomFactor;
        double highest = std::min(static_cast<double>(device.maxAvailableVideoZoomFactor), static_cast<double>(device.activeFormat.videoMaxZoomFactor));
        double factor = clampValue(controls.zoom, lowest, std::max(lowest, highest));
        if (controls.zoomRate > 0) {
            [device rampToVideoZoomFactor:factor withRate:static_cast<float>(controls.zoomRate)];
        } else {
            if (device.rampingVideoZoom) {
                [device cancelVideoZoomRamp];
            }
            device.videoZoomFactor = factor;
        }
    }
#else
    (void)device;
    (void)controls;
#endif
}

static void
applyFocus(AVCaptureDevice* device, const BxCameraControls& controls) {
    {
        if (controls.focusPointed && device.focusPointOfInterestSupported) {
            device.focusPointOfInterest = CGPointMake(clampValue(controls.focusX, 0, 1), clampValue(controls.focusY, 0, 1));
        }
#if TARGET_OS_IPHONE
        if (device.autoFocusRangeRestrictionSupported) {
            device.autoFocusRangeRestriction = controls.focusRange == kBxCameraFocusRangeNear ? AVCaptureAutoFocusRangeRestrictionNear
                : controls.focusRange == kBxCameraFocusRangeFar ? AVCaptureAutoFocusRangeRestrictionFar
                : AVCaptureAutoFocusRangeRestrictionNone;
        }
#endif
        if (controls.focusMode == kBxCameraFocusContinuous && [device isFocusModeSupported:AVCaptureFocusModeContinuousAutoFocus]) {
            device.focusMode = AVCaptureFocusModeContinuousAutoFocus;
        } else if (controls.focusMode == kBxCameraFocusOnce && [device isFocusModeSupported:AVCaptureFocusModeAutoFocus]) {
            device.focusMode = AVCaptureFocusModeAutoFocus;
        } else if (controls.focusMode == kBxCameraFocusLocked && [device isFocusModeSupported:AVCaptureFocusModeLocked]) {
#if TARGET_OS_IPHONE
            if (controls.lens >= 0 && device.lockingFocusWithCustomLensPositionSupported) {
                [device setFocusModeLockedWithLensPosition:static_cast<float>(clampValue(controls.lens, 0, 1)) completionHandler:nil];
            } else {
                device.focusMode = AVCaptureFocusModeLocked;
            }
#else
            device.focusMode = AVCaptureFocusModeLocked;
#endif
        }
    }
}

static void
applyExposure(AVCaptureDevice* device, const BxCameraControls& controls) {
    {
        if (controls.exposurePointed && device.exposurePointOfInterestSupported) {
            device.exposurePointOfInterest = CGPointMake(clampValue(controls.exposureX, 0, 1), clampValue(controls.exposureY, 0, 1));
        }
#if TARGET_OS_IPHONE
        AVCaptureDeviceFormat* format = device.activeFormat;
        if (controls.longest > 0) {
            double lowest = secondsOf(format.minExposureDuration);
            double highest = secondsOf(format.maxExposureDuration);
            double seconds = clampValue(controls.longest / 1e9, lowest, std::max(lowest, highest));
            device.activeMaxExposureDuration = CMTimeMakeWithSeconds(seconds, 1000000000);
        } else {
            device.activeMaxExposureDuration = kCMTimeInvalid;
        }
        if (controls.exposureMode == kBxCameraExposureCustom && [device isExposureModeSupported:AVCaptureExposureModeCustom]) {
            CMTime duration = AVCaptureExposureDurationCurrent;
            if (controls.duration > 0) {
                double lowest = secondsOf(format.minExposureDuration);
                double highest = secondsOf(format.maxExposureDuration);
                duration = CMTimeMakeWithSeconds(clampValue(controls.duration / 1e9, lowest, std::max(lowest, highest)), 1000000000);
            }
            float iso = controls.iso > 0 ? static_cast<float>(clampValue(controls.iso, format.minISO, format.maxISO)) : AVCaptureISOCurrent;
            [device setExposureModeCustomWithDuration:duration ISO:iso completionHandler:nil];
        } else
#endif
        if (controls.exposureMode == kBxCameraExposureLocked && [device isExposureModeSupported:AVCaptureExposureModeLocked]) {
            device.exposureMode = AVCaptureExposureModeLocked;
        } else if ([device isExposureModeSupported:AVCaptureExposureModeContinuousAutoExposure]) {
            device.exposureMode = AVCaptureExposureModeContinuousAutoExposure;
        }
#if TARGET_OS_IPHONE
        float bias = static_cast<float>(clampValue(controls.bias, device.minExposureTargetBias, device.maxExposureTargetBias));
        [device setExposureTargetBias:bias completionHandler:nil];
#endif
    }
}

static void
applyWhiteBalance(AVCaptureDevice* device, const BxCameraControls& controls) {
    {
        int32_t mode = controls.whiteBalanceMode;
#if TARGET_OS_IPHONE
        if ((mode == kBxCameraWhiteBalanceTemperature || mode == kBxCameraWhiteBalanceGains || mode == kBxCameraWhiteBalanceGrayWorld) &&
                device.lockingWhiteBalanceWithCustomDeviceGainsSupported) {
            AVCaptureWhiteBalanceGains gains = {static_cast<float>(controls.red), static_cast<float>(controls.green), static_cast<float>(controls.blue)};
            if (mode == kBxCameraWhiteBalanceTemperature) {
                AVCaptureWhiteBalanceTemperatureAndTintValues balance = {
                    static_cast<float>(clampValue(controls.temperature, 1000, 20000)),
                    static_cast<float>(clampValue(controls.tint, -150, 150)),
                };
                gains = [device deviceWhiteBalanceGainsForTemperatureAndTintValues:balance];
            } else if (mode == kBxCameraWhiteBalanceGrayWorld) {
                gains = device.grayWorldDeviceWhiteBalanceGains;
            }
            float ceiling = device.maxWhiteBalanceGain;
            gains.redGain = static_cast<float>(clampValue(gains.redGain, 1, ceiling));
            gains.greenGain = static_cast<float>(clampValue(gains.greenGain, 1, ceiling));
            gains.blueGain = static_cast<float>(clampValue(gains.blueGain, 1, ceiling));
            [device setWhiteBalanceModeLockedWithDeviceWhiteBalanceGains:gains completionHandler:nil];
        } else
#endif
        if (mode != kBxCameraWhiteBalanceContinuous && [device isWhiteBalanceModeSupported:AVCaptureWhiteBalanceModeLocked]) {
            device.whiteBalanceMode = AVCaptureWhiteBalanceModeLocked;
        } else if ([device isWhiteBalanceModeSupported:AVCaptureWhiteBalanceModeContinuousAutoWhiteBalance]) {
            device.whiteBalanceMode = AVCaptureWhiteBalanceModeContinuousAutoWhiteBalance;
        }
    }
}

static void
applyTorch(AVCaptureDevice* device, const BxCameraControls& controls) {
    if (device.hasTorch) {
        if (controls.torch <= 0) {
            if ([device isTorchModeSupported:AVCaptureTorchModeOff]) {
                device.torchMode = AVCaptureTorchModeOff;
            }
        } else if (device.torchAvailable && [device isTorchModeSupported:AVCaptureTorchModeOn]) {
            NSError* error = nil;
            [device setTorchModeOnWithLevel:static_cast<float>(clampValue(controls.torch, 0.01, 1)) error:&error];
        }
    }
}

static void
applyDeviceControls(AVCaptureDevice* device, BxCameraControls controls, uint32_t dirty) {
    if (dirty & kBxControlZoom) {
        attempt(^{
            applyZoom(device, controls);
        });
    }
    if (dirty & kBxControlFocus) {
        attempt(^{
            applyFocus(device, controls);
        });
    }
    if (dirty & kBxControlExposure) {
        attempt(^{
            applyExposure(device, controls);
        });
    }
    if (dirty & kBxControlWhiteBalance) {
        attempt(^{
            applyWhiteBalance(device, controls);
        });
    }
    if (dirty & kBxControlTorch) {
        attempt(^{
            applyTorch(device, controls);
        });
    }
}

static void
lockAndApply(AVCaptureDevice* device, const BxCameraControls& controls, uint32_t dirty) {
    NSError* error = nil;
    if (![device lockForConfiguration:&error]) {
        return;
    }
    applyDeviceControls(device, controls, dirty);
    [device unlockForConfiguration];
}

static void
applyControls(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    BxCameraControls controls;
    uint32_t dirty = 0;
    {
        std::lock_guard<std::mutex> guard(state.controlLock);
        controls = state.controls;
        dirty = state.dirty;
        state.dirty = 0;
        state.applyQueued = false;
    }
    if (!dirty || state.synthetic.load(std::memory_order_acquire) || !state.device) {
        return;
    }
    lockAndApply(state.device, controls, dirty);
}

static void
snapshotDevice(BxCameraState& state, AVCaptureDevice* device, int32_t index, AVCaptureConnection* connection) {
    BxCameraConfig config = restingConfig();
    double* values = config.values;
    AVCaptureDeviceFormat* format = device.activeFormat;
    values[kBxCameraCapabilityFormat] = index;
    values[kBxCameraCapabilityColorSpace] = static_cast<int32_t>(device.activeColorSpace);
    double slowest = secondsOf(device.activeVideoMaxFrameDuration);
    double fastest = secondsOf(device.activeVideoMinFrameDuration);
    values[kBxCameraCapabilityMinRate] = slowest > 0 ? 1 / slowest : 0;
    values[kBxCameraCapabilityMaxRate] = fastest > 0 ? 1 / fastest : 0;
    values[kBxCameraCapabilityMinFocusDistance] = minimumFocusDistance(device);
    values[kBxCameraCapabilityColorSpaces] = spacesOf(format);
    values[kBxCameraCapabilityStabilizations] = stabilizationsOf(format);
    int32_t focus = 0;
    if ([device isFocusModeSupported:AVCaptureFocusModeContinuousAutoFocus]) {
        focus |= 1 << kBxCameraFocusContinuous;
    }
    if ([device isFocusModeSupported:AVCaptureFocusModeAutoFocus]) {
        focus |= 1 << kBxCameraFocusOnce;
    }
    if ([device isFocusModeSupported:AVCaptureFocusModeLocked]) {
        focus |= 1 << kBxCameraFocusLocked;
    }
    int32_t exposure = 0;
    if ([device isExposureModeSupported:AVCaptureExposureModeContinuousAutoExposure]) {
        exposure |= 1 << kBxCameraExposureContinuous;
    }
    if ([device isExposureModeSupported:AVCaptureExposureModeLocked]) {
        exposure |= 1 << kBxCameraExposureLocked;
    }
    int32_t balance = 0;
    if ([device isWhiteBalanceModeSupported:AVCaptureWhiteBalanceModeContinuousAutoWhiteBalance]) {
        balance |= 1 << kBxCameraWhiteBalanceContinuous;
    }
    if ([device isWhiteBalanceModeSupported:AVCaptureWhiteBalanceModeLocked]) {
        balance |= 1 << kBxCameraWhiteBalanceLocked;
    }
    int32_t features = 0;
    if (device.focusPointOfInterestSupported) {
        features |= kBxCameraFeatureFocusPoint;
    }
    if (device.exposurePointOfInterestSupported) {
        features |= kBxCameraFeatureExposurePoint;
    }
    if (device.hasTorch) {
        features |= kBxCameraFeatureTorch;
    }
    if (@available(macOS 14.0, iOS 18.0, *)) {
        values[kBxCameraCapabilityDisplayMultiplier] = device.displayVideoZoomFactorMultiplier;
    }
#if TARGET_OS_IPHONE
    values[kBxCameraCapabilityStabilization] = connection ? static_cast<int32_t>(connection.preferredVideoStabilizationMode) : 0;
    values[kBxCameraCapabilityMinZoom] = device.minAvailableVideoZoomFactor;
    values[kBxCameraCapabilityMaxZoom] = std::min(static_cast<double>(device.maxAvailableVideoZoomFactor), static_cast<double>(format.videoMaxZoomFactor));
    values[kBxCameraCapabilityMinISO] = format.minISO;
    values[kBxCameraCapabilityMaxISO] = format.maxISO;
    values[kBxCameraCapabilityMinExposure] = secondsOf(format.minExposureDuration) * 1e9;
    values[kBxCameraCapabilityMaxExposure] = secondsOf(format.maxExposureDuration) * 1e9;
    values[kBxCameraCapabilityMinBias] = device.minExposureTargetBias;
    values[kBxCameraCapabilityMaxBias] = device.maxExposureTargetBias;
    values[kBxCameraCapabilityMaxGain] = device.maxWhiteBalanceGain;
    values[kBxCameraCapabilityFieldOfView] = format.videoFieldOfView;
    values[kBxCameraCapabilityAperture] = device.lensAperture;
    if ([device isExposureModeSupported:AVCaptureExposureModeCustom]) {
        exposure |= 1 << kBxCameraExposureCustom;
    }
    if (device.lockingWhiteBalanceWithCustomDeviceGainsSupported) {
        balance |= (1 << kBxCameraWhiteBalanceTemperature) | (1 << kBxCameraWhiteBalanceGains) | (1 << kBxCameraWhiteBalanceGrayWorld);
        features |= kBxCameraFeatureCustomGains;
    }
    if (device.autoFocusRangeRestrictionSupported) {
        features |= kBxCameraFeatureFocusRange;
    }
    if (device.lockingFocusWithCustomLensPositionSupported) {
        features |= kBxCameraFeatureLensPosition;
    }
    if (values[kBxCameraCapabilityMaxZoom] > values[kBxCameraCapabilityMinZoom]) {
        features |= kBxCameraFeatureZoom;
    }
    features |= kBxCameraFeatureBias | kBxCameraFeatureMaxExposure;
#else
    (void)connection;
#endif
    values[kBxCameraCapabilityFocusModes] = focus;
    values[kBxCameraCapabilityExposureModes] = exposure;
    values[kBxCameraCapabilityWhiteBalanceModes] = balance;
    values[kBxCameraCapabilityFeatures] = features;
    config.lenses = lensesOf(device);
    publishConfig(state, config);
}

static void
reapplyZoom(BxCameraState& state) {
    BxCameraControls controls = currentControls(state);
    controls.zoomRate = 0;
    lockAndApply(state.device, controls, kBxControlZoom);
}

void
bxCameraRefreshZoom(BxCameraState& state) {
    if (!state.device || !state.output || bxCameraIsSynthetic(state)) {
        return;
    }
    int32_t index = -1;
    chooseDeviceFormat(state, state.device, index);
    snapshotDevice(state, state.device, index, [state.output connectionWithMediaType:AVMediaTypeVideo]);
    reapplyZoom(state);
}

static int32_t
interruptionCode(NSNotification* note) {
#if TARGET_OS_IPHONE
    NSNumber* reason = note.userInfo[AVCaptureSessionInterruptionReasonKey];
    switch (reason.integerValue) {
        case AVCaptureSessionInterruptionReasonVideoDeviceInUseByAnotherClient:
            return kBxCameraInterruptionInUse;
        case AVCaptureSessionInterruptionReasonVideoDeviceNotAvailableInBackground:
            return kBxCameraInterruptionBackground;
        case AVCaptureSessionInterruptionReasonVideoDeviceNotAvailableWithMultipleForegroundApps:
            return kBxCameraInterruptionMultitasking;
        case AVCaptureSessionInterruptionReasonVideoDeviceNotAvailableDueToSystemPressure:
            return kBxCameraInterruptionSystemPressure;
        default:
            return kBxCameraInterruptionOther;
    }
#else
    (void)note;
    return kBxCameraInterruptionOther;
#endif
}

static void
observeSession(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    std::weak_ptr<BxCameraState> weak = owner;
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    AVCaptureSession* session = state.session;
    dispatch_queue_t queue = state.sessionQueue;
    NSMutableArray* observers = [NSMutableArray array];
    void (^observe)(NSNotificationName, void (^)(const std::shared_ptr<BxCameraState>&, NSNotification*)) =
        ^(NSNotificationName name, void (^handle)(const std::shared_ptr<BxCameraState>&, NSNotification*)) {
            id token = [center addObserverForName:name
                                           object:session
                                            queue:nil
                                       usingBlock:^(NSNotification* note) {
                                           dispatch_async(queue, ^{
                                               std::shared_ptr<BxCameraState> current = weak.lock();
                                               if (current && !current->closing.load(std::memory_order_acquire) &&
                                                       current->session == session) {
                                                   handle(current, note);
                                               }
                                           });
                                       }];
            [observers addObject:token];
        };
    observe(AVCaptureSessionDidStartRunningNotification, ^(const std::shared_ptr<BxCameraState>& current, NSNotification* note) {
        (void)note;
        int32_t status = current->status.load();
        if (current->session.running && status != kBxCameraStatusInterrupted && status != kBxCameraStatusReconfiguring) {
            setStatus(*current, kBxCameraStatusRunning);
        }
    });
    observe(AVCaptureSessionDidStopRunningNotification, ^(const std::shared_ptr<BxCameraState>& current, NSNotification* note) {
        (void)note;
        int32_t status = current->status.load();
        if (!current->wantsRunning && status != kBxCameraStatusFailed) {
            setStatus(*current, kBxCameraStatusStopped);
        }
    });
    observe(AVCaptureSessionWasInterruptedNotification, ^(const std::shared_ptr<BxCameraState>& current, NSNotification* note) {
        BxCameraEvent event;
        event.kind = kBxCameraEventInterrupted;
        event.code = interruptionCode(note);
        postEvent(*current, event);
        setStatus(*current, kBxCameraStatusInterrupted);
    });
    observe(AVCaptureSessionInterruptionEndedNotification, ^(const std::shared_ptr<BxCameraState>& current, NSNotification* note) {
        (void)note;
        int32_t status = current->session.running ? kBxCameraStatusRunning : kBxCameraStatusStarting;
        BxCameraEvent event;
        event.kind = kBxCameraEventResumed;
        postEvent(*current, event);
        setStatus(*current, status);
        if (!current->session.running && current->wantsRunning) {
            reconcile(current);
        }
    });
    observe(AVCaptureSessionRuntimeErrorNotification, ^(const std::shared_ptr<BxCameraState>& current, NSNotification* note) {
        NSError* error = note.userInfo[AVCaptureSessionErrorKey];
        if (current->wantsRunning && current->session) {
#if TARGET_OS_IPHONE
            if (error.code == AVErrorMediaServicesWereReset) {
                setStatus(*current, kBxCameraStatusStarting);
                teardownCapture(*current);
                reconcile(current);
                return;
            }
#endif
            [current->session startRunning];
            if (current->session.running) {
                setStatus(*current, kBxCameraStatusRunning);
                return;
            }
        }
        fail(*current, kBxCameraErrorRuntime, error.localizedDescription ?: @"The camera stopped unexpectedly");
    });
    state.observers = observers;
}

static void
keepFormat(BxCameraState& state) {
    AVCaptureDevice* device = state.device;
    AVCaptureDeviceFormat* format = state.chosenFormat;
    if (!device || !format || device.activeFormat == format) {
        return;
    }
    NSError* error = nil;
    if ([device lockForConfiguration:&error]) {
        @try {
            device.activeFormat = format;
            applyColorSpace(state, device);
            applyFrameRate(state, device);
        } @catch (NSException* exception) {
            (void)exception;
        }
        [device unlockForConfiguration];
    }
}

static bool
configureCapture(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    AVCaptureDevice* device = findDevice(state.requestedId, state.requestedPosition);
    if (!device) {
        fail(state, kBxCameraErrorNoDevice, @"No camera is available");
        return false;
    }
    if (!state.session) {
        state.session = [AVCaptureSession new];
#if TARGET_OS_IPHONE
        state.session.automaticallyConfiguresCaptureDeviceForWideColor = NO;
        state.session.automaticallyConfiguresApplicationAudioSession = NO;
#endif
        observeSession(owner);
    }
    AVCaptureSession* session = state.session;
    bool switched = state.device != device;
    if (session.running) {
        setStatus(state, kBxCameraStatusReconfiguring);
    }
    [session beginConfiguration];
#if TARGET_OS_IPHONE
    if (![session.sessionPreset isEqualToString:AVCaptureSessionPresetInputPriority] &&
            [session canSetSessionPreset:AVCaptureSessionPresetInputPriority]) {
        session.sessionPreset = AVCaptureSessionPresetInputPriority;
    }
#endif
    if (state.input && switched) {
        [session removeInput:state.input];
        state.input = nil;
    }
    if (!state.input) {
        NSError* error = nil;
        AVCaptureDeviceInput* input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
        if (!input || ![session canAddInput:input]) {
            [session commitConfiguration];
            fail(state, kBxCameraErrorConfiguration, error.localizedDescription ?: @"The camera could not be opened");
            return false;
        }
        [session addInput:input];
        state.input = input;
        state.device = device;
    }
    if (!state.output) {
        AVCaptureVideoDataOutput* output = [AVCaptureVideoDataOutput new];
        output.alwaysDiscardsLateVideoFrames = YES;
        if (![session canAddOutput:output]) {
            [session commitConfiguration];
            fail(state, kBxCameraErrorConfiguration, @"The camera output could not be added");
            return false;
        }
        [session addOutput:output];
        BxCameraOutput* delegate = [BxCameraOutput new];
        delegate->state = owner;
        [output setSampleBufferDelegate:delegate queue:state.outputQueue];
        state.output = output;
        state.delegate = delegate;
    }
    int32_t index = -1;
    AVCaptureDeviceFormat* format = chooseDeviceFormat(state, device, index);
    NSError* error = nil;
    if ([device lockForConfiguration:&error]) {
        @try {
            if (format && device.activeFormat != format) {
                device.activeFormat = format;
            }
            applyColorSpace(state, device);
            applyFrameRate(state, device);
            applyDeviceControls(device, currentControls(state), kBxControlAll);
        } @catch (NSException* exception) {
            (void)exception;
        }
        [device unlockForConfiguration];
    }
    state.chosenFormat = device.activeFormat;
    OSType native = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription);
    state.output.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey: @(chooseOutputPixel(native, state.output))};
    AVCaptureConnection* connection = [state.output connectionWithMediaType:AVMediaTypeVideo];
    if (connection.isVideoMirroringSupported) {
        connection.automaticallyAdjustsVideoMirroring = NO;
        connection.videoMirrored = NO;
    }
#if TARGET_OS_IPHONE
    if (connection.isVideoStabilizationSupported) {
        int32_t mode = state.requestedStabilization;
        bool supported = mode == kBxCameraStabilizationAuto || mode == kBxCameraStabilizationOff ||
            [device.activeFormat isVideoStabilizationModeSupported:static_cast<AVCaptureVideoStabilizationMode>(mode)];
        connection.preferredVideoStabilizationMode =
            static_cast<AVCaptureVideoStabilizationMode>(supported ? mode : kBxCameraStabilizationOff);
    }
#endif
    bxCameraPhotoConfigure(owner, session, device);
    bxCameraDepthConfigure(owner, session, device);
    bxCameraRecorderConfigure(*state.recorder, session, state.output, device, state.requestedStabilization);
    bxCameraMetadataConfigure(owner, session);
    [session commitConfiguration];
    keepFormat(state);
    reapplyZoom(state);
    state.delegate.device = device;
    bool mirrored = mirrorsPreview(device);
    state.mirrored.store(mirrored, std::memory_order_release);
    state.activePosition = positionOf(device);
    if (state.synthetic.exchange(false, std::memory_order_acq_rel) || switched) {
        noteRotationSource(owner, device, false);
        watchPressure(owner, device);
    }
    snapshotDevice(state, device, index, connection);
    setDeviceId(state, std::string(device.uniqueID.UTF8String ?: ""));
    bxCameraControlConfigure(owner, session, device);
    return true;
}

static void
startCapture(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    if (lacksUsageDescription()) {
        fail(state, kBxCameraErrorAccessRestricted, @"The app has no camera usage description");
        return;
    }
    switch (brixCameraGetAccess()) {
        case kBxCameraAccessNotDetermined: {
            setStatus(state, kBxCameraStatusStarting);
            std::weak_ptr<BxCameraState> weak = owner;
            dispatch_queue_t queue = state.sessionQueue;
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                                     completionHandler:^(BOOL granted) {
                                         dispatch_async(queue, ^{
                                             std::shared_ptr<BxCameraState> current = weak.lock();
                                             if (!current || current->closing.load(std::memory_order_acquire) || !current->wantsRunning) {
                                                 return;
                                             }
                                             if (granted) {
                                                 reconcile(current);
                                             } else {
                                                 fail(*current, kBxCameraErrorAccessDenied, @"Camera access was denied");
                                             }
                                         });
                                     }];
            return;
        }
        case kBxCameraAccessDenied:
            fail(state, kBxCameraErrorAccessDenied, @"Camera access is denied");
            return;
        case kBxCameraAccessRestricted:
            fail(state, kBxCameraErrorAccessRestricted, @"Camera access is restricted");
            return;
        default:
            break;
    }
    if (!state.session || !state.session.running) {
        setStatus(state, kBxCameraStatusStarting);
    }
    if (!configureCapture(owner)) {
        return;
    }
    if (!state.session.running) {
        [state.session startRunning];
        keepFormat(state);
    }
    if (state.session.running) {
        setStatus(state, kBxCameraStatusRunning);
    }
}

static void
reconcile(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    if (state.closing.load(std::memory_order_acquire)) {
        return;
    }
    if (!state.wantsRunning) {
        state.generation += 1;
        stopSynthetic(state);
        stopCapture(state);
        int32_t status = state.status.load(std::memory_order_acquire);
        if (status != kBxCameraStatusIdle && status != kBxCameraStatusFailed) {
            setStatus(state, kBxCameraStatusStopped);
        }
        return;
    }
    if (wantsSynthetic(state)) {
        if (state.session) {
            teardownCapture(state);
            watchPressure(owner, nil);
        }
        startSynthetic(owner);
    } else {
        stopSynthetic(state);
        startCapture(owner);
    }
}

static void
enqueue(void* pointer, void (^work)(const std::shared_ptr<BxCameraState>&)) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxCameraState> owner = handle->state;
    dispatch_async(owner->sessionQueue, ^{
        if (!owner->closing.load(std::memory_order_acquire)) {
            work(owner);
        }
    });
}

static void
reconfigure(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    if (state.synthetic.load(std::memory_order_acquire) && wantsSynthetic(state)) {
        reconfigureSynthetic(owner);
        return;
    }
    if (state.wantsRunning) {
        reconcile(owner);
    }
}

bool
bxCameraReselectFormat(const std::shared_ptr<BxCameraState>& owner) {
#if TARGET_OS_IPHONE
    BxCameraState& state = *owner;
    if (!state.wantsRunning || !state.device || bxCameraIsSynthetic(state)) {
        return false;
    }
    int32_t index = -1;
    if ([chooseDeviceFormat(state, state.device, index) isEqual:state.device.activeFormat]) {
        return false;
    }
    reconfigure(owner);
    return true;
#else
    (void)owner;
    return false;
#endif
}

template <typename Same>
static bool
controlsMatch(void* pointer, Same same) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return true;
    }
    std::lock_guard<std::mutex> guard(handle->state->controlLock);
    return same(handle->state->controls);
}

template <typename Edit>
static void
requestControls(void* pointer, uint32_t bits, Edit edit) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxCameraState> owner = handle->state;
    bool schedule = false;
    {
        std::lock_guard<std::mutex> guard(owner->controlLock);
        edit(owner->controls);
        owner->dirty |= bits;
        schedule = !owner->applyQueued;
        owner->applyQueued = true;
    }
    if (schedule) {
        dispatch_async(owner->sessionQueue, ^{
            if (!owner->closing.load(std::memory_order_acquire)) {
                applyControls(owner);
            }
        });
    }
}

static void
noteThermal(BxCameraState& state) {
    int32_t level = kBxCameraPressureNominal;
    switch (NSProcessInfo.processInfo.thermalState) {
        case NSProcessInfoThermalStateFair:
            level = kBxCameraPressureFair;
            break;
        case NSProcessInfoThermalStateSerious:
            level = kBxCameraPressureSerious;
            break;
        case NSProcessInfoThermalStateCritical:
            level = kBxCameraPressureCritical;
            break;
        default:
            break;
    }
    if (state.thermal.exchange(level, std::memory_order_acq_rel) != level) {
        postKind(state, kBxCameraEventPressure, 0);
    }
}

static void
simulatePressure(BxCameraState& state, int32_t level, int32_t factors) {
    state.systemLevel.store(level, std::memory_order_release);
    state.systemFactors.store(factors & 15, std::memory_order_release);
    postKind(state, kBxCameraEventPressure, 0);
    bool shutdown = level >= kBxCameraPressureShutdown;
    if (shutdown && !state.paused.load(std::memory_order_acquire)) {
        state.paused.store(true, std::memory_order_release);
        state.pressureInterruption = 1;
        BxCameraEvent event;
        event.kind = kBxCameraEventInterrupted;
        event.code = kBxCameraInterruptionSystemPressure;
        postEvent(state, event);
        setStatus(state, kBxCameraStatusInterrupted);
    } else if (!shutdown && state.pressureInterruption) {
        state.pressureInterruption = 0;
        state.paused.store(false, std::memory_order_release);
        postKind(state, kBxCameraEventResumed, 0);
        if (state.wantsRunning) {
            setStatus(state, kBxCameraStatusRunning);
        }
    }
}

extern "C" int32_t
brixCameraGetAccess(void) {
    return accessFromStatus([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]);
}

extern "C" int32_t
brixCameraRequestAccess(void) {
    int ends[2];
    if (!bxOpenEventPipe(ends)) {
        return -1;
    }
    int writeEnd = ends[1];
    if (lacksUsageDescription()) {
        uint8_t value = static_cast<uint8_t>(kBxCameraAccessRestricted);
        ssize_t written = write(writeEnd, &value, 1);
        (void)written;
        close(writeEnd);
        return ends[0];
    }
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                             completionHandler:^(BOOL granted) {
                                 (void)granted;
                                 uint8_t value = static_cast<uint8_t>(brixCameraGetAccess());
                                 ssize_t written = write(writeEnd, &value, 1);
                                 (void)written;
                                 close(writeEnd);
                             }];
    return ends[0];
}

extern "C" int32_t
brixCameraFinishAccessRequest(int32_t descriptor) {
    uint8_t value = 0;
    while (true) {
        ssize_t count = read(descriptor, &value, 1);
        if (count == 1) {
            return value;
        }
        if (count < 0 && errno == EINTR) {
            continue;
        }
        return brixCameraGetAccess();
    }
}

extern "C" bool
brixCameraPrefersSynthetic(void) {
#if TARGET_OS_SIMULATOR
    return true;
#else
    return false;
#endif
}

extern "C" void*
brixCameraDevicesCopy(bool synthetic) {
    BxCameraDeviceList* list = new BxCameraDeviceList();
    if (!synthetic) {
        for (AVCaptureDevice* device in discoverDevices()) {
            BxCameraDeviceInfo info;
            info.id = device.uniqueID.UTF8String ?: "";
            info.name = device.localizedName.UTF8String ?: "";
            info.position = positionOf(device);
            info.kind = kindOf(device);
            list->devices.push_back(info);
        }
        std::stable_sort(list->devices.begin(), list->devices.end(), [](const BxCameraDeviceInfo& a, const BxCameraDeviceInfo& b) {
            if (positionRank(a.position) != positionRank(b.position)) {
                return positionRank(a.position) < positionRank(b.position);
            }
            return a.kind < b.kind;
        });
    }
    if (synthetic || (list->devices.empty() && brixCameraPrefersSynthetic())) {
        BxCameraDeviceInfo back;
        back.id = kBxSyntheticBack;
        back.name = "Synthetic Back Camera";
        back.position = kBxCameraPositionBack;
        back.kind = kBxCameraKindSynthetic;
        list->devices.push_back(back);
        BxCameraDeviceInfo front;
        front.id = kBxSyntheticFront;
        front.name = "Synthetic Front Camera";
        front.position = kBxCameraPositionFront;
        front.kind = kBxCameraKindSynthetic;
        list->devices.push_back(front);
    }
    return list;
}

extern "C" void
brixCameraDevicesRelease(void* devices) {
    delete static_cast<BxCameraDeviceList*>(devices);
}

static const BxCameraDeviceInfo*
deviceAt(void* devices, int32_t index) {
    BxCameraDeviceList* list = static_cast<BxCameraDeviceList*>(devices);
    if (!list || index < 0 || static_cast<size_t>(index) >= list->devices.size()) {
        return nullptr;
    }
    return &list->devices[static_cast<size_t>(index)];
}

extern "C" int32_t
brixCameraDevicesCount(void* devices) {
    BxCameraDeviceList* list = static_cast<BxCameraDeviceList*>(devices);
    return list ? static_cast<int32_t>(list->devices.size()) : 0;
}

extern "C" const char*
brixCameraDevicesGetId(void* devices, int32_t index) {
    const BxCameraDeviceInfo* info = deviceAt(devices, index);
    return info ? info->id.c_str() : "";
}

extern "C" const char*
brixCameraDevicesGetName(void* devices, int32_t index) {
    const BxCameraDeviceInfo* info = deviceAt(devices, index);
    return info ? info->name.c_str() : "";
}

extern "C" int32_t
brixCameraDevicesGetPosition(void* devices, int32_t index) {
    const BxCameraDeviceInfo* info = deviceAt(devices, index);
    return info ? info->position : kBxCameraPositionUnspecified;
}

extern "C" int32_t
brixCameraDevicesGetKind(void* devices, int32_t index) {
    const BxCameraDeviceInfo* info = deviceAt(devices, index);
    return info ? info->kind : kBxCameraKindOther;
}

extern "C" void*
brixCameraFormatsCopy(const char* device) {
    BxCameraFormatList* list = new BxCameraFormatList();
    std::string identifier = device ? device : "";
    if (isSyntheticId(identifier)) {
        bool front = identifier == kBxSyntheticFront;
        size_t count = 0;
        const BxSyntheticFormat* formats = syntheticFormats(front, count);
        for (size_t index = 0; index < count; ++index) {
            BxCameraFormatInfo info;
            describeSynthetic(formats[index], front, info);
            list->formats.push_back(info);
        }
        list->lenses = syntheticLenses(front);
        return list;
    }
    AVCaptureDevice* found = deviceWithIdentifier(identifier);
    if (!found) {
        return list;
    }
    for (AVCaptureDeviceFormat* format in found.formats) {
        BxCameraFormatInfo info;
        describeFormat(found, format, info);
        list->formats.push_back(info);
    }
    list->lenses = lensesOf(found);
    return list;
}

extern "C" void
brixCameraFormatsRelease(void* formats) {
    delete static_cast<BxCameraFormatList*>(formats);
}

static const BxCameraFormatInfo*
formatAt(void* formats, int32_t index) {
    BxCameraFormatList* list = static_cast<BxCameraFormatList*>(formats);
    if (!list || index < 0 || static_cast<size_t>(index) >= list->formats.size()) {
        return nullptr;
    }
    return &list->formats[static_cast<size_t>(index)];
}

extern "C" int32_t
brixCameraFormatsCount(void* formats) {
    BxCameraFormatList* list = static_cast<BxCameraFormatList*>(formats);
    return list ? static_cast<int32_t>(list->formats.size()) : 0;
}

extern "C" double
brixCameraFormatsGetValue(void* formats, int32_t index, int32_t key) {
    const BxCameraFormatInfo* info = formatAt(formats, index);
    if (!info || key < 0 || key >= kBxCameraFormatValueCount) {
        return 0;
    }
    return info->values[key];
}

extern "C" int32_t
brixCameraFormatsGetRateCount(void* formats, int32_t index) {
    const BxCameraFormatInfo* info = formatAt(formats, index);
    return info ? static_cast<int32_t>(info->rates.size()) : 0;
}

extern "C" double
brixCameraFormatsGetRate(void* formats, int32_t index, int32_t range, bool maximum) {
    const BxCameraFormatInfo* info = formatAt(formats, index);
    if (!info || range < 0 || static_cast<size_t>(range) >= info->rates.size()) {
        return 0;
    }
    const std::pair<double, double>& rates = info->rates[static_cast<size_t>(range)];
    return maximum ? rates.second : rates.first;
}

extern "C" int32_t
brixCameraFormatsGetLensCount(void* formats) {
    BxCameraFormatList* list = static_cast<BxCameraFormatList*>(formats);
    return list ? static_cast<int32_t>(list->lenses.size()) : 0;
}

extern "C" int32_t
brixCameraFormatsGetLensKind(void* formats, int32_t lens) {
    BxCameraFormatList* list = static_cast<BxCameraFormatList*>(formats);
    if (!list || lens < 0 || static_cast<size_t>(lens) >= list->lenses.size()) {
        return kBxCameraKindOther;
    }
    return list->lenses[static_cast<size_t>(lens)].first;
}

extern "C" double
brixCameraFormatsGetLensZoom(void* formats, int32_t lens) {
    BxCameraFormatList* list = static_cast<BxCameraFormatList*>(formats);
    if (!list || lens < 0 || static_cast<size_t>(lens) >= list->lenses.size()) {
        return 1;
    }
    return list->lenses[static_cast<size_t>(lens)].second;
}

extern "C" void*
brixCameraSessionCreate(const char* device, int32_t position, bool synthetic) {
    BxCameraHandle* handle = new BxCameraHandle();
    std::shared_ptr<BxCameraState> state = std::make_shared<BxCameraState>();
    state->sessionQueue = dispatch_queue_create("brix.camera.session", DISPATCH_QUEUE_SERIAL);
    state->outputQueue = dispatch_queue_create(
        "brix.camera.output",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0)
    );
    state->recorder = bxCameraRecorderCreate(state->sessionQueue);
    state->requestedId = device ? device : "";
    state->requestedPosition = position;
    state->activePosition = position;
    state->forcesSynthetic = synthetic;
    state->slot.meter = restingMeter();
    state->config = restingConfig();
    handle->meter = restingMeter();
    handle->config = restingConfig();
    handle->taken.meter = restingMeter();
    int ends[2];
    if (bxOpenEventPipe(ends)) {
        handle->eventRead = ends[0];
        state->eventWrite = ends[1];
    }
    if (wantsSynthetic(*state)) {
        bool front = syntheticFront(*state);
        state->synthetic.store(true, std::memory_order_release);
        state->mirrored.store(front, std::memory_order_release);
        state->deviceId = front ? kBxSyntheticFront : kBxSyntheticBack;
        state->rotationSynthetic = true;
    }
    noteThermal(*state);
    std::weak_ptr<BxCameraState> weak = state;
    state->thermalObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoThermalStateDidChangeNotification
                                                                             object:nil
                                                                              queue:nil
                                                                         usingBlock:^(NSNotification* note) {
                                                                             (void)note;
                                                                             std::shared_ptr<BxCameraState> current = weak.lock();
                                                                             if (current && !current->closing.load(std::memory_order_acquire)) {
                                                                                 noteThermal(*current);
                                                                             }
                                                                         }];
    handle->state = state;
    return handle;
}

extern "C" void
brixCameraSessionRelease(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxCameraState> owner = handle->state;
    owner->closing.store(true, std::memory_order_release);
    if (owner->thermalObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:owner->thermalObserver];
        owner->thermalObserver = nil;
    }
    onMain(owner, ^(const std::shared_ptr<BxCameraState>& kept) {
        [kept->rotationObserver detach];
        kept->rotationObserver = nil;
        kept->rotationDevice = nil;
#if TARGET_OS_IPHONE
        kept->coordinator = nil;
#endif
    });
    dispatch_async(owner->sessionQueue, ^{
        owner->wantsRunning = false;
        stopSynthetic(*owner);
        teardownCapture(*owner);
        clearSlot(*owner);
    });
    delete handle;
}

extern "C" int32_t
brixCameraSessionGetEventDescriptor(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->eventRead : -1;
}

extern "C" int32_t
brixCameraSessionDrainEvents(int32_t descriptor) {
    return bxDrainEventCount(descriptor);
}

extern "C" bool
brixCameraSessionNextEvent(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return false;
    }
    BxCameraState& state = *handle->state;
    std::lock_guard<std::mutex> guard(state.eventLock);
    if (state.events.empty()) {
        return false;
    }
    handle->current = std::move(state.events.front());
    state.events.pop_front();
    return true;
}

extern "C" int32_t
brixCameraSessionGetEventKind(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->current.kind : 0;
}

extern "C" int32_t
brixCameraSessionGetEventCode(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->current.code : 0;
}

extern "C" const char*
brixCameraSessionGetEventMessage(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->current.message.c_str() : "";
}

extern "C" void
brixCameraSessionStart(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxCameraState> owner = handle->state;
    if (owner->synthetic.load(std::memory_order_acquire)) {
        dispatch_sync(owner->sessionQueue, ^{
            owner->wantsRunning = true;
            reconcile(owner);
        });
        return;
    }
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        current->wantsRunning = true;
        reconcile(current);
    });
}

extern "C" void
brixCameraSessionStop(void* pointer) {
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        current->wantsRunning = false;
        reconcile(current);
    });
}

extern "C" void
brixCameraSessionSelect(void* pointer, const char* device, int32_t position) {
    std::string identifier = device ? device : "";
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        current->requestedId = identifier;
        current->requestedPosition = position;
        if (current->wantsRunning) {
            reconcile(current);
        }
    });
}

extern "C" void
brixCameraSessionSetPreviewLayer(void* pointer, void* layer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return;
    }
    CALayer* given = (__bridge CALayer*)layer;
    onMain(handle->state, ^(const std::shared_ptr<BxCameraState>& kept) {
        if (kept->closing.load(std::memory_order_acquire) || kept->layer == given) {
            return;
        }
        kept->layer = given;
        refreshRotation(kept);
    });
}

extern "C" void
brixCameraSessionSelectFormat(void* pointer, const char* device, int32_t index) {
    std::string identifier = device ? device : "";
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        if (current->requestedFormatDevice == identifier && current->requestedFormat == index) {
            return;
        }
        current->requestedFormatDevice = identifier;
        current->requestedFormat = index;
        reconfigure(current);
    });
}

extern "C" void
brixCameraSessionSetColorSpace(void* pointer, int32_t space) {
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        if (current->requestedSpace == space) {
            return;
        }
        current->requestedSpace = space;
        reconfigure(current);
    });
}

extern "C" void
brixCameraSessionSetStabilization(void* pointer, int32_t mode) {
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        if (current->requestedStabilization == mode) {
            return;
        }
        current->requestedStabilization = mode;
        reconfigure(current);
    });
}

extern "C" void
brixCameraSessionSetFrameRate(void* pointer, int64_t numerator, int64_t denominator) {
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        if (current->rateNumerator == numerator && current->rateDenominator == denominator) {
            return;
        }
        current->rateNumerator = numerator;
        current->rateDenominator = denominator;
        reconfigure(current);
    });
}

extern "C" void
brixCameraSessionSetZoom(void* pointer, double factor, double rate) {
    if (controlsMatch(pointer, [factor, rate](const BxCameraControls& controls) {
            return controls.zoom == factor && controls.zoomRate == rate;
        })) {
        return;
    }
    requestControls(pointer, kBxControlZoom, [factor, rate](BxCameraControls& controls) {
        controls.zoom = factor;
        controls.zoomRate = rate;
    });
}

extern "C" void
brixCameraSessionSetFocus(void* pointer, int32_t mode, double lens, bool pointed, double x, double y, int32_t range, bool retrigger) {
    requestControls(pointer, kBxControlFocus, [=](BxCameraControls& controls) {
        bool changed = controls.focusMode != mode || controls.lens != lens || controls.focusPointed != pointed ||
            controls.focusX != x || controls.focusY != y;
        controls.focusMode = mode;
        controls.lens = lens;
        controls.focusPointed = pointed;
        controls.focusX = x;
        controls.focusY = y;
        controls.focusRange = range;
        if (changed || retrigger) {
            controls.focusTrigger += 1;
        }
    });
}

extern "C" void
brixCameraSessionSetExposure(
    void* pointer,
    int32_t mode,
    int64_t duration,
    double iso,
    double bias,
    bool pointed,
    double x,
    double y,
    int64_t longest,
    bool retrigger
) {
    if (!retrigger && controlsMatch(pointer, [=](const BxCameraControls& controls) {
            return controls.exposureMode == mode && controls.duration == duration && controls.iso == iso && controls.bias == bias &&
                controls.exposurePointed == pointed && controls.exposureX == x && controls.exposureY == y && controls.longest == longest;
        })) {
        return;
    }
    requestControls(pointer, kBxControlExposure, [=](BxCameraControls& controls) {
        bool changed = controls.exposureMode != mode;
        controls.exposureMode = mode;
        controls.duration = duration;
        controls.iso = iso;
        controls.bias = bias;
        controls.exposurePointed = pointed;
        controls.exposureX = x;
        controls.exposureY = y;
        controls.longest = longest;
        if (changed || retrigger) {
            controls.exposureTrigger += 1;
        }
    });
}

extern "C" void
brixCameraSessionSetWhiteBalance(
    void* pointer,
    int32_t mode,
    double temperature,
    double tint,
    double red,
    double green,
    double blue
) {
    requestControls(pointer, kBxControlWhiteBalance, [=](BxCameraControls& controls) {
        controls.whiteBalanceMode = mode;
        controls.temperature = temperature;
        controls.tint = tint;
        controls.red = red;
        controls.green = green;
        controls.blue = blue;
        controls.whiteBalanceTrigger += 1;
    });
}

extern "C" void
brixCameraSessionSetTorch(void* pointer, double level) {
    requestControls(pointer, kBxControlTorch, [level](BxCameraControls& controls) {
        controls.torch = level;
    });
}

extern "C" void
brixCameraSessionSimulate(void* pointer, int32_t kind, int32_t code, int32_t detail) {
    enqueue(pointer, ^(const std::shared_ptr<BxCameraState>& current) {
        BxCameraState& state = *current;
        if (!state.synthetic.load(std::memory_order_acquire)) {
            return;
        }
        switch (kind) {
            case kBxCameraSimulateInterruption: {
                state.paused.store(true, std::memory_order_release);
                BxCameraEvent event;
                event.kind = kBxCameraEventInterrupted;
                event.code = code;
                postEvent(state, event);
                setStatus(state, kBxCameraStatusInterrupted);
                break;
            }
            case kBxCameraSimulateResume:
                state.pressureInterruption = 0;
                state.paused.store(false, std::memory_order_release);
                postKind(state, kBxCameraEventResumed, 0);
                if (state.wantsRunning) {
                    setStatus(state, state.timer ? kBxCameraStatusRunning : kBxCameraStatusStarting);
                }
                break;
            case kBxCameraSimulatePressure:
                simulatePressure(state, std::max(0, std::min(code, static_cast<int32_t>(kBxCameraPressureShutdown))), detail);
                break;
            case kBxCameraSimulateMediaReset:
                if (state.wantsRunning) {
                    state.paused.store(false, std::memory_order_release);
                    settleSynthetic(current, kBxCameraStatusStarting);
                }
                break;
            default:
                break;
        }
    });
}

extern "C" void
brixCameraSessionCopyConfiguration(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return;
    }
    std::lock_guard<std::mutex> guard(handle->state->configLock);
    handle->config = handle->state->config;
}

extern "C" double
brixCameraSessionGetCapability(void* pointer, int32_t key) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle || key < 0 || key >= kBxCameraCapabilityCount) {
        return 0;
    }
    return handle->config.values[key];
}

extern "C" int32_t
brixCameraSessionGetLensCount(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? static_cast<int32_t>(handle->config.lenses.size()) : 0;
}

extern "C" int32_t
brixCameraSessionGetLensKind(void* pointer, int32_t lens) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle || lens < 0 || static_cast<size_t>(lens) >= handle->config.lenses.size()) {
        return kBxCameraKindOther;
    }
    return handle->config.lenses[static_cast<size_t>(lens)].first;
}

extern "C" double
brixCameraSessionGetLensZoom(void* pointer, int32_t lens) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle || lens < 0 || static_cast<size_t>(lens) >= handle->config.lenses.size()) {
        return 1;
    }
    return handle->config.lenses[static_cast<size_t>(lens)].second;
}

extern "C" int32_t
brixCameraSessionGetPressure(void* pointer, int32_t key) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return 0;
    }
    BxCameraState& state = *handle->state;
    switch (key) {
        case kBxCameraPressureLevel:
            return pressureLevel(state);
        case kBxCameraPressureFactors:
            return state.systemFactors.load(std::memory_order_acquire);
        case kBxCameraPressureThermal:
            return state.thermal.load(std::memory_order_acquire);
        case kBxCameraPressureSystem:
            return state.systemLevel.load(std::memory_order_acquire);
        default:
            return 0;
    }
}

extern "C" uint64_t
brixCameraSessionPeekMeter(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return 0;
    }
    BxCameraState& state = *handle->state;
    os_unfair_lock_lock(&state.slotLock);
    handle->meter = state.slot.meter;
    uint64_t serial = state.slot.serial;
    os_unfair_lock_unlock(&state.slotLock);
    return serial;
}

extern "C" double
brixCameraSessionGetMeter(void* pointer, int32_t key) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle || key < 0 || key >= kBxCameraMeterCount) {
        return 0;
    }
    return handle->meter.values[key];
}

extern "C" int32_t
brixCameraSessionGetStatus(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->state->status.load(std::memory_order_acquire) : kBxCameraStatusFailed;
}

extern "C" bool
brixCameraSessionIsSynthetic(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle && handle->state->synthetic.load(std::memory_order_acquire);
}

extern "C" const char*
brixCameraSessionGetDeviceId(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return "";
    }
    std::lock_guard<std::mutex> guard(handle->state->deviceLock);
    handle->deviceId = handle->state->deviceId;
    return handle->deviceId.c_str();
}

extern "C" int32_t
brixCameraSessionGetFrameWidth(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->state->width.load(std::memory_order_acquire) : 0;
}

extern "C" int32_t
brixCameraSessionGetFrameHeight(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->state->height.load(std::memory_order_acquire) : 0;
}

extern "C" int32_t
brixCameraSessionGetPreviewAngle(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->state->angle.load(std::memory_order_acquire) : 0;
}

extern "C" uint64_t
brixCameraSessionGetFrameSerial(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->state->published.load(std::memory_order_acquire) : 0;
}

extern "C" void*
brixCameraSessionTakeFrame(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    if (!handle) {
        return nullptr;
    }
    BxCameraState& state = *handle->state;
    os_unfair_lock_lock(&state.slotLock);
    BxCameraSlot slot = state.slot;
    if (slot.frame) {
        brixGraphicsVideoFrameRetain(slot.frame);
    }
    os_unfair_lock_unlock(&state.slotLock);
    if (!slot.frame) {
        return nullptr;
    }
    handle->taken = slot;
    return slot.frame;
}

extern "C" uint64_t
brixCameraSessionGetTakenSerial(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->taken.serial : 0;
}

extern "C" int64_t
brixCameraSessionGetTakenTime(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->taken.time : 0;
}

extern "C" int32_t
brixCameraSessionGetTakenAngle(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->taken.angle : 0;
}

extern "C" bool
brixCameraSessionGetTakenMirrored(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle && handle->taken.mirrored;
}

extern "C" uint64_t
brixCameraSessionGetFramesDropped(void* pointer) {
    BxCameraHandle* handle = getHandle(pointer);
    return handle ? handle->state->dropped.load(std::memory_order_relaxed) : 0;
}
