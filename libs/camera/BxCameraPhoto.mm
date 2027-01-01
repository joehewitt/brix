#include "include/BxCamera.h"
#include "include/BxCameraPhoto.h"
#include "BxCameraInternal.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <AVKit/AVKit.h>
#import <UIKit/UIKit.h>
#endif
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <deque>
#include <limits>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

static const int32_t kBxSyntheticDistortionCount = 42;
static const int32_t kBxSyntheticBracketLimit = 8;

struct BxPhotoConfig {
    bool enabled = false;
    int32_t maxWidth = 0;
    int32_t maxHeight = 0;
    int32_t flags = kBxPhotoConfigZeroShutterLag;
    int32_t quality = 2;
};

struct BxPhotoRequest {
    int64_t id = 0;
    int32_t codec = kBxPhotoCodecHEIF;
    int32_t raw = kBxPhotoRawNone;
    int32_t flash = 0;
    int32_t quality = 2;
    int32_t flags = kBxPhotoSettingsSaveProcessedWithRaw;
    int32_t mattes = 0;
    std::vector<double> brackets;
    bool hasLocation = false;
    double latitude = 0;
    double longitude = 0;
    bool hasAltitude = false;
    double altitude = 0;
    bool hasHeading = false;
    double heading = 0;
    bool hasTime = false;
    int64_t seconds = 0;
};

struct BxPhotoRecord {
    int32_t phase = 0;
    int64_t id = 0;
    std::string paths[kBxPhotoPathCount];
    std::vector<std::string> brackets;
    double values[kBxPhotoValueCount];
    double intrinsics[9];
    double extrinsics[12];
    std::vector<float> distortion;
    std::vector<float> inverseDistortion;
    std::string lens;
    std::string error;

    BxPhotoRecord() {
        std::fill(values, values + kBxPhotoValueCount, 0.0);
        std::fill(intrinsics, intrinsics + 9, 0.0);
        std::fill(extrinsics, extrinsics + 12, 0.0);
    }
};

static void
cleanupRecordFiles(BxPhotoRecord& record) {
    for (int32_t index = 0; index < kBxPhotoPathCount; ++index) {
        if (!record.paths[index].empty()) {
            unlink(record.paths[index].c_str());
            record.paths[index].clear();
        }
    }
    for (const std::string& path : record.brackets) {
        if (!path.empty()) {
            unlink(path.c_str());
        }
    }
    record.brackets.clear();
}

struct BxCameraPhoto {
    std::mutex lock;
    std::deque<BxPhotoRecord> events;
    NSMutableSet* captures = [NSMutableSet set];
    BxPhotoRecord current;
    BxPhotoConfig config;
    std::atomic<int64_t> nextId{0};
    std::atomic<int32_t> busy{0};
    std::atomic<int32_t> readiness{kBxPhotoReadinessNotRunning};
    std::atomic<bool> coordinated{false};
    AVCapturePhotoOutput* output = nil;
    id coordinator = nil;
    id coordinatorDelegate = nil;
    id rotation = nil;
    id interaction = nil;
    id hostObserver = nil;
    dispatch_queue_t work = dispatch_queue_create("brix.camera.photo", DISPATCH_QUEUE_SERIAL);

    ~BxCameraPhoto() {
        if (hostObserver) {
            [NSNotificationCenter.defaultCenter removeObserver:hostObserver];
        }
        for (BxPhotoRecord& record : events) {
            cleanupRecordFiles(record);
        }
    }
};

struct BxSyntheticLens {
    int32_t width;
    int32_t height;
    double fieldOfView;
    double focalLength;
    int32_t focalLength35;
    double aperture;
    const char* lens;
};

static const BxSyntheticLens kBxSyntheticBackLens = {4032, 3024, 73, 4.2, 24, 1.78, "Synthetic Back Camera 4.2mm f/1.78"};
static const BxSyntheticLens kBxSyntheticFrontLens = {3088, 2316, 82, 2.7, 21, 2.2, "Synthetic Front Camera 2.7mm f/2.2"};

@interface BxPhotoCaptureDelegate : NSObject <AVCapturePhotoCaptureDelegate> {
@public
    std::weak_ptr<BxCameraState> state;
    BxPhotoRecord record;
    std::string stem;
    std::string extension;
#if TARGET_OS_IPHONE
    std::string liveMoviePath;
#endif
    int32_t sequence;
    int32_t mattes;
    bool disparity;
    bool keepsProcessed;
    bool summarized;
    bool measured;
    bool delivered;
}
- (void)cleanupFiles;
@end

API_AVAILABLE(macos(14.0), ios(17.0))
@interface BxPhotoReadinessDelegate : NSObject <AVCapturePhotoOutputReadinessCoordinatorDelegate> {
@public
    std::weak_ptr<BxCameraState> state;
}
@end

std::shared_ptr<BxCameraPhoto>
bxCameraPhotoCreate() {
    return std::make_shared<BxCameraPhoto>();
}

bool
bxCameraPhotoWantsDepth(BxCameraState& state) {
    const BxPhotoConfig& config = bxCameraPhotoOf(state).config;
    return config.enabled && (config.flags & kBxPhotoConfigDepth);
}

static std::shared_ptr<BxCameraState>
ownerOf(void* session) {
    return session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
}

static void
pushRecord(BxCameraState& state, BxPhotoRecord record) {
    BxCameraPhoto& photo = bxCameraPhotoOf(state);
    int32_t phase = record.phase;
    {
        std::lock_guard<std::mutex> guard(photo.lock);
        photo.events.push_back(std::move(record));
    }
    bxCameraPost(state, kBxCameraEventPhoto, phase);
}

static void
postPhase(BxCameraState& state, int32_t phase, int64_t identifier) {
    BxPhotoRecord record;
    record.phase = phase;
    record.id = identifier;
    pushRecord(state, std::move(record));
}

static void
noteReadiness(BxCameraState& state) {
    bxCameraPost(state, kBxCameraEventReadiness, bxCameraPhotoOf(state).readiness.load(std::memory_order_acquire));
}

static void
finishRecord(BxCameraState& state, BxPhotoRecord record) {
    BxCameraPhoto& photo = bxCameraPhotoOf(state);
    record.phase = kBxPhotoPhaseFinished;
    photo.busy.fetch_sub(1, std::memory_order_acq_rel);
    pushRecord(state, std::move(record));
    noteReadiness(state);
}

static void
failRecord(BxCameraState& state, int64_t identifier, NSString* message, double code) {
    BxPhotoRecord record;
    record.id = identifier;
    record.error = std::string(message.UTF8String ?: "");
    record.values[kBxPhotoValueErrorCode] = code;
    finishRecord(state, std::move(record));
}

static std::string
temporaryStem() {
    NSString* name = [NSString stringWithFormat:@"brix-photo-%@", NSUUID.UUID.UUIDString];
    NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    return std::string(path.fileSystemRepresentation);
}

static NSURL*
fileURLOf(const std::string& path) {
    return [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()]];
}

static double
numberOf(id value) {
    if ([value isKindOfClass:NSNumber.class]) {
        return [static_cast<NSNumber*>(value) doubleValue];
    }
    if ([value isKindOfClass:NSArray.class]) {
        return numberOf([static_cast<NSArray*>(value) firstObject]);
    }
    return 0;
}

static void
summarize(const std::string& path, BxPhotoRecord& record) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)fileURLOf(path), nullptr);
    if (!source) {
        return;
    }
    NSDictionary* properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr));
    CFRelease(source);
    NSDictionary* exif = properties[(__bridge NSString*)kCGImagePropertyExifDictionary];
    double* values = record.values;
    values[kBxPhotoValueISO] = numberOf(exif[(__bridge NSString*)kCGImagePropertyExifISOSpeedRatings]);
    values[kBxPhotoValueExposureDuration] = numberOf(exif[(__bridge NSString*)kCGImagePropertyExifExposureTime]);
    values[kBxPhotoValueAperture] = numberOf(exif[(__bridge NSString*)kCGImagePropertyExifFNumber]);
    values[kBxPhotoValueFocalLength] = numberOf(exif[(__bridge NSString*)kCGImagePropertyExifFocalLength]);
    values[kBxPhotoValueFocalLength35] = numberOf(exif[(__bridge NSString*)kCGImagePropertyExifFocalLenIn35mmFilm]);
    values[kBxPhotoValueFlashFired] = (static_cast<int32_t>(numberOf(exif[(__bridge NSString*)kCGImagePropertyExifFlash])) & 1) ? 1 : 0;
    double orientation = numberOf(properties[(__bridge NSString*)kCGImagePropertyOrientation]);
    values[kBxPhotoValueOrientation] = orientation > 0 ? orientation : 1;
    if (values[kBxPhotoValueWidth] <= 0 || values[kBxPhotoValueHeight] <= 0) {
        values[kBxPhotoValueWidth] = numberOf(properties[(__bridge NSString*)kCGImagePropertyPixelWidth]);
        values[kBxPhotoValueHeight] = numberOf(properties[(__bridge NSString*)kCGImagePropertyPixelHeight]);
    }
    id lens = exif[(__bridge NSString*)kCGImagePropertyExifLensModel];
    if ([lens isKindOfClass:NSString.class]) {
        record.lens = std::string([static_cast<NSString*>(lens) UTF8String] ?: "");
    }
}

static NSString*
twoDigits(int value) {
    return [NSString stringWithFormat:@"%02d", value];
}

static NSDictionary*
gpsOf(const BxPhotoRequest& request) {
    NSMutableDictionary* gps = [NSMutableDictionary dictionary];
    gps[(__bridge NSString*)kCGImagePropertyGPSLatitude] = @(std::fabs(request.latitude));
    gps[(__bridge NSString*)kCGImagePropertyGPSLatitudeRef] = request.latitude >= 0 ? @"N" : @"S";
    gps[(__bridge NSString*)kCGImagePropertyGPSLongitude] = @(std::fabs(request.longitude));
    gps[(__bridge NSString*)kCGImagePropertyGPSLongitudeRef] = request.longitude >= 0 ? @"E" : @"W";
    if (request.hasAltitude) {
        gps[(__bridge NSString*)kCGImagePropertyGPSAltitude] = @(std::fabs(request.altitude));
        gps[(__bridge NSString*)kCGImagePropertyGPSAltitudeRef] = @(request.altitude < 0 ? 1 : 0);
    }
    if (request.hasHeading) {
        gps[(__bridge NSString*)kCGImagePropertyGPSImgDirection] = @(request.heading);
        gps[(__bridge NSString*)kCGImagePropertyGPSImgDirectionRef] = @"T";
    }
    time_t seconds = request.hasTime ? static_cast<time_t>(request.seconds) : time(nullptr);
    struct tm parts;
    gmtime_r(&seconds, &parts);
    gps[(__bridge NSString*)kCGImagePropertyGPSDateStamp] =
        [NSString stringWithFormat:@"%04d:%@:%@", parts.tm_year + 1900, twoDigits(parts.tm_mon + 1), twoDigits(parts.tm_mday)];
    gps[(__bridge NSString*)kCGImagePropertyGPSTimeStamp] =
        [NSString stringWithFormat:@"%@:%@:%@", twoDigits(parts.tm_hour), twoDigits(parts.tm_min), twoDigits(parts.tm_sec)];
    return gps;
}

static void
removeOutput(BxCameraPhoto& photo, AVCaptureSession* session) {
    if (photo.output && session) {
        [session removeOutput:photo.output];
    }
    photo.output = nil;
    photo.coordinator = nil;
    photo.coordinatorDelegate = nil;
    photo.rotation = nil;
    photo.coordinated.store(false, std::memory_order_release);
    photo.readiness.store(kBxPhotoReadinessNotRunning, std::memory_order_release);
}

static void
coordinate(const std::shared_ptr<BxCameraState>& owner, AVCapturePhotoOutput* output) {
    if (@available(macOS 14.0, iOS 17.0, *)) {
        BxCameraPhoto& photo = bxCameraPhotoOf(*owner);
        AVCapturePhotoOutputReadinessCoordinator* coordinator = [[AVCapturePhotoOutputReadinessCoordinator alloc] initWithPhotoOutput:output];
        BxPhotoReadinessDelegate* delegate = [BxPhotoReadinessDelegate new];
        delegate->state = owner;
        coordinator.delegate = delegate;
        photo.coordinator = coordinator;
        photo.coordinatorDelegate = delegate;
        photo.readiness.store(static_cast<int32_t>(coordinator.captureReadiness), std::memory_order_release);
        photo.coordinated.store(true, std::memory_order_release);
    }
}

static int64_t
areaOf(int32_t width, int32_t height) {
    return static_cast<int64_t>(width) * static_cast<int64_t>(height);
}

API_AVAILABLE(macos(13.0), ios(16.0))
static CMVideoDimensions
chooseDimensions(AVCaptureDevice* device, const BxPhotoConfig& config) {
    CMVideoDimensions best = {0, 0};
    CMVideoDimensions smallest = {0, 0};
    int64_t limit = config.maxWidth > 0 && config.maxHeight > 0 ? areaOf(config.maxWidth, config.maxHeight) : 0;
    for (NSValue* value in device.activeFormat.supportedMaxPhotoDimensions) {
        CMVideoDimensions candidate = value.CMVideoDimensionsValue;
        int64_t area = areaOf(candidate.width, candidate.height);
        if (smallest.width == 0 || area < areaOf(smallest.width, smallest.height)) {
            smallest = candidate;
        }
        if ((limit == 0 || area <= limit) && area > areaOf(best.width, best.height)) {
            best = candidate;
        }
    }
    return best.width > 0 ? best : smallest;
}

API_AVAILABLE(macos(13.0), ios(13.0))
static AVCapturePhotoQualityPrioritization
qualityOf(int32_t quality) {
    if (quality <= 1) {
        return AVCapturePhotoQualityPrioritizationSpeed;
    }
    return quality >= 3 ? AVCapturePhotoQualityPrioritizationQuality : AVCapturePhotoQualityPrioritizationBalanced;
}

#if TARGET_OS_IPHONE
static void
chooseDepthFormat(AVCaptureDevice* device) {
    AVCaptureDeviceFormat* chosen = nil;
    int64_t largest = 0;
    for (AVCaptureDeviceFormat* format in device.activeFormat.supportedDepthDataFormats) {
        OSType type = CMFormatDescriptionGetMediaSubType(format.formatDescription);
        if (type != kCVPixelFormatType_DepthFloat16 && type != kCVPixelFormatType_DepthFloat32) {
            continue;
        }
        CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format.formatDescription);
        if (areaOf(size.width, size.height) > largest) {
            largest = areaOf(size.width, size.height);
            chosen = format;
        }
    }
    if (!chosen || device.activeDepthDataFormat == chosen) {
        return;
    }
    NSError* error = nil;
    if ([device lockForConfiguration:&error]) {
        device.activeDepthDataFormat = chosen;
        [device unlockForConfiguration];
    }
}
#endif

static void
applyConfig(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device) {
    BxCameraPhoto& photo = bxCameraPhotoOf(*owner);
    BxPhotoConfig config = photo.config;
    if (!config.enabled) {
        removeOutput(photo, session);
        return;
    }
    if (!photo.output) {
        AVCapturePhotoOutput* output = [AVCapturePhotoOutput new];
        if (![session canAddOutput:output]) {
            return;
        }
        [session addOutput:output];
        photo.output = output;
        coordinate(owner, output);
    }
    AVCapturePhotoOutput* output = photo.output;
    int32_t flags = config.flags;
    @try {
        if (@available(macOS 13.0, iOS 16.0, *)) {
            if (device) {
                CMVideoDimensions dimensions = chooseDimensions(device, config);
                if (dimensions.width > 0) {
                    output.maxPhotoDimensions = dimensions;
                }
            }
            output.maxPhotoQualityPrioritization = qualityOf(config.quality);
        }
#if TARGET_OS_IPHONE
        if (output.appleProRAWSupported) {
            output.appleProRAWEnabled = (flags & kBxPhotoConfigProRaw) != 0;
        }
        if (output.livePhotoCaptureSupported) {
            output.livePhotoCaptureEnabled = (flags & kBxPhotoConfigLivePhoto) != 0;
        }
        bool depth = (flags & kBxPhotoConfigDepth) && output.depthDataDeliverySupported;
        if (output.depthDataDeliverySupported) {
            output.depthDataDeliveryEnabled = depth;
        }
        bool mattes = depth && (flags & kBxPhotoConfigPortraitMatte);
        if (output.portraitEffectsMatteDeliverySupported) {
            output.portraitEffectsMatteDeliveryEnabled = mattes;
        }
        output.enabledSemanticSegmentationMatteTypes = mattes ? output.availableSemanticSegmentationMatteTypes : @[];
        if (depth && device) {
            chooseDepthFormat(device);
        }
        if (output.autoDeferredPhotoDeliverySupported) {
            output.autoDeferredPhotoDeliveryEnabled = (flags & kBxPhotoConfigDeferredDelivery) != 0;
        }
#endif
        if (@available(macOS 14.0, iOS 17.0, *)) {
            if (output.zeroShutterLagSupported) {
                output.zeroShutterLagEnabled = (flags & kBxPhotoConfigZeroShutterLag) != 0;
            }
            if (output.responsiveCaptureSupported) {
                output.responsiveCaptureEnabled = (flags & kBxPhotoConfigResponsiveCapture) && output.zeroShutterLagEnabled;
            }
        }
    } @catch (NSException* exception) {
        (void)exception;
    }
#if TARGET_OS_IPHONE
    photo.rotation = device ? [[AVCaptureDeviceRotationCoordinator alloc] initWithDevice:device previewLayer:nil] : nil;
#endif
}

void
bxCameraPhotoConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device) {
    applyConfig(owner, session, device);
}

void
bxCameraPhotoTeardown(BxCameraState& state, AVCaptureSession* session) {
    removeOutput(bxCameraPhotoOf(state), session);
}

static bool
sameConfig(const BxPhotoConfig& left, const BxPhotoConfig& right) {
    return left.enabled == right.enabled && left.maxWidth == right.maxWidth && left.maxHeight == right.maxHeight &&
        left.flags == right.flags && left.quality == right.quality;
}

static void
updateConfig(const std::shared_ptr<BxCameraState>& owner, const BxPhotoConfig& config) {
    BxCameraState& state = *owner;
    BxCameraPhoto& photo = bxCameraPhotoOf(state);
    if (sameConfig(photo.config, config)) {
        return;
    }
    photo.config = config;
    AVCaptureSession* session = bxCameraCaptureSession(state);
    if (session && !bxCameraIsSynthetic(state) && !bxCameraReselectFormat(owner)) {
        [session beginConfiguration];
        applyConfig(owner, session, bxCameraCaptureDevice(state));
        [session commitConfiguration];
        bxCameraRefreshZoom(state);
    }
    noteReadiness(state);
}

static NSDictionary*
processedFormat(int32_t codec, AVCapturePhotoOutput* output) {
    NSArray<AVVideoCodecType>* available = output.availablePhotoCodecTypes;
    AVVideoCodecType wanted = codec == kBxPhotoCodecJPEG ? AVVideoCodecTypeJPEG : AVVideoCodecTypeHEVC;
    if (![available containsObject:wanted]) {
        wanted = [available containsObject:AVVideoCodecTypeJPEG] ? AVVideoCodecTypeJPEG : available.firstObject;
    }
    return wanted ? @{AVVideoCodecKey: wanted} : nil;
}

static std::string
extensionOf(NSDictionary* format) {
    NSString* codec = format[AVVideoCodecKey];
    return [codec isEqualToString:AVVideoCodecTypeJPEG] ? ".jpg" : ".heic";
}

#if TARGET_OS_IPHONE
static OSType
rawFormat(int32_t raw, AVCapturePhotoOutput* output) {
    if (raw == kBxPhotoRawNone) {
        return 0;
    }
    for (NSNumber* number in output.availableRawPhotoPixelFormatTypes) {
        OSType type = number.unsignedIntValue;
        bool pro = [AVCapturePhotoOutput isAppleProRAWPixelFormat:type];
        if ((raw == kBxPhotoRawProRaw && pro) || (raw == kBxPhotoRawBayer && [AVCapturePhotoOutput isBayerRAWPixelFormat:type])) {
            return type;
        }
    }
    return 0;
}

static NSArray<AVSemanticSegmentationMatteType>*
matteTypes(int32_t mattes, NSArray<AVSemanticSegmentationMatteType>* enabled) {
    NSMutableArray<AVSemanticSegmentationMatteType>* types = [NSMutableArray array];
    AVSemanticSegmentationMatteType known[] = {
        AVSemanticSegmentationMatteTypeHair,
        AVSemanticSegmentationMatteTypeSkin,
        AVSemanticSegmentationMatteTypeTeeth,
        AVSemanticSegmentationMatteTypeGlasses,
    };
    for (int32_t index = 0; index < 4; ++index) {
        if ((mattes & (1 << index)) && [enabled containsObject:known[index]]) {
            [types addObject:known[index]];
        }
    }
    return types;
}

static int32_t
deliveredMattes(AVCapturePhoto* photo, int32_t wanted) {
    AVSemanticSegmentationMatteType known[] = {
        AVSemanticSegmentationMatteTypeHair,
        AVSemanticSegmentationMatteTypeSkin,
        AVSemanticSegmentationMatteTypeTeeth,
        AVSemanticSegmentationMatteTypeGlasses,
    };
    int32_t found = 0;
    for (int32_t index = 0; index < 4; ++index) {
        if ((wanted & (1 << index)) && [photo semanticSegmentationMatteForType:known[index]]) {
            found |= 1 << index;
        }
    }
    return found;
}

static void
copyCalibration(AVCameraCalibrationData* calibration, BxPhotoRecord& record) {
    if (!calibration) {
        return;
    }
    matrix_float3x3 intrinsics = calibration.intrinsicMatrix;
    for (int row = 0; row < 3; ++row) {
        for (int column = 0; column < 3; ++column) {
            record.intrinsics[row * 3 + column] = intrinsics.columns[column][row];
        }
    }
    matrix_float4x3 extrinsics = calibration.extrinsicMatrix;
    for (int row = 0; row < 3; ++row) {
        for (int column = 0; column < 4; ++column) {
            record.extrinsics[row * 4 + column] = extrinsics.columns[column][row];
        }
    }
    CGSize reference = calibration.intrinsicMatrixReferenceDimensions;
    record.values[kBxPhotoValueCalibrated] = 1;
    record.values[kBxPhotoValueReferenceWidth] = reference.width;
    record.values[kBxPhotoValueReferenceHeight] = reference.height;
    record.values[kBxPhotoValuePixelSize] = calibration.pixelSize;
    record.values[kBxPhotoValueDistortionCenterX] = calibration.lensDistortionCenter.x;
    record.values[kBxPhotoValueDistortionCenterY] = calibration.lensDistortionCenter.y;
    NSData* forward = calibration.lensDistortionLookupTable;
    NSData* inverse = calibration.inverseLensDistortionLookupTable;
    const float* forwardValues = static_cast<const float*>(forward.bytes);
    const float* inverseValues = static_cast<const float*>(inverse.bytes);
    record.distortion.assign(forwardValues, forwardValues + forward.length / sizeof(float));
    record.inverseDistortion.assign(inverseValues, inverseValues + inverse.length / sizeof(float));
}

static void
writeDepth(AVDepthData* depth, bool disparity, const std::string& path, BxPhotoRecord& record) {
    OSType type = disparity ? kCVPixelFormatType_DisparityFloat32 : kCVPixelFormatType_DepthFloat32;
    AVDepthData* converted = depth.depthDataType == type ? depth : [depth depthDataByConvertingToDepthDataType:type];
    CVPixelBufferRef map = converted.depthDataMap;
    if (!map) {
        return;
    }
    FILE* file = fopen(path.c_str(), "wb");
    if (!file) {
        return;
    }
    CVPixelBufferLockBaseAddress(map, kCVPixelBufferLock_ReadOnly);
    size_t width = CVPixelBufferGetWidth(map);
    size_t height = CVPixelBufferGetHeight(map);
    size_t stride = CVPixelBufferGetBytesPerRow(map);
    const uint8_t* base = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(map));
    double low = std::numeric_limits<double>::infinity();
    double high = 0;
    bool written = base != nullptr;
    for (size_t row = 0; written && row < height; ++row) {
        const float* line = reinterpret_cast<const float*>(base + row * stride);
        written = fwrite(line, sizeof(float), width, file) == width;
        for (size_t column = 0; column < width; ++column) {
            double value = line[column];
            double meters = disparity ? (value > 0 ? 1.0 / value : 0) : value;
            if (std::isfinite(meters) && meters > 0) {
                low = std::min(low, meters);
                high = std::max(high, meters);
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(map, kCVPixelBufferLock_ReadOnly);
    fclose(file);
    if (!written) {
        unlink(path.c_str());
        return;
    }
    double* values = record.values;
    record.paths[kBxPhotoPathDepth] = path;
    values[kBxPhotoValueDepthWidth] = static_cast<double>(width);
    values[kBxPhotoValueDepthHeight] = static_cast<double>(height);
    values[kBxPhotoValueDepthKind] = disparity ? 1 : 0;
    values[kBxPhotoValueDepthAccuracy] = converted.depthDataAccuracy == AVDepthDataAccuracyAbsolute ? 1 : 0;
    values[kBxPhotoValueDepthFiltered] = converted.depthDataFiltered ? 1 : 0;
    values[kBxPhotoValueDepthQuality] = converted.depthDataQuality == AVDepthDataQualityHigh ? 1 : 0;
    values[kBxPhotoValueDepthMin] = std::isfinite(low) ? low : 0;
    values[kBxPhotoValueDepthMax] = high;
    copyCalibration(converted.cameraCalibrationData, record);
}
#endif

static bool
writeData(NSData* data, const std::string& path) {
    return data && [data writeToFile:[NSString stringWithUTF8String:path.c_str()] options:0 error:nil];
}

static AVCapturePhotoSettings*
makeSettings(const BxPhotoRequest& request, AVCapturePhotoOutput* output, NSURL* movie, bool& keepsProcessed, std::string& extension) {
    NSDictionary* processed = processedFormat(request.codec, output);
    extension = extensionOf(processed);
    keepsProcessed = true;
    AVCapturePhotoSettings* settings = nil;
    bool bracketed = false;
#if TARGET_OS_IPHONE
    OSType raw = rawFormat(request.raw, output);
    keepsProcessed = raw == 0 || (request.flags & kBxPhotoSettingsSaveProcessedWithRaw);
    NSDictionary* format = keepsProcessed ? processed : nil;
    NSUInteger limit = output.maxBracketedCapturePhotoCount;
    if (!request.brackets.empty() && limit > 0) {
        NSMutableArray* exposures = [NSMutableArray array];
        for (double bias : request.brackets) {
            if (exposures.count >= limit) {
                break;
            }
            [exposures addObject:[AVCaptureAutoExposureBracketedStillImageSettings autoExposureSettingsWithExposureTargetBias:static_cast<float>(bias)]];
        }
        settings = [AVCapturePhotoBracketSettings photoBracketSettingsWithRawPixelFormatType:raw processedFormat:format bracketedSettings:exposures];
        bracketed = true;
    } else if (raw) {
        settings = [AVCapturePhotoSettings photoSettingsWithRawPixelFormatType:raw processedFormat:format];
    }
#endif
    if (!settings) {
        settings = [AVCapturePhotoSettings photoSettingsWithFormat:processed];
        keepsProcessed = true;
    }
    if (@available(macOS 13.0, iOS 16.0, *)) {
        settings.maxPhotoDimensions = output.maxPhotoDimensions;
        if (!bracketed) {
            if ([output.supportedFlashModes containsObject:@(request.flash)]) {
                settings.flashMode = static_cast<AVCaptureFlashMode>(request.flash);
            }
            settings.photoQualityPrioritization = std::min(qualityOf(request.quality), output.maxPhotoQualityPrioritization);
        }
    }
#if TARGET_OS_IPHONE
    if (!bracketed && (request.flags & kBxPhotoSettingsDepth) && output.depthDataDeliveryEnabled) {
        settings.depthDataDeliveryEnabled = YES;
        settings.embedsDepthDataInPhoto = YES;
        if ((request.flags & kBxPhotoSettingsPortraitMatte) && output.portraitEffectsMatteDeliveryEnabled) {
            settings.portraitEffectsMatteDeliveryEnabled = YES;
            settings.embedsPortraitEffectsMatteInPhoto = YES;
        }
        NSArray<AVSemanticSegmentationMatteType>* types = matteTypes(request.mattes, output.enabledSemanticSegmentationMatteTypes);
        if (types.count > 0) {
            settings.enabledSemanticSegmentationMatteTypes = types;
            settings.embedsSemanticSegmentationMattesInPhoto = YES;
        }
    }
    if (!bracketed && movie && (request.flags & kBxPhotoSettingsLivePhoto) && output.livePhotoCaptureEnabled) {
        settings.livePhotoMovieFileURL = movie;
    }
    if (request.hasLocation) {
        settings.metadata = @{(__bridge NSString*)kCGImagePropertyGPSDictionary: gpsOf(request)};
    }
    NSArray<AVVideoCodecType>* thumbnails = settings.availableEmbeddedThumbnailPhotoCodecTypes;
    if (thumbnails.count > 0) {
        AVVideoCodecType codec = [thumbnails containsObject:AVVideoCodecTypeJPEG] ? AVVideoCodecTypeJPEG : thumbnails.firstObject;
        settings.embeddedThumbnailPhotoFormat = @{AVVideoCodecKey: codec, AVVideoWidthKey: @320, AVVideoHeightKey: @320};
    }
#else
    (void)movie;
#endif
    return settings;
}

@implementation BxPhotoCaptureDelegate

- (void)captureOutput:(AVCapturePhotoOutput*)output willBeginCaptureForResolvedSettings:(AVCaptureResolvedPhotoSettings*)resolved {
    (void)output;
    record.values[kBxPhotoValueWidth] = resolved.photoDimensions.width;
    record.values[kBxPhotoValueHeight] = resolved.photoDimensions.height;
#if TARGET_OS_IPHONE
    record.values[kBxPhotoValueRawWidth] = resolved.rawPhotoDimensions.width;
    record.values[kBxPhotoValueRawHeight] = resolved.rawPhotoDimensions.height;
#endif
}

- (void)captureOutput:(AVCapturePhotoOutput*)output willCapturePhotoForResolvedSettings:(AVCaptureResolvedPhotoSettings*)resolved {
    (void)output;
    (void)resolved;
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (owner) {
        postPhase(*owner, kBxPhotoPhaseWillCapture, record.id);
    }
}

- (void)captureOutput:(AVCapturePhotoOutput*)output didCapturePhotoForResolvedSettings:(AVCaptureResolvedPhotoSettings*)resolved {
    (void)output;
    (void)resolved;
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (owner) {
        postPhase(*owner, kBxPhotoPhaseCaptured, record.id);
    }
}

- (void)cleanupFiles {
    cleanupRecordFiles(record);
#if TARGET_OS_IPHONE
    if (!liveMoviePath.empty()) {
        unlink(liveMoviePath.c_str());
        liveMoviePath.clear();
    }
#endif
}

- (void)dealloc {
    if (!delivered) {
        [self cleanupFiles];
    }
}

- (void)captureOutput:(AVCapturePhotoOutput*)output didFinishProcessingPhoto:(AVCapturePhoto*)photo error:(NSError*)error {
    (void)output;
    if (error) {
        if (record.error.empty()) {
            record.error = std::string(error.localizedDescription.UTF8String ?: "");
            record.values[kBxPhotoValueErrorCode] = static_cast<double>(error.code);
        }
        return;
    }
    if (!record.error.empty()) {
        return;
    }
    bool raw = false;
    bool bracketed = false;
#if TARGET_OS_IPHONE
    raw = photo.isRawPhoto;
    bracketed = photo.bracketSettings != nil;
#endif
    sequence += 1;
    int32_t slot = raw ? kBxPhotoPathRaw : kBxPhotoPathProcessed;
    bool keepInSlot = record.paths[slot].empty();
    bool keepInBrackets = bracketed && (!raw || !keepsProcessed);
    if (keepInSlot || keepInBrackets) {
        std::string path = stem + "-" + std::to_string(sequence) + (raw ? ".dng" : extension);
        if (writeData(photo.fileDataRepresentation, path)) {
            if (keepInSlot) {
                record.paths[slot] = path;
            }
            if (keepInBrackets) {
                record.brackets.push_back(path);
            }
            if (!summarized && (!raw || !keepsProcessed)) {
                summarized = true;
                summarize(path, record);
            }
        }
    }
#if TARGET_OS_IPHONE
    if (!measured && photo.depthData) {
        measured = true;
        writeDepth(photo.depthData, disparity, stem + "-depth.f32", record);
    }
    if (photo.portraitEffectsMatte) {
        record.values[kBxPhotoValuePortraitMatte] = 1;
    }
    record.values[kBxPhotoValueMattes] = static_cast<double>(static_cast<int32_t>(record.values[kBxPhotoValueMattes]) | deliveredMattes(photo, mattes));
#endif
    if (record.values[kBxPhotoValueTime] <= 0) {
        record.values[kBxPhotoValueTime] = CMTimeGetSeconds(photo.timestamp) * 1e9;
    }
}

#if TARGET_OS_IPHONE
- (void)captureOutput:(AVCapturePhotoOutput*)output didFinishCapturingDeferredPhotoProxy:(AVCaptureDeferredPhotoProxy*)proxy error:(NSError*)error {
    (void)output;
    if (error) {
        if (record.error.empty()) {
            record.error = std::string(error.localizedDescription.UTF8String ?: "");
            record.values[kBxPhotoValueErrorCode] = static_cast<double>(error.code);
        }
        return;
    }
    if (!record.error.empty()) {
        return;
    }
    std::string path = stem + "-proxy" + extension;
    if (proxy && writeData(proxy.fileDataRepresentation, path)) {
        record.paths[kBxPhotoPathProxy] = path;
        if (!summarized) {
            summarized = true;
            summarize(path, record);
        }
        record.values[kBxPhotoValueTime] = CMTimeGetSeconds(proxy.timestamp) * 1e9;
    }
}

- (void)captureOutput:(AVCapturePhotoOutput*)output
    didFinishProcessingLivePhotoToMovieFileAtURL:(NSURL*)url
                                        duration:(CMTime)duration
                                photoDisplayTime:(CMTime)display
                                resolvedSettings:(AVCaptureResolvedPhotoSettings*)resolved
                                           error:(NSError*)error {
    (void)output;
    (void)resolved;
    if (!error && record.error.empty() && url.fileURL) {
        record.paths[kBxPhotoPathLiveVideo] = std::string(url.fileSystemRepresentation);
        record.values[kBxPhotoValueLiveDuration] = CMTimeGetSeconds(duration);
        record.values[kBxPhotoValueLivePhotoTime] = CMTimeGetSeconds(display);
    } else if (url.fileURL) {
        unlink(url.fileSystemRepresentation);
    }
}
#endif

- (void)captureOutput:(AVCapturePhotoOutput*)output
    didFinishCaptureForResolvedSettings:(AVCaptureResolvedPhotoSettings*)resolved
                                  error:(NSError*)error {
    (void)output;
    (void)resolved;
    if (error && record.error.empty()) {
        record.error = std::string(error.localizedDescription.UTF8String ?: "");
        record.values[kBxPhotoValueErrorCode] = static_cast<double>(error.code);
    }
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (!owner) {
        [self cleanupFiles];
        delivered = true;
        return;
    }
    BxCameraPhoto& photo = bxCameraPhotoOf(*owner);
    {
        std::lock_guard<std::mutex> guard(photo.lock);
        [photo.captures removeObject:self];
    }
    if (bxCameraIsClosing(*owner)) {
        [self cleanupFiles];
        photo.busy.fetch_sub(1, std::memory_order_acq_rel);
        delivered = true;
        return;
    }
    if (!record.error.empty()) {
        [self cleanupFiles];
    }
    delivered = true;
    finishRecord(*owner, std::move(record));
}

@end

@implementation BxPhotoReadinessDelegate

- (void)readinessCoordinator:(AVCapturePhotoOutputReadinessCoordinator*)coordinator
    captureReadinessDidChange:(AVCapturePhotoOutputCaptureReadiness)readiness {
    (void)coordinator;
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    bxCameraPhotoOf(*owner).readiness.store(static_cast<int32_t>(readiness), std::memory_order_release);
    noteReadiness(*owner);
}

@end

static void
orientConnection(BxCameraPhoto& photo) {
#if TARGET_OS_IPHONE
    AVCaptureDeviceRotationCoordinator* rotation = photo.rotation;
    AVCaptureConnection* connection = [photo.output connectionWithMediaType:AVMediaTypeVideo];
    if (rotation && connection) {
        CGFloat angle = rotation.videoRotationAngleForHorizonLevelCapture;
        if ([connection isVideoRotationAngleSupported:angle]) {
            connection.videoRotationAngle = angle;
        }
    }
#else
    (void)photo;
#endif
}

static void captureSynthetic(const std::shared_ptr<BxCameraState>& owner, const BxPhotoRequest& request, const BxPhotoConfig& config);

static void
capture(const std::shared_ptr<BxCameraState>& owner, const BxPhotoRequest& request) {
    BxCameraState& state = *owner;
    BxCameraPhoto& photo = bxCameraPhotoOf(state);
    if (!photo.config.enabled) {
        BxPhotoConfig config = photo.config;
        config.enabled = true;
        updateConfig(owner, config);
    }
    if (bxCameraIsSynthetic(state)) {
        BxPhotoConfig config = photo.config;
        std::shared_ptr<BxCameraState> kept = owner;
        BxPhotoRequest copied = request;
        dispatch_async(photo.work, ^{
            captureSynthetic(kept, copied, config);
        });
        return;
    }
    if (!photo.output || bxCameraStatus(state) != kBxCameraStatusRunning) {
        failRecord(state, request.id, @"The camera is not running", -1);
        return;
    }
    BxPhotoCaptureDelegate* delegate = [BxPhotoCaptureDelegate new];
    delegate->state = owner;
    delegate->record.id = request.id;
    delegate->stem = temporaryStem();
    delegate->sequence = 0;
    delegate->mattes = request.mattes;
    delegate->disparity = (request.flags & kBxPhotoSettingsDisparity) != 0;
    delegate->summarized = false;
    delegate->measured = false;
    delegate->delivered = false;
    NSURL* movie = fileURLOf(delegate->stem + ".mov");
    bool keepsProcessed = true;
    std::string extension;
    AVCapturePhotoSettings* settings = nil;
    @try {
        settings = makeSettings(request, photo.output, movie, keepsProcessed, extension);
        delegate->keepsProcessed = keepsProcessed;
        delegate->extension = extension;
#if TARGET_OS_IPHONE
        if (settings.livePhotoMovieFileURL.fileURL) {
            delegate->liveMoviePath = std::string(settings.livePhotoMovieFileURL.fileSystemRepresentation);
        }
#endif
        orientConnection(photo);
        {
            std::lock_guard<std::mutex> guard(photo.lock);
            [photo.captures addObject:delegate];
        }
        if (@available(macOS 14.0, iOS 17.0, *)) {
            AVCapturePhotoOutputReadinessCoordinator* coordinator = photo.coordinator;
            [coordinator startTrackingCaptureRequestUsingPhotoSettings:settings];
        }
        [photo.output capturePhotoWithSettings:settings delegate:delegate];
    } @catch (NSException* exception) {
        {
            std::lock_guard<std::mutex> guard(photo.lock);
            [photo.captures removeObject:delegate];
        }
        if (@available(macOS 14.0, iOS 17.0, *)) {
            AVCapturePhotoOutputReadinessCoordinator* coordinator = photo.coordinator;
            if (settings) {
                [coordinator stopTrackingCaptureRequestUsingPhotoSettingsUniqueID:settings.uniqueID];
            }
        }
        [delegate cleanupFiles];
        delegate->delivered = true;
        failRecord(state, request.id, exception.reason ?: @"The photo settings are not supported", -2);
    }
}

static int32_t
exifOrientation(int32_t angle) {
    switch (((angle % 360) + 360) % 360) {
        case 90:
            return 6;
        case 180:
            return 3;
        case 270:
            return 8;
        default:
            return 1;
    }
}

static CGAffineTransform
uprightTransform(int32_t orientation, double width, double height) {
    switch (orientation) {
        case 6:
            return CGAffineTransformMake(0, 1, -1, 0, height, 0);
        case 8:
            return CGAffineTransformMake(0, -1, 1, 0, 0, width);
        case 3:
            return CGAffineTransformMake(-1, 0, 0, -1, width, height);
        default:
            return CGAffineTransformIdentity;
    }
}

static void
fillShade(CGContextRef context, double red, double green, double blue, double gain, CGRect rect) {
    CGContextSetRGBFillColor(context, std::min(1.0, red * gain), std::min(1.0, green * gain), std::min(1.0, blue * gain), 1);
    CGContextFillRect(context, rect);
}

static CGImageRef
drawStill(int32_t width, int32_t height, int32_t orientation, double gain) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(nullptr, width, height, 8, 0, space, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!context) {
        return nullptr;
    }
    bool sideways = orientation == 6 || orientation == 8;
    double uprightWidth = sideways ? height : width;
    double uprightHeight = sideways ? width : height;
    CGContextConcatCTM(context, uprightTransform(orientation, uprightWidth, uprightHeight));
    static const double bars[7][3] = {
        {0.75, 0.75, 0.75},
        {0.75, 0.75, 0.0},
        {0.0, 0.75, 0.75},
        {0.0, 0.75, 0.0},
        {0.75, 0.0, 0.75},
        {0.75, 0.0, 0.0},
        {0.0, 0.0, 0.75},
    };
    double band = uprightHeight / 3;
    double barWidth = uprightWidth / 7;
    for (int index = 0; index < 7; ++index) {
        fillShade(context, bars[index][0], bars[index][1], bars[index][2], gain, CGRectMake(index * barWidth, band, barWidth + 1, uprightHeight - band));
    }
    int32_t steps = 16;
    for (int32_t step = 0; step < steps; ++step) {
        double level = static_cast<double>(step) / (steps - 1);
        fillShade(context, level, level, level, gain, CGRectMake(step * uprightWidth / steps, 0, uprightWidth / steps + 1, band));
    }
    double radius = std::min(uprightWidth, uprightHeight) * 0.2;
    CGContextSetRGBFillColor(context, std::min(1.0, 0.95 * gain), std::min(1.0, 0.55 * gain), std::min(1.0, 0.2 * gain), 1);
    CGContextFillEllipseInRect(context, CGRectMake(uprightWidth / 2 - radius, uprightHeight / 2 - radius, radius * 2, radius * 2));
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return image;
}

static bool
writeStill(
    CGImageRef image,
    const std::string& stem,
    CFStringRef type,
    const char* extension,
    NSDictionary* properties,
    std::string& path
) {
    std::string candidate = stem + extension;
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)fileURLOf(candidate), type, 1, nullptr);
    if (!destination) {
        return false;
    }
    CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef)properties);
    bool written = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    if (written) {
        path = candidate;
    } else {
        unlink(candidate.c_str());
    }
    return written;
}

static NSDictionary*
stillProperties(const BxSyntheticLens& lens, const BxPhotoRequest& request, int32_t orientation, double gain, bool lossy) {
    NSMutableDictionary* properties = [NSMutableDictionary dictionary];
    properties[(__bridge NSString*)kCGImagePropertyOrientation] = @(orientation);
    properties[(__bridge NSString*)kCGImageDestinationEmbedThumbnail] = @YES;
    if (lossy) {
        properties[(__bridge NSString*)kCGImageDestinationLossyCompressionQuality] = @0.9;
    }
    properties[(__bridge NSString*)kCGImagePropertyExifDictionary] = @{
        (__bridge NSString*)kCGImagePropertyExifISOSpeedRatings: @[@100],
        (__bridge NSString*)kCGImagePropertyExifExposureTime: @(gain / 60.0),
        (__bridge NSString*)kCGImagePropertyExifFNumber: @(lens.aperture),
        (__bridge NSString*)kCGImagePropertyExifFocalLength: @(lens.focalLength),
        (__bridge NSString*)kCGImagePropertyExifFocalLenIn35mmFilm: @(lens.focalLength35),
        (__bridge NSString*)kCGImagePropertyExifFlash: @(request.flash == 1 ? 1 : 0),
        (__bridge NSString*)kCGImagePropertyExifLensModel: [NSString stringWithUTF8String:lens.lens],
    };
    if (request.hasLocation) {
        properties[(__bridge NSString*)kCGImagePropertyGPSDictionary] = gpsOf(request);
    }
    return properties;
}

static double
syntheticFocal(const BxSyntheticLens& lens) {
    return (lens.width / 2.0) / std::tan(lens.fieldOfView * M_PI / 360.0);
}

static void
syntheticCalibration(const BxSyntheticLens& lens, BxPhotoRecord& record) {
    double focal = syntheticFocal(lens);
    double centerX = lens.width / 2.0;
    double centerY = lens.height / 2.0;
    double intrinsics[9] = {focal, 0, centerX, 0, focal, centerY, 0, 0, 1};
    std::copy(intrinsics, intrinsics + 9, record.intrinsics);
    double extrinsics[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
    std::copy(extrinsics, extrinsics + 12, record.extrinsics);
    record.values[kBxPhotoValueCalibrated] = 1;
    record.values[kBxPhotoValueReferenceWidth] = lens.width;
    record.values[kBxPhotoValueReferenceHeight] = lens.height;
    record.values[kBxPhotoValuePixelSize] = lens.focalLength / focal;
    record.values[kBxPhotoValueDistortionCenterX] = centerX;
    record.values[kBxPhotoValueDistortionCenterY] = centerY;
    record.distortion.clear();
    record.inverseDistortion.clear();
    for (int32_t index = 0; index < kBxSyntheticDistortionCount; ++index) {
        double radius = static_cast<double>(index) / (kBxSyntheticDistortionCount - 1);
        double magnification = 0.015 * radius * radius;
        record.distortion.push_back(static_cast<float>(magnification));
        record.inverseDistortion.push_back(static_cast<float>(-magnification / (1 + magnification)));
    }
}

static void
syntheticDepth(const BxSyntheticLens& lens, int32_t width, int32_t height, bool disparity, const std::string& path, BxPhotoRecord& record) {
    int32_t depthWidth = std::max(2, std::min(640, width / 2));
    int32_t depthHeight = std::max(2, static_cast<int32_t>(std::lround(static_cast<double>(depthWidth) * height / width)));
    std::vector<float> values(static_cast<size_t>(depthWidth) * static_cast<size_t>(depthHeight));
    double radius = depthHeight * 0.2;
    double low = std::numeric_limits<double>::infinity();
    double high = 0;
    for (int32_t row = 0; row < depthHeight; ++row) {
        for (int32_t column = 0; column < depthWidth; ++column) {
            double dx = column + 0.5 - depthWidth / 2.0;
            double dy = row + 0.5 - depthHeight / 2.0;
            double meters = std::sqrt(dx * dx + dy * dy) <= radius ? 0.75 : 3.5 - 2.5 * (row + 0.5) / depthHeight;
            low = std::min(low, meters);
            high = std::max(high, meters);
            values[static_cast<size_t>(row) * depthWidth + column] = static_cast<float>(disparity ? 1.0 / meters : meters);
        }
    }
    FILE* file = fopen(path.c_str(), "wb");
    if (!file) {
        return;
    }
    bool written = fwrite(values.data(), sizeof(float), values.size(), file) == values.size();
    fclose(file);
    if (!written) {
        unlink(path.c_str());
        return;
    }
    record.paths[kBxPhotoPathDepth] = path;
    record.values[kBxPhotoValueDepthWidth] = depthWidth;
    record.values[kBxPhotoValueDepthHeight] = depthHeight;
    record.values[kBxPhotoValueDepthKind] = disparity ? 1 : 0;
    record.values[kBxPhotoValueDepthAccuracy] = 1;
    record.values[kBxPhotoValueDepthFiltered] = 1;
    record.values[kBxPhotoValueDepthQuality] = 1;
    record.values[kBxPhotoValueDepthMin] = low;
    record.values[kBxPhotoValueDepthMax] = high;
    syntheticCalibration(lens, record);
}

static void
captureSynthetic(const std::shared_ptr<BxCameraState>& owner, const BxPhotoRequest& request, const BxPhotoConfig& config) {
    BxCameraState& state = *owner;
    if (bxCameraIsClosing(state) || bxCameraStatus(state) != kBxCameraStatusRunning) {
        failRecord(state, request.id, @"The camera is not running", -1);
        return;
    }
    postPhase(state, kBxPhotoPhaseWillCapture, request.id);
    const BxSyntheticLens& lens = bxCameraIsFront(state) ? kBxSyntheticFrontLens : kBxSyntheticBackLens;
    int32_t width = lens.width;
    int32_t height = lens.height;
    if (config.maxWidth > 0 && config.maxHeight > 0 && areaOf(config.maxWidth, config.maxHeight) < areaOf(width, height)) {
        width = std::max(config.maxWidth, config.maxHeight);
        height = std::min(config.maxWidth, config.maxHeight);
    }
    int32_t orientation = exifOrientation(bxCameraAngle(state));
    postPhase(state, kBxPhotoPhaseCaptured, request.id);
    BxPhotoRecord record;
    record.id = request.id;
    std::string stem = temporaryStem();
    bool raw = request.raw != kBxPhotoRawNone;
    bool keepsProcessed = !raw || (request.flags & kBxPhotoSettingsSaveProcessedWithRaw);
    std::vector<double> biases = request.brackets;
    bool bracketed = !biases.empty();
    if (!bracketed) {
        biases.push_back(0);
    }
    if (biases.size() > static_cast<size_t>(kBxSyntheticBracketLimit)) {
        biases.resize(kBxSyntheticBracketLimit);
    }
    for (size_t index = 0; index < biases.size(); ++index) {
        double gain = std::pow(2.0, biases[index]) * (request.flash == 1 ? 1.2 : 1.0);
        CGImageRef image = drawStill(width, height, orientation, gain);
        if (!image) {
            continue;
        }
        std::string suffix = bracketed ? "-" + std::to_string(index + 1) : std::string();
        std::string path;
        if (keepsProcessed) {
            NSDictionary* properties = stillProperties(lens, request, orientation, gain, true);
            bool written = request.codec == kBxPhotoCodecHEIF && writeStill(image, stem + suffix, CFSTR("public.heic"), ".heic", properties, path);
            if (!written) {
                written = writeStill(image, stem + suffix, CFSTR("public.jpeg"), ".jpg", properties, path);
            }
            if (written) {
                if (record.paths[kBxPhotoPathProcessed].empty()) {
                    record.paths[kBxPhotoPathProcessed] = path;
                }
                if (bracketed) {
                    record.brackets.push_back(path);
                }
            }
        }
        if (raw && (record.paths[kBxPhotoPathRaw].empty() || (bracketed && !keepsProcessed))) {
            std::string rawPath;
            NSDictionary* properties = stillProperties(lens, request, orientation, gain, false);
            if (writeStill(image, stem + suffix + "-raw", CFSTR("public.png"), ".png", properties, rawPath)) {
                if (record.paths[kBxPhotoPathRaw].empty()) {
                    record.paths[kBxPhotoPathRaw] = rawPath;
                }
                if (bracketed && !keepsProcessed) {
                    record.brackets.push_back(rawPath);
                }
            }
        }
        CGImageRelease(image);
    }
    record.values[kBxPhotoValueWidth] = width;
    record.values[kBxPhotoValueHeight] = height;
    if (raw) {
        record.values[kBxPhotoValueRawWidth] = width;
        record.values[kBxPhotoValueRawHeight] = height;
    }
    std::string summary = !record.paths[kBxPhotoPathProcessed].empty() ? record.paths[kBxPhotoPathProcessed] : record.paths[kBxPhotoPathRaw];
    if (!summary.empty()) {
        summarize(summary, record);
    }
    record.values[kBxPhotoValueTime] = static_cast<double>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    if (!bracketed && (config.flags & kBxPhotoConfigDepth) && (request.flags & kBxPhotoSettingsDepth)) {
        syntheticDepth(lens, width, height, (request.flags & kBxPhotoSettingsDisparity) != 0, stem + "-depth.f32", record);
    }
    if (summary.empty()) {
        record.error = "The synthetic photo could not be written";
        record.values[kBxPhotoValueErrorCode] = -3;
    }
    if (bxCameraIsClosing(state)) {
        cleanupRecordFiles(record);
        bxCameraPhotoOf(state).busy.fetch_sub(1, std::memory_order_acq_rel);
        return;
    }
    if (!record.error.empty()) {
        cleanupRecordFiles(record);
    }
    finishRecord(state, std::move(record));
}

extern "C" void
brixCameraSessionConfigurePhotos(void* session, bool enabled, int32_t maxWidth, int32_t maxHeight, int32_t flags, int32_t quality) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return;
    }
    BxPhotoConfig config;
    config.enabled = enabled;
    config.maxWidth = maxWidth;
    config.maxHeight = maxHeight;
    config.flags = flags;
    config.quality = quality;
    dispatch_async(bxCameraSessionQueue(*owner), ^{
        if (!bxCameraIsClosing(*owner)) {
            updateConfig(owner, config);
        }
    });
}

extern "C" int32_t
brixCameraSessionGetReadiness(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner || bxCameraStatus(*owner) != kBxCameraStatusRunning) {
        return kBxPhotoReadinessNotRunning;
    }
    BxCameraPhoto& photo = bxCameraPhotoOf(*owner);
    if (!bxCameraIsSynthetic(*owner) && photo.coordinated.load(std::memory_order_acquire)) {
        return photo.readiness.load(std::memory_order_acquire);
    }
    return photo.busy.load(std::memory_order_acquire) > 0 ? kBxPhotoReadinessMomentarily : kBxPhotoReadinessReady;
}

extern "C" void*
brixCameraPhotoSettingsCreate(int32_t codec, int32_t raw, int32_t flash, int32_t quality, int32_t flags, int32_t mattes) {
    BxPhotoRequest* request = new BxPhotoRequest();
    request->codec = codec;
    request->raw = raw;
    request->flash = flash;
    request->quality = quality;
    request->flags = flags;
    request->mattes = mattes;
    return request;
}

extern "C" void
brixCameraPhotoSettingsRelease(void* settings) {
    delete static_cast<BxPhotoRequest*>(settings);
}

extern "C" void
brixCameraPhotoSettingsAddBracket(void* settings, double bias) {
    if (settings) {
        static_cast<BxPhotoRequest*>(settings)->brackets.push_back(bias);
    }
}

extern "C" void
brixCameraPhotoSettingsSetLocation(
    void* settings,
    double latitude,
    double longitude,
    bool hasAltitude,
    double altitude,
    bool hasHeading,
    double heading,
    bool hasTime,
    int64_t seconds
) {
    BxPhotoRequest* request = static_cast<BxPhotoRequest*>(settings);
    if (!request) {
        return;
    }
    request->hasLocation = true;
    request->latitude = latitude;
    request->longitude = longitude;
    request->hasAltitude = hasAltitude;
    request->altitude = altitude;
    request->hasHeading = hasHeading;
    request->heading = heading;
    request->hasTime = hasTime;
    request->seconds = seconds;
}

extern "C" int64_t
brixCameraSessionTakePhoto(void* session, void* settings) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner || !settings || bxCameraIsClosing(*owner)) {
        return 0;
    }
    BxCameraPhoto& photo = bxCameraPhotoOf(*owner);
    BxPhotoRequest request = *static_cast<BxPhotoRequest*>(settings);
    request.id = photo.nextId.fetch_add(1, std::memory_order_acq_rel) + 1;
    photo.busy.fetch_add(1, std::memory_order_acq_rel);
    noteReadiness(*owner);
    dispatch_async(bxCameraSessionQueue(*owner), ^{
        if (bxCameraIsClosing(*owner)) {
            failRecord(*owner, request.id, @"The camera session closed", -1);
            return;
        }
        capture(owner, request);
    });
    return request.id;
}

extern "C" bool
brixCameraSessionNextPhotoEvent(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return false;
    }
    BxCameraPhoto& photo = bxCameraPhotoOf(*owner);
    std::lock_guard<std::mutex> guard(photo.lock);
    if (photo.events.empty()) {
        return false;
    }
    photo.current = std::move(photo.events.front());
    photo.events.pop_front();
    return true;
}

static const BxPhotoRecord*
currentOf(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? &bxCameraPhotoOf(*owner).current : nullptr;
}

extern "C" int32_t
brixCameraSessionGetPhotoPhase(void* session) {
    const BxPhotoRecord* record = currentOf(session);
    return record ? record->phase : 0;
}

extern "C" int64_t
brixCameraSessionGetPhotoId(void* session) {
    const BxPhotoRecord* record = currentOf(session);
    return record ? record->id : 0;
}

extern "C" double
brixCameraSessionGetPhotoValue(void* session, int32_t key) {
    const BxPhotoRecord* record = currentOf(session);
    return record && key >= 0 && key < kBxPhotoValueCount ? record->values[key] : 0;
}

extern "C" const char*
brixCameraSessionGetPhotoPath(void* session, int32_t which) {
    const BxPhotoRecord* record = currentOf(session);
    return record && which >= 0 && which < kBxPhotoPathCount ? record->paths[which].c_str() : "";
}

extern "C" int32_t
brixCameraSessionGetPhotoBracketCount(void* session) {
    const BxPhotoRecord* record = currentOf(session);
    return record ? static_cast<int32_t>(record->brackets.size()) : 0;
}

extern "C" const char*
brixCameraSessionGetPhotoBracketPath(void* session, int32_t index) {
    const BxPhotoRecord* record = currentOf(session);
    if (!record || index < 0 || static_cast<size_t>(index) >= record->brackets.size()) {
        return "";
    }
    return record->brackets[static_cast<size_t>(index)].c_str();
}

extern "C" const char*
brixCameraSessionGetPhotoLens(void* session) {
    const BxPhotoRecord* record = currentOf(session);
    return record ? record->lens.c_str() : "";
}

extern "C" const char*
brixCameraSessionGetPhotoError(void* session) {
    const BxPhotoRecord* record = currentOf(session);
    return record ? record->error.c_str() : "";
}

extern "C" double
brixCameraSessionGetPhotoIntrinsic(void* session, int32_t index) {
    const BxPhotoRecord* record = currentOf(session);
    return record && index >= 0 && index < 9 ? record->intrinsics[index] : 0;
}

extern "C" double
brixCameraSessionGetPhotoExtrinsic(void* session, int32_t index) {
    const BxPhotoRecord* record = currentOf(session);
    return record && index >= 0 && index < 12 ? record->extrinsics[index] : 0;
}

extern "C" int32_t
brixCameraSessionGetPhotoDistortionCount(void* session, bool inverse) {
    const BxPhotoRecord* record = currentOf(session);
    if (!record) {
        return 0;
    }
    return static_cast<int32_t>((inverse ? record->inverseDistortion : record->distortion).size());
}

extern "C" double
brixCameraSessionGetPhotoDistortion(void* session, bool inverse, int32_t index) {
    const BxPhotoRecord* record = currentOf(session);
    if (!record) {
        return 0;
    }
    const std::vector<float>& table = inverse ? record->inverseDistortion : record->distortion;
    return index >= 0 && static_cast<size_t>(index) < table.size() ? table[static_cast<size_t>(index)] : 0;
}

extern "C" int64_t
brixCameraPhotoReadDepth(const char* path, float* values, int64_t count) {
    if (!path || !values || count <= 0) {
        return 0;
    }
    FILE* file = fopen(path, "rb");
    if (!file) {
        return -1;
    }
    size_t read = fread(values, sizeof(float), static_cast<size_t>(count), file);
    fclose(file);
    return static_cast<int64_t>(read);
}

#if TARGET_OS_IPHONE
static UIView*
hostViewOf(CALayer* layer) {
    for (CALayer* current = layer; current; current = current.superlayer) {
        id delegate = current.delegate;
        if ([delegate isKindOfClass:UIView.class]) {
            return static_cast<UIView*>(delegate);
        }
    }
    return nil;
}

static void
postShutter(const std::weak_ptr<BxCameraState>& weak, int32_t button, AVCaptureEvent* event) {
    std::shared_ptr<BxCameraState> owner = weak.lock();
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    int32_t phase = kBxShutterCancelled;
    if (event.phase == AVCaptureEventPhaseBegan) {
        phase = kBxShutterBegan;
    } else if (event.phase == AVCaptureEventPhaseEnded) {
        phase = kBxShutterEnded;
    }
    bxCameraPost(*owner, kBxCameraEventShutter, button * 16 + phase);
}

static void bindShutter(const std::shared_ptr<BxCameraState>& owner, CALayer* layer, bool enabled);

static void
bindShutterOnceHosted(const std::shared_ptr<BxCameraState>& owner, CALayer* layer) {
    std::weak_ptr<BxCameraState> kept = owner;
    __weak CALayer* awaited = layer;
    bxCameraPhotoOf(*owner).hostObserver =
        [NSNotificationCenter.defaultCenter addObserverForName:UISceneDidActivateNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(NSNotification*) {
            std::shared_ptr<BxCameraState> current = kept.lock();
            if (current && !bxCameraIsClosing(*current)) {
                bindShutter(current, awaited, true);
            }
        }];
}

static void
bindShutter(const std::shared_ptr<BxCameraState>& owner, CALayer* layer, bool enabled) {
    BxCameraPhoto& photo = bxCameraPhotoOf(*owner);
    if (photo.hostObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:photo.hostObserver];
        photo.hostObserver = nil;
    }
    UIView* host = layer ? hostViewOf(layer) : nil;
    AVCaptureEventInteraction* interaction = photo.interaction;
    if (interaction && interaction.view && interaction.view != host) {
        [interaction.view removeInteraction:interaction];
    }
    if (!host) {
        photo.interaction = nil;
        if (layer && enabled) {
            bindShutterOnceHosted(owner, layer);
        }
        return;
    }
    if (!interaction && !enabled) {
        return;
    }
    if (!interaction) {
        std::weak_ptr<BxCameraState> kept = owner;
        interaction = [[AVCaptureEventInteraction alloc]
            initWithPrimaryEventHandler:^(AVCaptureEvent* event) {
                postShutter(kept, kBxShutterPrimary, event);
            }
            secondaryEventHandler:^(AVCaptureEvent* event) {
                postShutter(kept, kBxShutterSecondary, event);
            }];
        photo.interaction = interaction;
    }
    if (interaction.view != host) {
        [host addInteraction:interaction];
    }
    interaction.enabled = enabled;
}
#endif

extern "C" void
brixCameraSessionSetHardwareShutter(void* session, void* layer, bool enabled) {
#if TARGET_OS_IPHONE
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return;
    }
    CALayer* given = (__bridge CALayer*)layer;
    if (NSThread.isMainThread) {
        bindShutter(owner, given, enabled);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        bindShutter(owner, given, enabled);
    });
#else
    (void)session;
    (void)layer;
    (void)enabled;
#endif
}
