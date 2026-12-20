#include "BxCameraInternal.h"
#include "BxCameraRecorder.h"
#include "include/BxCamera.h"
#include "include/BxCameraRecorder.h"
#include "BxMedia/BxMedia.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <VideoToolbox/VideoToolbox.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#include <dispatch/dispatch.h>
#include <errno.h>
#include <os/lock.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <deque>
#include <mutex>
#include <string>
#include <vector>

static const float kBxMeterFloor = -160.0f;
static const double kBxMeterRate = 15.0;
static const int64_t kBxProgressStep = 100000000;
static const int32_t kBxSyntheticRate = 48000;
static const double kBxSyntheticTone = 440.0;
static const int64_t kBxSyntheticSpan = 12000;
static const int32_t kBxTimingStack = 8;
static const int32_t kBxAudioBufferLimit = 8;

struct BxRecordingRequest {
    std::string path;
    int32_t codec = kBxMovieCodecHEVC;
    int32_t color = kBxCameraColorAutomatic;
    int32_t fileType = kBxMovieFileMOV;
    double fragment = 1;
    bool located = false;
    double latitude = 0;
    double longitude = 0;
    double altitude = 0;
};

struct BxRecorderError {
    int32_t kind = 0;
    std::string message;
};

struct BxAudioBuffers {
    AudioBufferList list;
    AudioBuffer extra[kBxAudioBufferLimit - 1];
};

@interface BxRecorderOutput : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate> {
@public
    std::weak_ptr<BxCameraRecorder> recorder;
}
@end

#if TARGET_OS_IPHONE
struct BxBackgroundHold {
    std::mutex lock;
    UIBackgroundTaskIdentifier identifier = UIBackgroundTaskInvalid;
    bool released = false;
};

static void
endBackgroundHold(const std::shared_ptr<BxBackgroundHold>& hold) {
    if (!hold) {
        return;
    }
    UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
    {
        std::lock_guard<std::mutex> guard(hold->lock);
        hold->released = true;
        task = hold->identifier;
        hold->identifier = UIBackgroundTaskInvalid;
    }
    if (task == UIBackgroundTaskInvalid) {
        return;
    }
    if (NSThread.isMainThread) {
        [UIApplication.sharedApplication endBackgroundTask:task];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication.sharedApplication endBackgroundTask:task];
    });
}
#endif

struct BxCameraRecorder : std::enable_shared_from_this<BxCameraRecorder> {
    dispatch_queue_t sessionQueue = nil;
    dispatch_queue_t movieQueue = nil;
    dispatch_queue_t audioQueue = nil;

    bool enabled = false;
    bool audio = false;
    bool dual = false;
    int32_t stabilization = kBxMovieStabilizationInherit;
    int32_t sessionStabilization = kBxCameraStabilizationOff;
    int32_t microphoneProblem = 0;
    bool requestingMicrophone = false;
    bool holdsRecordPolicy = false;
    bool previewSized = false;
    __weak AVCaptureSession* session = nil;
    __weak AVCaptureVideoDataOutput* viewfinder = nil;
    __weak AVCaptureDevice* device = nil;
    AVCaptureDeviceInput* microphone = nil;
    AVCaptureAudioDataOutput* audioOutput = nil;
    AVCaptureVideoDataOutput* movieOutput = nil;
    BxRecorderOutput* delegate = nil;
    id resignObserver = nil;

    std::atomic<bool> dualActive{false};
    std::atomic<bool> syntheticAudio{false};
    std::atomic<int32_t> angle{0};

    std::mutex writerLock;
    AVAssetWriter* writer = nil;
    AVAssetWriterInput* videoInput = nil;
    AVAssetWriterInput* audioInput = nil;
    AVCaptureVideoDataOutput* videoSource = nil;
    AVCaptureAudioDataOutput* audioSource = nil;
    CMFormatDescriptionRef audioFormat = nullptr;
    BxRecordingRequest request;
    std::string tempPath;
#if TARGET_OS_IPHONE
    std::shared_ptr<BxBackgroundHold> backgroundHold;
#endif
    bool wantsAudio = false;
    bool resumePending = false;
    CMTime sessionStart = kCMTimeInvalid;
    CMTime lastVideo = kCMTimeInvalid;
    CMTime lastAdjusted = kCMTimeInvalid;
    CMTime lastAudio = kCMTimeInvalid;
    CMTime frameDuration = kCMTimeInvalid;
    CMTime offset = kCMTimeZero;
    int64_t progressMark = 0;
    std::vector<int> waiters;

    std::atomic<const void*> audioFormatKey{nullptr};
    std::atomic<int32_t> state{kBxRecordingIdle};
    std::atomic<int64_t> duration{0};
    std::atomic<uint64_t> dropped{0};

    os_unfair_lock meterLock = OS_UNFAIR_LOCK_INIT;
    float windowPeak = 0;
    double windowSquares = 0;
    int64_t windowSamples = 0;
    int64_t windowFrames = 0;
    std::atomic<float> peak{kBxMeterFloor};
    std::atomic<float> rms{kBxMeterFloor};
    std::atomic<int32_t> channels{0};
    std::atomic<uint64_t> meterSerial{0};

    CMFormatDescriptionRef syntheticVideoFormat = nullptr;
    CMAudioFormatDescriptionRef syntheticAudioFormat = nullptr;
    int64_t syntheticAnchor = -1;
    int64_t syntheticCursor = 0;
    double syntheticPhase = 0;
    std::vector<float> syntheticSamples;

    BxCameraChangePipe changes;
    std::mutex errorLock;
    std::deque<BxRecorderError> errors;
    BxRecorderError current;

    ~BxCameraRecorder() {
#if TARGET_OS_IPHONE
        endBackgroundHold(backgroundHold);
        backgroundHold.reset();
#endif
        if (!tempPath.empty()) {
            unlink(tempPath.c_str());
            tempPath.clear();
        }
        if (resignObserver) {
            [NSNotificationCenter.defaultCenter removeObserver:resignObserver];
        }
        if (audioFormat) {
            CFRelease(audioFormat);
        }
        if (syntheticVideoFormat) {
            CFRelease(syntheticVideoFormat);
        }
        if (syntheticAudioFormat) {
            CFRelease(syntheticAudioFormat);
        }
        for (int waiter : waiters) {
            close(waiter);
        }
    }
};

static void
report(BxCameraRecorder& recorder, int32_t kind, NSString* message) {
    {
        std::lock_guard<std::mutex> guard(recorder.errorLock);
        BxRecorderError error;
        error.kind = kind;
        error.message = message.UTF8String ?: "";
        recorder.errors.push_back(std::move(error));
    }
    recorder.changes.notify(kBxRecorderChangeError);
}

static void
setState(BxCameraRecorder& recorder, int32_t state) {
    if (recorder.state.exchange(state, std::memory_order_acq_rel) != state) {
        recorder.changes.notify(kBxRecorderChangeState);
    }
}

#if TARGET_OS_IPHONE
static void
attempt(void (^work)(void)) {
    @try {
        work();
    } @catch (NSException* exception) {
        (void)exception;
    }
}
#endif

static void
releaseWaiters(BxCameraRecorder& recorder) {
    for (int waiter : recorder.waiters) {
        uint8_t signal = 1;
        ssize_t written = write(waiter, &signal, 1);
        (void)written;
        close(waiter);
    }
    recorder.waiters.clear();
}

static void
holdBackground(BxCameraRecorder& recorder) {
#if TARGET_OS_IPHONE
    std::shared_ptr<BxBackgroundHold> previous = std::move(recorder.backgroundHold);
    if (previous) {
        endBackgroundHold(previous);
    }
    std::shared_ptr<BxBackgroundHold> hold = std::make_shared<BxBackgroundHold>();
    recorder.backgroundHold = hold;
    dispatch_async(dispatch_get_main_queue(), ^{
        {
            std::lock_guard<std::mutex> guard(hold->lock);
            if (hold->released) {
                return;
            }
        }
        UIBackgroundTaskIdentifier task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"brix.camera.recording"
                                                                                     expirationHandler:^{
            endBackgroundHold(hold);
        }];
        if (task == UIBackgroundTaskInvalid) {
            return;
        }
        bool shouldEnd = false;
        {
            std::lock_guard<std::mutex> guard(hold->lock);
            if (hold->released) {
                shouldEnd = true;
            } else {
                hold->identifier = task;
            }
        }
        if (shouldEnd) {
            [UIApplication.sharedApplication endBackgroundTask:task];
        }
    });
#else
    (void)recorder;
#endif
}

static void
releaseBackground(BxCameraRecorder& recorder) {
#if TARGET_OS_IPHONE
    std::shared_ptr<BxBackgroundHold> hold = std::move(recorder.backgroundHold);
    endBackgroundHold(hold);
#else
    (void)recorder;
#endif
}

static float
decibels(double level) {
    if (!(level > 0)) {
        return kBxMeterFloor;
    }
    return std::max(kBxMeterFloor, static_cast<float>(20.0 * std::log10(level)));
}

static void
resetMeter(BxCameraRecorder& recorder) {
    os_unfair_lock_lock(&recorder.meterLock);
    recorder.windowPeak = 0;
    recorder.windowSquares = 0;
    recorder.windowSamples = 0;
    recorder.windowFrames = 0;
    recorder.peak.store(kBxMeterFloor, std::memory_order_relaxed);
    recorder.rms.store(kBxMeterFloor, std::memory_order_relaxed);
    recorder.channels.store(0, std::memory_order_relaxed);
    recorder.meterSerial.fetch_add(1, std::memory_order_release);
    os_unfair_lock_unlock(&recorder.meterLock);
    recorder.changes.notify(kBxRecorderChangeMeter);
}

static void
accumulateMeter(BxCameraRecorder& recorder, float peak, double squares, int64_t samples, int64_t frames, double rate, int32_t channels) {
    os_unfair_lock_lock(&recorder.meterLock);
    recorder.windowPeak = std::max(recorder.windowPeak, peak);
    recorder.windowSquares += squares;
    recorder.windowSamples += samples;
    recorder.windowFrames += frames;
    bool publish = recorder.windowFrames >= static_cast<int64_t>(rate / kBxMeterRate);
    if (publish) {
        double mean = recorder.windowSamples > 0 ? recorder.windowSquares / recorder.windowSamples : 0;
        recorder.peak.store(decibels(recorder.windowPeak), std::memory_order_relaxed);
        recorder.rms.store(decibels(std::sqrt(mean)), std::memory_order_relaxed);
        recorder.channels.store(channels, std::memory_order_relaxed);
        recorder.meterSerial.fetch_add(1, std::memory_order_release);
        recorder.windowPeak = 0;
        recorder.windowSquares = 0;
        recorder.windowSamples = 0;
        recorder.windowFrames = 0;
    }
    os_unfair_lock_unlock(&recorder.meterLock);
    if (publish) {
        recorder.changes.notify(kBxRecorderChangeMeter);
    }
}

template <typename Sample>
static void
measureSamples(const Sample* data, size_t count, double scale, float& peak, double& squares) {
    for (size_t index = 0; index < count; ++index) {
        double value = static_cast<double>(data[index]) * scale;
        double magnitude = std::fabs(value);
        if (magnitude > peak) {
            peak = static_cast<float>(magnitude);
        }
        squares += value * value;
    }
}

static bool
measureBuffers(const AudioBufferList& list, const AudioStreamBasicDescription& format, float& peak, double& squares, int64_t& samples) {
    if (format.mFormatID != kAudioFormatLinearPCM || (format.mFormatFlags & kAudioFormatFlagIsBigEndian)) {
        return false;
    }
    bool floating = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    uint32_t bits = format.mBitsPerChannel;
    uint32_t fraction = (format.mFormatFlags & kLinearPCMFormatFlagsSampleFractionMask) >> kLinearPCMFormatFlagsSampleFractionShift;
    for (UInt32 index = 0; index < list.mNumberBuffers; ++index) {
        const AudioBuffer& buffer = list.mBuffers[index];
        if (!buffer.mData) {
            continue;
        }
        if (floating && bits == 32) {
            size_t count = buffer.mDataByteSize / sizeof(float);
            measureSamples(static_cast<const float*>(buffer.mData), count, 1.0, peak, squares);
            samples += static_cast<int64_t>(count);
        } else if (floating && bits == 64) {
            size_t count = buffer.mDataByteSize / sizeof(double);
            measureSamples(static_cast<const double*>(buffer.mData), count, 1.0, peak, squares);
            samples += static_cast<int64_t>(count);
        } else if (!floating && bits == 16) {
            size_t count = buffer.mDataByteSize / sizeof(int16_t);
            measureSamples(static_cast<const int16_t*>(buffer.mData), count, 1.0 / 32768.0, peak, squares);
            samples += static_cast<int64_t>(count);
        } else if (!floating && bits == 32) {
            size_t count = buffer.mDataByteSize / sizeof(int32_t);
            double scale = fraction > 0 ? 1.0 / static_cast<double>(1u << std::min(fraction, 30u)) : 1.0 / 2147483648.0;
            measureSamples(static_cast<const int32_t*>(buffer.mData), count, scale, peak, squares);
            samples += static_cast<int64_t>(count);
        } else if (!floating && bits == 24 && (format.mFormatFlags & kAudioFormatFlagIsPacked)) {
            const uint8_t* bytes = static_cast<const uint8_t*>(buffer.mData);
            size_t count = buffer.mDataByteSize / 3;
            for (size_t sample = 0; sample < count; ++sample) {
                int32_t value = static_cast<int32_t>(static_cast<uint32_t>(bytes[sample * 3]) << 8 |
                    static_cast<uint32_t>(bytes[sample * 3 + 1]) << 16 | static_cast<uint32_t>(bytes[sample * 3 + 2]) << 24);
                double level = (value >> 8) / 8388608.0;
                peak = std::max(peak, static_cast<float>(std::fabs(level)));
                squares += level * level;
            }
            samples += static_cast<int64_t>(count);
        } else {
            return false;
        }
    }
    return true;
}

static void
noteAudioFormat(BxCameraRecorder& recorder, CMFormatDescriptionRef format) {
    if (!format || recorder.audioFormatKey.load(std::memory_order_acquire) == format) {
        return;
    }
    std::lock_guard<std::mutex> guard(recorder.writerLock);
    CFRetain(format);
    if (recorder.audioFormat) {
        CFRelease(recorder.audioFormat);
    }
    recorder.audioFormat = format;
    recorder.audioFormatKey.store(format, std::memory_order_release);
}

static AVVideoCodecType
codecType(int32_t codec) {
    switch (codec) {
        case kBxMovieCodecH264:
            return AVVideoCodecTypeH264;
        case kBxMovieCodecProRes422:
            return AVVideoCodecTypeAppleProRes422;
        case kBxMovieCodecProRes422HQ:
            return AVVideoCodecTypeAppleProRes422HQ;
        case kBxMovieCodecProRes422LT:
            return AVVideoCodecTypeAppleProRes422LT;
        case kBxMovieCodecProRes422Proxy:
            return AVVideoCodecTypeAppleProRes422Proxy;
        default:
            return AVVideoCodecTypeHEVC;
    }
}

static bool
isProRes(int32_t codec) {
    return codec >= kBxMovieCodecProRes422 && codec <= kBxMovieCodecProRes422Proxy;
}

static bool
isWideRange(int32_t color) {
    return color == kBxCameraColorHLG || color == kBxCameraColorAppleLog;
}

static bool
isTenBitPixel(OSType pixel) {
    switch (pixel) {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange:
        case kCVPixelFormatType_422YpCbCr10BiPlanarFullRange:
            return true;
        default:
            return false;
    }
}

static NSDictionary*
colorProperties(int32_t color) {
    switch (color) {
        case kBxCameraColorSRGB:
            return @{
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            };
        case kBxCameraColorDisplayP3:
            return @{
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            };
        case kBxCameraColorHLG:
            return @{
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            };
        default:
            return nil;
    }
}

static NSDictionary*
videoSettings(BxCameraRecorder& recorder, CMFormatDescriptionRef format, AVFileType type, bool synthetic, NSString** problem) {
    const BxRecordingRequest& request = recorder.request;
    if (isProRes(request.codec) && request.fileType == kBxMovieFileMP4) {
        *problem = @"ProRes movies need the QuickTime movie file type";
        return nil;
    }
    if (request.codec == kBxMovieCodecH264 && isWideRange(request.color)) {
        *problem = @"HLG and Apple Log movies need HEVC or ProRes";
        return nil;
    }
    if (request.color == kBxCameraColorAppleLog && !CMFormatDescriptionGetExtension(format, kCVImageBufferLogTransferFunctionKey)) {
        *problem = @"Apple Log movies need a camera session whose color space is Apple Log";
        return nil;
    }
    AVVideoCodecType codec = codecType(request.codec);
    CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(format);
    OSType pixel = CMFormatDescriptionGetMediaSubType(format);
    AVCaptureVideoDataOutput* source = synthetic ? nil : recorder.videoSource;
    NSMutableDictionary* settings = nil;
    if (source) {
        NSArray<AVVideoCodecType>* codecs = [source availableVideoCodecTypesForAssetWriterWithOutputFileType:type];
        if (codecs.count > 0 && ![codecs containsObject:codec]) {
            *problem = [NSString stringWithFormat:@"This camera can't record %@ movies", codec];
            return nil;
        }
        settings = [[source recommendedVideoSettingsForVideoCodecType:codec assetWriterOutputFileType:type] mutableCopy];
    }
    if (!settings) {
        settings = [NSMutableDictionary dictionary];
        settings[AVVideoCodecKey] = codec;
        if (!isProRes(request.codec)) {
            double density = request.codec == kBxMovieCodecH264 ? 0.2 : 0.12;
            settings[AVVideoCompressionPropertiesKey] = @{
                AVVideoAverageBitRateKey: @(std::llround(static_cast<double>(dimensions.width) * dimensions.height * 30.0 * density)),
                AVVideoExpectedSourceFrameRateKey: @30,
                AVVideoMaxKeyFrameIntervalDurationKey: @1,
            };
        }
    }
    settings[AVVideoCodecKey] = codec;
    settings[AVVideoWidthKey] = @(dimensions.width);
    settings[AVVideoHeightKey] = @(dimensions.height);
    if (request.codec == kBxMovieCodecHEVC && (isTenBitPixel(pixel) || isWideRange(request.color))) {
        NSMutableDictionary* compression = [settings[AVVideoCompressionPropertiesKey] mutableCopy] ?: [NSMutableDictionary dictionary];
        compression[AVVideoProfileLevelKey] = (__bridge NSString*)kVTProfileLevel_HEVC_Main10_AutoLevel;
        settings[AVVideoCompressionPropertiesKey] = compression;
    }
    NSDictionary* color = colorProperties(request.color);
    if (color) {
        settings[AVVideoColorPropertiesKey] = color;
    }
    return settings;
}

static NSDictionary*
audioSettings(BxCameraRecorder& recorder, AVFileType type, bool synthetic) {
    AVCaptureAudioDataOutput* source = synthetic ? nil : recorder.audioSource;
    NSDictionary* recommended = source ? [source recommendedAudioSettingsForAssetWriterWithOutputFileType:type] : nil;
    if (recommended) {
        return recommended;
    }
    double rate = kBxSyntheticRate;
    uint32_t count = 1;
    const AudioStreamBasicDescription* description =
        recorder.audioFormat ? CMAudioFormatDescriptionGetStreamBasicDescription(recorder.audioFormat) : nullptr;
    if (description && description->mSampleRate > 0) {
        rate = description->mSampleRate;
        count = std::max(1u, std::min(2u, static_cast<uint32_t>(description->mChannelsPerFrame)));
    }
    return @{
        AVFormatIDKey: @(kAudioFormatMPEG4AAC),
        AVSampleRateKey: @(rate),
        AVNumberOfChannelsKey: @(count),
        AVEncoderBitRateKey: @(count * 96000),
    };
}

static NSArray<AVMetadataItem*>*
locationMetadata(const BxRecordingRequest& request) {
    AVMutableMetadataItem* item = [AVMutableMetadataItem metadataItem];
    if (request.fileType == kBxMovieFileMP4) {
        item.identifier = AVMetadataIdentifierQuickTimeUserDataLocationISO6709;
    } else {
        item.identifier = AVMetadataIdentifierQuickTimeMetadataLocationISO6709;
        item.dataType = (__bridge NSString*)kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709;
    }
    item.value = [NSString stringWithFormat:@"%+08.4f%+09.4f%+.3f/", request.latitude, request.longitude, request.altitude];
    return @[item];
}

static bool
validateRecordingPath(const std::string& path, NSString** problem) {
    if (path.empty()) {
        *problem = @"The recording path is empty";
        return false;
    }
    if (path.back() == '/') {
        *problem = @"The recording path must name a file, not a directory";
        return false;
    }
    NSString* text = [NSString stringWithUTF8String:path.c_str()];
    if (!text || text.length == 0) {
        *problem = @"The recording path is not valid UTF-8";
        return false;
    }
    struct stat info;
    if (lstat(path.c_str(), &info) == 0) {
        if (S_ISDIR(info.st_mode)) {
            *problem = @"The recording path is a directory";
            return false;
        }
        if (S_ISLNK(info.st_mode)) {
            struct stat target;
            if (stat(path.c_str(), &target) == 0) {
                if (S_ISDIR(target.st_mode)) {
                    *problem = @"The recording path is a directory";
                    return false;
                }
                if (!S_ISREG(target.st_mode)) {
                    *problem = @"The recording path is not a regular file";
                    return false;
                }
            }
        } else if (!S_ISREG(info.st_mode)) {
            *problem = @"The recording path is not a regular file";
            return false;
        }
    } else if (errno != ENOENT) {
        *problem = [NSString stringWithFormat:@"The recording path is not accessible: %s", strerror(errno)];
        return false;
    }
    NSString* parent = [text stringByDeletingLastPathComponent];
    if (parent.length == 0) {
        parent = @".";
    }
    struct stat parentInfo;
    if (stat(parent.fileSystemRepresentation, &parentInfo) != 0) {
        *problem = @"The recording directory does not exist";
        return false;
    }
    if (!S_ISDIR(parentInfo.st_mode)) {
        *problem = @"The recording parent path is not a directory";
        return false;
    }
    return true;
}

static void
failRecording(BxCameraRecorder& recorder, int32_t kind, NSString* message) {
    AVAssetWriter* writer = recorder.writer;
    recorder.writer = nil;
    recorder.videoInput = nil;
    recorder.audioInput = nil;
    if (writer && writer.status == AVAssetWriterStatusWriting) {
        [writer cancelWriting];
    }
    if (!recorder.tempPath.empty()) {
        unlink(recorder.tempPath.c_str());
        recorder.tempPath.clear();
    }
    setState(recorder, kBxRecordingFailed);
    report(recorder, kind, message ?: @"The recording failed");
    releaseWaiters(recorder);
    releaseBackground(recorder);
}

static void
failWriter(BxCameraRecorder& recorder) {
    NSError* error = recorder.writer.error;
    failRecording(recorder, kBxMovieErrorWriter, error.localizedDescription ?: @"The movie writer failed");
}

static bool
prepareWriter(BxCameraRecorder& recorder, CMSampleBufferRef sample, bool synthetic, int32_t angle) {
    const BxRecordingRequest& request = recorder.request;
    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
    if (!format) {
        return false;
    }
    NSString* problem = nil;
    if (!validateRecordingPath(request.path, &problem)) {
        failRecording(recorder, kBxMovieErrorWriter, problem);
        return false;
    }
    AVFileType type = request.fileType == kBxMovieFileMP4 ? AVFileTypeMPEG4 : AVFileTypeQuickTimeMovie;
    NSDictionary* settings = videoSettings(recorder, format, type, synthetic, &problem);
    if (!settings) {
        failRecording(recorder, kBxMovieErrorUnsupported, problem);
        return false;
    }
    NSString* destination = [NSString stringWithUTF8String:request.path.c_str()];
    NSString* parent = [destination stringByDeletingLastPathComponent];
    if (parent.length == 0) {
        parent = @".";
    }
    NSString* suffix = request.fileType == kBxMovieFileMP4 ? @".mp4" : @".mov";
    NSString* tempName = [NSString stringWithFormat:@".brix-recording-%@%@", NSUUID.UUID.UUIDString, suffix];
    NSURL* tempURL = [[NSURL fileURLWithPath:parent isDirectory:YES] URLByAppendingPathComponent:tempName];
    const char* tempRaw = tempURL.fileSystemRepresentation;
    if (!tempRaw || !*tempRaw) {
        failRecording(recorder, kBxMovieErrorWriter, @"Could not create a temporary recording path");
        return false;
    }
    std::string tempPath(tempRaw);
    NSError* failure = nil;
    AVAssetWriter* writer = [[AVAssetWriter alloc] initWithURL:tempURL fileType:type error:&failure];
    if (!writer) {
        failRecording(recorder, kBxMovieErrorWriter, failure.localizedDescription);
        return false;
    }
    if (request.fragment > 0) {
        writer.movieFragmentInterval = CMTimeMakeWithSeconds(request.fragment, 1000);
    }
    if (request.located) {
        writer.metadata = locationMetadata(request);
    }
    if (![writer canApplyOutputSettings:settings forMediaType:AVMediaTypeVideo]) {
        failRecording(recorder, kBxMovieErrorUnsupported, @"The movie writer can't encode these settings");
        return false;
    }
    AVAssetWriterInput* video = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeVideo outputSettings:settings sourceFormatHint:format];
    video.expectsMediaDataInRealTime = YES;
    video.transform = CGAffineTransformMakeRotation(angle * M_PI / 180.0);
    if (![writer canAddInput:video]) {
        failRecording(recorder, kBxMovieErrorUnsupported, @"The movie writer can't take this video");
        return false;
    }
    [writer addInput:video];
    AVAssetWriterInput* sound = nil;
    if (recorder.wantsAudio) {
        NSDictionary* soundSettings = audioSettings(recorder, type, synthetic);
        if ([writer canApplyOutputSettings:soundSettings forMediaType:AVMediaTypeAudio]) {
            sound = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeAudio outputSettings:soundSettings sourceFormatHint:recorder.audioFormat];
            sound.expectsMediaDataInRealTime = YES;
            if ([writer canAddInput:sound]) {
                [writer addInput:sound];
            } else {
                sound = nil;
            }
        }
    }
    if (![writer startWriting]) {
        unlink(tempPath.c_str());
        failRecording(recorder, kBxMovieErrorWriter, writer.error.localizedDescription);
        return false;
    }
    recorder.writer = writer;
    recorder.videoInput = video;
    recorder.audioInput = sound;
    recorder.tempPath = std::move(tempPath);
    return true;
}

static bool
appendShifted(AVAssetWriterInput* input, CMSampleBufferRef sample, CMTime offset) {
    if (CMTimeCompare(offset, kCMTimeZero) == 0) {
        return [input appendSampleBuffer:sample];
    }
    CMItemCount count = 0;
    if (CMSampleBufferGetSampleTimingInfoArray(sample, 0, nullptr, &count) != noErr || count <= 0) {
        return true;
    }
    CMSampleTimingInfo stack[kBxTimingStack];
    std::vector<CMSampleTimingInfo> heap;
    CMSampleTimingInfo* timing = stack;
    if (count > kBxTimingStack) {
        heap.resize(static_cast<size_t>(count));
        timing = heap.data();
    }
    if (CMSampleBufferGetSampleTimingInfoArray(sample, count, timing, &count) != noErr) {
        return true;
    }
    for (CMItemCount index = 0; index < count; ++index) {
        if (CMTIME_IS_VALID(timing[index].presentationTimeStamp)) {
            timing[index].presentationTimeStamp = CMTimeSubtract(timing[index].presentationTimeStamp, offset);
        }
        if (CMTIME_IS_VALID(timing[index].decodeTimeStamp)) {
            timing[index].decodeTimeStamp = CMTimeSubtract(timing[index].decodeTimeStamp, offset);
        }
    }
    CMSampleBufferRef shifted = nullptr;
    if (CMSampleBufferCreateCopyWithNewTiming(kCFAllocatorDefault, sample, count, timing, &shifted) != noErr || !shifted) {
        return true;
    }
    BOOL appended = [input appendSampleBuffer:shifted];
    CFRelease(shifted);
    return appended;
}

static void
trackDuration(BxCameraRecorder& recorder) {
    CMTime span = CMTimeAdd(CMTimeSubtract(recorder.lastAdjusted, recorder.sessionStart), recorder.frameDuration);
    int64_t nanoseconds = CMTimeConvertScale(span, 1000000000, kCMTimeRoundingMethod_Default).value;
    recorder.duration.store(nanoseconds, std::memory_order_release);
    int64_t mark = nanoseconds / kBxProgressStep;
    if (mark != recorder.progressMark) {
        recorder.progressMark = mark;
        recorder.changes.notify(kBxRecorderChangeProgress);
    }
}

static void
countDropped(BxCameraRecorder& recorder) {
    if (recorder.state.load(std::memory_order_acquire) == kBxRecordingActive) {
        recorder.dropped.fetch_add(1, std::memory_order_relaxed);
        recorder.changes.notify(kBxRecorderChangeProgress);
    }
}

static void
appendVideo(BxCameraRecorder& recorder, CMSampleBufferRef sample, bool synthetic, int32_t angle) {
    int32_t state = recorder.state.load(std::memory_order_acquire);
    if (state != kBxRecordingStarting && state != kBxRecordingActive) {
        return;
    }
    CMTime time = CMSampleBufferGetPresentationTimeStamp(sample);
    if (!CMTIME_IS_NUMERIC(time)) {
        return;
    }
    std::lock_guard<std::mutex> guard(recorder.writerLock);
    state = recorder.state.load(std::memory_order_acquire);
    if (state == kBxRecordingStarting) {
        if (!prepareWriter(recorder, sample, synthetic, angle)) {
            return;
        }
        [recorder.writer startSessionAtSourceTime:time];
        recorder.sessionStart = time;
        setState(recorder, kBxRecordingActive);
    } else if (state != kBxRecordingActive) {
        return;
    }
    if (CMTIME_IS_VALID(recorder.lastVideo)) {
        CMTime step = CMTimeSubtract(time, recorder.lastVideo);
        if (recorder.resumePending) {
            CMTime gap = CMTimeSubtract(step, recorder.frameDuration);
            if (CMTimeCompare(gap, kCMTimeZero) > 0) {
                recorder.offset = CMTimeAdd(recorder.offset, gap);
            }
        } else if (CMTimeCompare(step, kCMTimeZero) > 0 && CMTimeGetSeconds(step) < 0.5) {
            recorder.frameDuration = step;
        }
    }
    recorder.resumePending = false;
    recorder.lastVideo = time;
    CMTime adjusted = CMTimeSubtract(time, recorder.offset);
    if (CMTIME_IS_VALID(recorder.lastAdjusted) && CMTimeCompare(adjusted, recorder.lastAdjusted) <= 0) {
        return;
    }
    AVAssetWriterInput* input = recorder.videoInput;
    if (!input.readyForMoreMediaData) {
        recorder.dropped.fetch_add(1, std::memory_order_relaxed);
        recorder.changes.notify(kBxRecorderChangeProgress);
        return;
    }
    if (!appendShifted(input, sample, recorder.offset)) {
        failWriter(recorder);
        return;
    }
    recorder.lastAdjusted = adjusted;
    trackDuration(recorder);
}

static void
appendAudio(BxCameraRecorder& recorder, CMSampleBufferRef sample) {
    if (recorder.state.load(std::memory_order_acquire) != kBxRecordingActive) {
        return;
    }
    CMTime time = CMSampleBufferGetPresentationTimeStamp(sample);
    if (!CMTIME_IS_NUMERIC(time)) {
        return;
    }
    std::lock_guard<std::mutex> guard(recorder.writerLock);
    AVAssetWriterInput* input = recorder.audioInput;
    if (recorder.state.load(std::memory_order_acquire) != kBxRecordingActive || !input || recorder.resumePending ||
            !CMTIME_IS_VALID(recorder.lastAdjusted)) {
        return;
    }
    CMTime adjusted = CMTimeSubtract(time, recorder.offset);
    if (CMTimeCompare(adjusted, recorder.sessionStart) < 0) {
        return;
    }
    if (CMTIME_IS_VALID(recorder.lastAudio) && CMTimeCompare(adjusted, recorder.lastAudio) <= 0) {
        return;
    }
    if (!input.readyForMoreMediaData) {
        return;
    }
    if (!appendShifted(input, sample, recorder.offset)) {
        failWriter(recorder);
        return;
    }
    recorder.lastAudio = adjusted;
}

static void
receiveAudio(BxCameraRecorder& recorder, CMSampleBufferRef sample) {
    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
    noteAudioFormat(recorder, format);
    const AudioStreamBasicDescription* description = format ? CMAudioFormatDescriptionGetStreamBasicDescription(format) : nullptr;
    if (description) {
        BxAudioBuffers buffers;
        CMBlockBufferRef block = nullptr;
        OSStatus status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sample, nullptr, &buffers.list, sizeof(buffers), nullptr, nullptr, 0, &block);
        if (status == noErr) {
            float peak = 0;
            double squares = 0;
            int64_t samples = 0;
            if (measureBuffers(buffers.list, *description, peak, squares, samples)) {
                accumulateMeter(recorder, peak, squares, samples, CMSampleBufferGetNumSamples(sample),
                                description->mSampleRate, static_cast<int32_t>(description->mChannelsPerFrame));
            }
        }
        if (block) {
            CFRelease(block);
        }
    }
    appendAudio(recorder, sample);
}

static void
generateSyntheticAudio(BxCameraRecorder& recorder, int64_t nanoseconds) {
    if (!recorder.syntheticAudioFormat) {
        AudioStreamBasicDescription description = {};
        description.mSampleRate = kBxSyntheticRate;
        description.mFormatID = kAudioFormatLinearPCM;
        description.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
        description.mBytesPerPacket = sizeof(float);
        description.mFramesPerPacket = 1;
        description.mBytesPerFrame = sizeof(float);
        description.mChannelsPerFrame = 1;
        description.mBitsPerChannel = 32;
        if (CMAudioFormatDescriptionCreate(kCFAllocatorDefault, &description, 0, nullptr, 0, nullptr, nullptr,
                                           &recorder.syntheticAudioFormat) != noErr) {
            recorder.syntheticAudioFormat = nullptr;
            return;
        }
        recorder.syntheticSamples.assign(static_cast<size_t>(kBxSyntheticSpan), 0.0f);
    }
    noteAudioFormat(recorder, recorder.syntheticAudioFormat);
    if (recorder.syntheticAnchor < 0 || nanoseconds < recorder.syntheticAnchor) {
        recorder.syntheticAnchor = nanoseconds;
        recorder.syntheticCursor = 0;
        return;
    }
    int64_t target = static_cast<int64_t>(std::floor((nanoseconds - recorder.syntheticAnchor) * (kBxSyntheticRate / 1e9)));
    int64_t count = target - recorder.syntheticCursor;
    if (count <= 0) {
        return;
    }
    if (count > kBxSyntheticSpan) {
        recorder.syntheticAnchor = nanoseconds;
        recorder.syntheticCursor = 0;
        return;
    }
    float* data = recorder.syntheticSamples.data();
    double step = 2 * M_PI * kBxSyntheticTone / kBxSyntheticRate;
    float peak = 0;
    double squares = 0;
    for (int64_t index = 0; index < count; ++index) {
        double seconds = static_cast<double>(recorder.syntheticCursor + index) / kBxSyntheticRate;
        double level = 0.5 * (0.55 + 0.45 * std::sin(2 * M_PI * 0.6 * seconds));
        double value = level * std::sin(recorder.syntheticPhase);
        recorder.syntheticPhase = std::fmod(recorder.syntheticPhase + step, 2 * M_PI);
        data[index] = static_cast<float>(value);
        peak = std::max(peak, static_cast<float>(std::fabs(value)));
        squares += value * value;
    }
    accumulateMeter(recorder, peak, squares, count, count, kBxSyntheticRate, 1);
    CMTime time = CMTimeAdd(CMTimeMake(recorder.syntheticAnchor, 1000000000), CMTimeMake(recorder.syntheticCursor, kBxSyntheticRate));
    recorder.syntheticCursor += count;
    if (recorder.state.load(std::memory_order_acquire) != kBxRecordingActive) {
        return;
    }
    size_t bytes = static_cast<size_t>(count) * sizeof(float);
    CMBlockBufferRef block = nullptr;
    if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, nullptr, bytes, kCFAllocatorDefault, nullptr, 0, bytes,
                                           kCMBlockBufferAssureMemoryNowFlag, &block) != noErr || !block) {
        return;
    }
    CMSampleBufferRef sample = nullptr;
    if (CMBlockBufferReplaceDataBytes(data, block, 0, bytes) == noErr &&
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(kCFAllocatorDefault, block, recorder.syntheticAudioFormat,
                                                                 static_cast<CMItemCount>(count), time, nullptr, &sample) == noErr &&
            sample) {
        appendAudio(recorder, sample);
        CFRelease(sample);
    }
    CFRelease(block);
}

static BxRecorderOutput*
delegateOf(BxCameraRecorder& recorder) {
    if (!recorder.delegate) {
        BxRecorderOutput* delegate = [BxRecorderOutput new];
        delegate->recorder = recorder.shared_from_this();
        recorder.delegate = delegate;
    }
    return recorder.delegate;
}

static bool
lacksMicrophoneDescription() {
    NSBundle* bundle = NSBundle.mainBundle;
    if (![bundle.bundlePath.pathExtension isEqualToString:@"app"]) {
        return false;
    }
    return [bundle objectForInfoDictionaryKey:@"NSMicrophoneUsageDescription"] == nil;
}

static void
flagMicrophone(BxCameraRecorder& recorder, int32_t kind, NSString* message) {
    if (recorder.microphoneProblem == kind) {
        return;
    }
    recorder.microphoneProblem = kind;
    report(recorder, kind, message);
}

static void applyCapture(BxCameraRecorder& recorder);

static void
settlePolicy(BxCameraRecorder& recorder) {
#if TARGET_OS_IPHONE
    if (recorder.holdsRecordPolicy && !recorder.microphone) {
        brixAudioSessionRelease(kBxAudioSessionRecord);
        recorder.holdsRecordPolicy = false;
    }
#else
    (void)recorder;
#endif
}

static void
requestMicrophone(BxCameraRecorder& recorder) {
    if (recorder.requestingMicrophone) {
        return;
    }
    recorder.requestingMicrophone = true;
    std::weak_ptr<BxCameraRecorder> weak = recorder.shared_from_this();
    dispatch_queue_t queue = recorder.sessionQueue;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                             completionHandler:^(BOOL granted) {
                                 dispatch_async(queue, ^{
                                     std::shared_ptr<BxCameraRecorder> current = weak.lock();
                                     if (!current) {
                                         return;
                                     }
                                     current->requestingMicrophone = false;
                                     if (granted) {
                                         applyCapture(*current);
                                     } else {
                                         flagMicrophone(*current, kBxMovieErrorMicrophoneDenied, @"Microphone access was denied");
                                     }
                                 });
                             }];
}

static void
detachMicrophone(BxCameraRecorder& recorder, AVCaptureSession* session) {
    bool attached = recorder.microphone || recorder.audioOutput;
    if (recorder.audioOutput) {
        [recorder.audioOutput setSampleBufferDelegate:nil queue:nil];
        [session removeOutput:recorder.audioOutput];
        recorder.audioOutput = nil;
    }
    if (recorder.microphone) {
        [session removeInput:recorder.microphone];
        recorder.microphone = nil;
    }
    {
        std::lock_guard<std::mutex> guard(recorder.writerLock);
        recorder.audioSource = nil;
    }
    if (attached) {
        resetMeter(recorder);
    }
}

static void
attachMicrophone(BxCameraRecorder& recorder, AVCaptureSession* session) {
    if (recorder.microphone) {
        return;
    }
    if (lacksMicrophoneDescription()) {
        flagMicrophone(recorder, kBxMovieErrorMicrophoneUnavailable, @"The app has no microphone usage description");
        return;
    }
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
        case AVAuthorizationStatusNotDetermined:
            requestMicrophone(recorder);
            return;
        case AVAuthorizationStatusDenied:
            flagMicrophone(recorder, kBxMovieErrorMicrophoneDenied, @"Microphone access is denied");
            return;
        case AVAuthorizationStatusRestricted:
            flagMicrophone(recorder, kBxMovieErrorMicrophoneDenied, @"Microphone access is restricted");
            return;
        default:
            break;
    }
    AVCaptureDevice* device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio];
    if (!device) {
        flagMicrophone(recorder, kBxMovieErrorMicrophoneUnavailable, @"No microphone is available");
        return;
    }
#if TARGET_OS_IPHONE
    if (!recorder.holdsRecordPolicy) {
        if (!brixAudioSessionAcquire(kBxAudioSessionRecord)) {
            flagMicrophone(recorder, kBxMovieErrorMicrophoneUnavailable, @(brixAudioSessionGetError()));
            return;
        }
        recorder.holdsRecordPolicy = true;
    }
#endif
    NSError* failure = nil;
    AVCaptureDeviceInput* input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&failure];
    if (!input || ![session canAddInput:input]) {
        flagMicrophone(recorder, kBxMovieErrorMicrophoneUnavailable, failure.localizedDescription ?: @"The microphone could not be opened");
        return;
    }
    [session addInput:input];
    AVCaptureAudioDataOutput* output = [AVCaptureAudioDataOutput new];
    if (![session canAddOutput:output]) {
        [session removeInput:input];
        flagMicrophone(recorder, kBxMovieErrorMicrophoneUnavailable, @"The microphone output could not be added");
        return;
    }
    [session addOutput:output];
    [output setSampleBufferDelegate:delegateOf(recorder) queue:recorder.audioQueue];
    recorder.microphone = input;
    recorder.audioOutput = output;
    recorder.microphoneProblem = 0;
    std::lock_guard<std::mutex> guard(recorder.writerLock);
    recorder.audioSource = output;
}

static void
removeMovieOutput(BxCameraRecorder& recorder, AVCaptureSession* session) {
    if (recorder.movieOutput) {
        [recorder.movieOutput setSampleBufferDelegate:nil queue:nil];
        [session removeOutput:recorder.movieOutput];
        recorder.movieOutput = nil;
    }
}

static void
restoreViewfinder(BxCameraRecorder& recorder, AVCaptureVideoDataOutput* viewfinder) {
#if TARGET_OS_IPHONE
    if (recorder.previewSized && viewfinder) {
        attempt(^{
            viewfinder.deliversPreviewSizedOutputBuffers = NO;
            viewfinder.automaticallyConfiguresOutputBufferDimensions = YES;
        });
    }
#else
    (void)viewfinder;
#endif
    recorder.previewSized = false;
}

static void
applyMovieOutput(BxCameraRecorder& recorder, AVCaptureSession* session, AVCaptureVideoDataOutput* viewfinder) {
#if TARGET_OS_IPHONE
    bool wanted = recorder.enabled && recorder.dual;
    if (!wanted) {
        removeMovieOutput(recorder, session);
    } else if (!recorder.movieOutput) {
        AVCaptureVideoDataOutput* output = [AVCaptureVideoDataOutput new];
        output.alwaysDiscardsLateVideoFrames = NO;
        if ([session canAddOutput:output]) {
            [session addOutput:output];
            [output setSampleBufferDelegate:delegateOf(recorder) queue:recorder.movieQueue];
            recorder.movieOutput = output;
        }
    }
    AVCaptureVideoDataOutput* output = recorder.movieOutput;
    if (output) {
        NSNumber* pixel = viewfinder.videoSettings[(id)kCVPixelBufferPixelFormatTypeKey];
        if (pixel) {
            attempt(^{
                output.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey: pixel};
            });
        }
        AVCaptureConnection* connection = [output connectionWithMediaType:AVMediaTypeVideo];
        if (connection.isVideoMirroringSupported) {
            connection.automaticallyAdjustsVideoMirroring = NO;
            connection.videoMirrored = NO;
        }
        if (connection.isVideoStabilizationSupported) {
            int32_t mode = recorder.stabilization == kBxMovieStabilizationInherit ? recorder.sessionStabilization : recorder.stabilization;
            AVCaptureDevice* device = recorder.device;
            bool supported = mode == kBxCameraStabilizationAuto || mode == kBxCameraStabilizationOff ||
                (device && [device.activeFormat isVideoStabilizationModeSupported:static_cast<AVCaptureVideoStabilizationMode>(mode)]);
            connection.preferredVideoStabilizationMode =
                static_cast<AVCaptureVideoStabilizationMode>(supported ? mode : kBxCameraStabilizationOff);
        }
        if (!recorder.previewSized) {
            attempt(^{
                viewfinder.automaticallyConfiguresOutputBufferDimensions = NO;
                viewfinder.deliversPreviewSizedOutputBuffers = YES;
            });
            recorder.previewSized = true;
        }
    } else {
        restoreViewfinder(recorder, viewfinder);
    }
#else
    (void)session;
#endif
    bool dual = recorder.movieOutput != nil;
    recorder.dualActive.store(dual, std::memory_order_release);
    viewfinder.alwaysDiscardsLateVideoFrames = dual || !recorder.enabled;
    std::lock_guard<std::mutex> guard(recorder.writerLock);
    recorder.videoSource = dual ? recorder.movieOutput : viewfinder;
}

static void
applyCapture(BxCameraRecorder& recorder) {
    AVCaptureSession* session = recorder.session;
    AVCaptureVideoDataOutput* viewfinder = recorder.viewfinder;
    if (!session || !viewfinder) {
        return;
    }
    [session beginConfiguration];
    if (recorder.enabled && recorder.audio) {
        attachMicrophone(recorder, session);
    } else {
        detachMicrophone(recorder, session);
    }
    applyMovieOutput(recorder, session, viewfinder);
    [session commitConfiguration];
    std::shared_ptr<BxCameraRecorder> kept = recorder.shared_from_this();
    dispatch_async(recorder.sessionQueue, ^{
        settlePolicy(*kept);
    });
}

static void
beginRecording(BxCameraRecorder& recorder, const BxRecordingRequest& request) {
    std::lock_guard<std::mutex> guard(recorder.writerLock);
    int32_t state = recorder.state.load(std::memory_order_acquire);
    if (state == kBxRecordingStarting || state == kBxRecordingActive || state == kBxRecordingPaused || state == kBxRecordingFinishing) {
        report(recorder, kBxMovieErrorBusy, @"A recording is already in progress");
        return;
    }
    NSString* problem = nil;
    if (!validateRecordingPath(request.path, &problem)) {
        recorder.request = request;
        recorder.tempPath.clear();
        recorder.duration.store(0, std::memory_order_release);
        recorder.dropped.store(0, std::memory_order_release);
        failRecording(recorder, kBxMovieErrorWriter, problem);
        return;
    }
    recorder.request = request;
    recorder.tempPath.clear();
    recorder.writer = nil;
    recorder.videoInput = nil;
    recorder.audioInput = nil;
    recorder.wantsAudio = recorder.enabled && recorder.audio;
    recorder.resumePending = false;
    recorder.sessionStart = kCMTimeInvalid;
    recorder.lastVideo = kCMTimeInvalid;
    recorder.lastAdjusted = kCMTimeInvalid;
    recorder.lastAudio = kCMTimeInvalid;
    recorder.frameDuration = CMTimeMake(1, 30);
    recorder.offset = kCMTimeZero;
    recorder.progressMark = 0;
    recorder.duration.store(0, std::memory_order_release);
    recorder.dropped.store(0, std::memory_order_release);
    setState(recorder, kBxRecordingStarting);
    recorder.changes.notify(kBxRecorderChangeProgress);
    holdBackground(recorder);
}

static void
completeRecording(BxCameraRecorder& recorder, AVAssetWriter* writer) {
    std::lock_guard<std::mutex> guard(recorder.writerLock);
    if (recorder.writer != writer) {
        return;
    }
    if (writer.status != AVAssetWriterStatusCompleted) {
        failWriter(recorder);
        return;
    }
    NSString* problem = nil;
    if (!validateRecordingPath(recorder.request.path, &problem)) {
        failRecording(recorder, kBxMovieErrorWriter, problem);
        return;
    }
    if (!recorder.tempPath.empty() && rename(recorder.tempPath.c_str(), recorder.request.path.c_str()) != 0) {
        int code = errno;
        failRecording(recorder, kBxMovieErrorWriter,
                      [NSString stringWithFormat:@"The movie could not be saved: %s", strerror(code)]);
        return;
    }
    recorder.tempPath.clear();
    recorder.writer = nil;
    recorder.videoInput = nil;
    recorder.audioInput = nil;
    setState(recorder, kBxRecordingFinished);
    recorder.changes.notify(kBxRecorderChangeProgress);
    releaseWaiters(recorder);
    releaseBackground(recorder);
}

static void
finishRecording(BxCameraRecorder& recorder, int waiter) {
    std::unique_lock<std::mutex> guard(recorder.writerLock);
    if (waiter >= 0) {
        recorder.waiters.push_back(waiter);
    }
    int32_t state = recorder.state.load(std::memory_order_acquire);
    if (state == kBxRecordingFinishing) {
        return;
    }
    if (state == kBxRecordingStarting) {
        failRecording(recorder, kBxMovieErrorNoFrames, @"The recording ended before the camera delivered a frame");
        return;
    }
    if (state != kBxRecordingActive && state != kBxRecordingPaused) {
        releaseWaiters(recorder);
        return;
    }
    AVAssetWriter* writer = recorder.writer;
    if (writer.status != AVAssetWriterStatusWriting) {
        failWriter(recorder);
        return;
    }
    setState(recorder, kBxRecordingFinishing);
    if (CMTIME_IS_VALID(recorder.lastAdjusted)) {
        [writer endSessionAtSourceTime:CMTimeAdd(recorder.lastAdjusted, recorder.frameDuration)];
    }
    guard.unlock();
    std::shared_ptr<BxCameraRecorder> kept = recorder.shared_from_this();
    [writer finishWritingWithCompletionHandler:^{
        completeRecording(*kept, writer);
    }];
}

@implementation BxRecorderOutput

- (void)captureOutput:(AVCaptureOutput*)output
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
           fromConnection:(AVCaptureConnection*)connection {
    (void)connection;
    std::shared_ptr<BxCameraRecorder> owner = recorder.lock();
    if (!owner) {
        return;
    }
    if ([output isKindOfClass:AVCaptureAudioDataOutput.class]) {
        receiveAudio(*owner, sampleBuffer);
        return;
    }
    appendVideo(*owner, sampleBuffer, false, owner->angle.load(std::memory_order_acquire));
}

- (void)captureOutput:(AVCaptureOutput*)output
      didDropSampleBuffer:(CMSampleBufferRef)sampleBuffer
           fromConnection:(AVCaptureConnection*)connection {
    (void)sampleBuffer;
    (void)connection;
    std::shared_ptr<BxCameraRecorder> owner = recorder.lock();
    if (owner && ![output isKindOfClass:AVCaptureAudioDataOutput.class]) {
        countDropped(*owner);
    }
}

@end

std::shared_ptr<BxCameraRecorder>
bxCameraRecorderCreate(dispatch_queue_t sessionQueue) {
    std::shared_ptr<BxCameraRecorder> recorder = std::make_shared<BxCameraRecorder>();
    dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    recorder->sessionQueue = sessionQueue;
    recorder->movieQueue = dispatch_queue_create("brix.camera.movie", attributes);
    recorder->audioQueue = dispatch_queue_create("brix.camera.audio", attributes);
#if TARGET_OS_IPHONE
    std::weak_ptr<BxCameraRecorder> weak = recorder;
    recorder->resignObserver = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
                                                                               object:nil
                                                                                queue:nil
                                                                           usingBlock:^(NSNotification* note) {
                                                                               (void)note;
                                                                               std::shared_ptr<BxCameraRecorder> current = weak.lock();
                                                                               if (current) {
                                                                                   bxCameraRecorderFinish(*current);
                                                                               }
                                                                           }];
#endif
    return recorder;
}

void
bxCameraRecorderConfigure(
    BxCameraRecorder& recorder,
    AVCaptureSession* session,
    AVCaptureVideoDataOutput* viewfinder,
    AVCaptureDevice* device,
    int32_t stabilization
) {
    recorder.session = session;
    recorder.viewfinder = viewfinder;
    recorder.device = device;
    recorder.sessionStabilization = stabilization;
    applyCapture(recorder);
}

void
bxCameraRecorderDetach(BxCameraRecorder& recorder) {
    bxCameraRecorderFinish(recorder);
    AVCaptureSession* session = recorder.session;
    AVCaptureVideoDataOutput* viewfinder = recorder.viewfinder;
    if (session) {
        [session beginConfiguration];
        detachMicrophone(recorder, session);
        removeMovieOutput(recorder, session);
        restoreViewfinder(recorder, viewfinder);
        [session commitConfiguration];
    }
    recorder.microphone = nil;
    recorder.audioOutput = nil;
    recorder.movieOutput = nil;
    recorder.previewSized = false;
    recorder.dualActive.store(false, std::memory_order_release);
    {
        std::lock_guard<std::mutex> guard(recorder.writerLock);
        recorder.videoSource = nil;
        recorder.audioSource = nil;
    }
    recorder.session = nil;
    recorder.viewfinder = nil;
    recorder.device = nil;
    settlePolicy(recorder);
}

void
bxCameraRecorderFinish(BxCameraRecorder& recorder) {
    finishRecording(recorder, -1);
}

void
bxCameraRecorderSetAngle(BxCameraRecorder& recorder, int32_t angle) {
    recorder.angle.store(angle, std::memory_order_release);
}

void
bxCameraRecorderAppendVideo(BxCameraRecorder& recorder, CMSampleBufferRef sample) {
    if (recorder.dualActive.load(std::memory_order_acquire)) {
        return;
    }
    appendVideo(recorder, sample, false, recorder.angle.load(std::memory_order_acquire));
}

void
bxCameraRecorderNoteDropped(BxCameraRecorder& recorder) {
    if (!recorder.dualActive.load(std::memory_order_acquire)) {
        countDropped(recorder);
    }
}

void
bxCameraRecorderAppendSynthetic(BxCameraRecorder& recorder, CVPixelBufferRef buffer, int64_t nanoseconds, int32_t angle) {
    if (recorder.syntheticAudio.load(std::memory_order_acquire)) {
        generateSyntheticAudio(recorder, nanoseconds);
    } else {
        recorder.syntheticAnchor = -1;
    }
    int32_t state = recorder.state.load(std::memory_order_acquire);
    if (state != kBxRecordingStarting && state != kBxRecordingActive) {
        return;
    }
    if (!recorder.syntheticVideoFormat || !CMVideoFormatDescriptionMatchesImageBuffer(recorder.syntheticVideoFormat, buffer)) {
        if (recorder.syntheticVideoFormat) {
            CFRelease(recorder.syntheticVideoFormat);
            recorder.syntheticVideoFormat = nullptr;
        }
        if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, buffer, &recorder.syntheticVideoFormat) != noErr) {
            recorder.syntheticVideoFormat = nullptr;
            return;
        }
    }
    CMSampleTimingInfo timing = {kCMTimeInvalid, CMTimeMake(nanoseconds, 1000000000), kCMTimeInvalid};
    CMSampleBufferRef sample = nullptr;
    if (CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, buffer, recorder.syntheticVideoFormat, &timing, &sample) != noErr ||
            !sample) {
        return;
    }
    appendVideo(recorder, sample, true, angle);
    CFRelease(sample);
}

extern "C" void
brixCameraSessionConfigureMovie(void* session, bool enabled, bool audio, bool dual, int32_t stabilization) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    if (!recorder) {
        return;
    }
    bool hearing = enabled && audio;
    if (recorder->syntheticAudio.exchange(hearing, std::memory_order_acq_rel) && !hearing) {
        resetMeter(*recorder);
    }
    dispatch_async(recorder->sessionQueue, ^{
        recorder->enabled = enabled;
        recorder->audio = audio;
        recorder->dual = dual;
        recorder->stabilization = stabilization;
        if (!hearing) {
            recorder->microphoneProblem = 0;
        }
        applyCapture(*recorder);
    });
}

extern "C" void
brixCameraSessionStartRecording(
    void* session,
    const char* path,
    int32_t codec,
    int32_t color,
    int32_t fileType,
    double fragment,
    bool located,
    double latitude,
    double longitude,
    double altitude
) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    if (!recorder) {
        return;
    }
    BxRecordingRequest request;
    request.path = path ? path : "";
    request.codec = codec;
    request.color = color;
    request.fileType = fileType;
    request.fragment = fragment;
    request.located = located;
    request.latitude = latitude;
    request.longitude = longitude;
    request.altitude = altitude;
    dispatch_async(recorder->sessionQueue, ^{
        beginRecording(*recorder, request);
    });
}

extern "C" int32_t
brixCameraSessionStopRecording(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    int ends[2];
    if (!recorder || !bxCameraOpenPipe(ends)) {
        return -1;
    }
    int waiter = ends[1];
    dispatch_async(recorder->sessionQueue, ^{
        finishRecording(*recorder, waiter);
    });
    return ends[0];
}

extern "C" void
brixCameraSessionPauseRecording(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    if (!recorder) {
        return;
    }
    dispatch_async(recorder->sessionQueue, ^{
        std::lock_guard<std::mutex> guard(recorder->writerLock);
        if (recorder->state.load(std::memory_order_acquire) == kBxRecordingActive) {
            setState(*recorder, kBxRecordingPaused);
        }
    });
}

extern "C" void
brixCameraSessionResumeRecording(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    if (!recorder) {
        return;
    }
    dispatch_async(recorder->sessionQueue, ^{
        std::lock_guard<std::mutex> guard(recorder->writerLock);
        if (recorder->state.load(std::memory_order_acquire) == kBxRecordingPaused) {
            recorder->resumePending = true;
            setState(*recorder, kBxRecordingActive);
        }
    });
}

extern "C" int32_t
brixCameraSessionTakeRecorderDescriptor(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->changes.takeDescriptor() : -1;
}

extern "C" uint32_t
brixCameraSessionTakeRecorderChanges(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->changes.takeChanges() : 0;
}

extern "C" bool
brixCameraSessionNextRecorderError(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    if (!recorder) {
        return false;
    }
    std::lock_guard<std::mutex> guard(recorder->errorLock);
    if (recorder->errors.empty()) {
        return false;
    }
    recorder->current = std::move(recorder->errors.front());
    recorder->errors.pop_front();
    return true;
}

extern "C" int32_t
brixCameraSessionGetRecorderErrorKind(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->current.kind : 0;
}

extern "C" const char*
brixCameraSessionGetRecorderErrorMessage(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->current.message.c_str() : "";
}

extern "C" int32_t
brixCameraSessionGetRecordingState(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->state.load(std::memory_order_acquire) : kBxRecordingIdle;
}

extern "C" int64_t
brixCameraSessionGetRecordingDuration(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->duration.load(std::memory_order_acquire) : 0;
}

extern "C" uint64_t
brixCameraSessionGetRecordingDroppedFrames(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->dropped.load(std::memory_order_acquire) : 0;
}

extern "C" uint64_t
brixCameraSessionPeekAudioMeter(void* session) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    return recorder ? recorder->meterSerial.load(std::memory_order_acquire) : 0;
}

extern "C" double
brixCameraSessionGetAudioMeter(void* session, int32_t key) {
    std::shared_ptr<BxCameraRecorder> recorder = bxCameraRecorderOf(session);
    if (!recorder) {
        return key == kBxAudioMeterChannels ? 0 : kBxMeterFloor;
    }
    switch (key) {
        case kBxAudioMeterPeak:
            return recorder->peak.load(std::memory_order_relaxed);
        case kBxAudioMeterRMS:
            return recorder->rms.load(std::memory_order_relaxed);
        case kBxAudioMeterChannels:
            return recorder->channels.load(std::memory_order_relaxed);
        default:
            return 0;
    }
}
