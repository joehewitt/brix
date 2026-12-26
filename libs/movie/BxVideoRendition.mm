#include "BxMediaRenditionState.h"
#include "BxEvents/BxEventPipe.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <VideoToolbox/VideoToolbox.h>
#include <dispatch/dispatch.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <mutex>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const useconds_t kBxPumpPause = 2000;
static const uint64_t kBxProgressNanoseconds = 100 * NSEC_PER_MSEC;
static const double kBxFrameRateSlack = 1.05;
static const double kBxDefaultSampleRate = 48000;
static const double kBxDiscSampleRate = 44100;
static const int32_t kBxStereoBitRate = 192000;
static const int32_t kBxMonoBitRate = 96000;
static const mode_t kBxPermissionBits = 07777;
static const double kBxFullBitRate = 8000000;
static const double kBxFullBitRatePixels = 1280 * 720;
static const double kBxBitRateGrowth = 0.75;

struct BxVideoRendition : BxRendition {
    int32_t shortEdge = 0;
    int32_t codec = kBxRenditionHEVC;
    int64_t bitRate = 0;
    double keyframeSeconds = 1;
    double maxFrameRate = 0;
    bool keepsHDR = false;

    std::atomic<bool> cancelled{false};
    std::atomic<double> progress{0};
    int signalEnd = -1;
    uint64_t signalled = 0;

    std::mutex lock;
    AVURLAsset* loading = nil;
};

struct BxVideoPlan {
    CGSize decoded = CGSizeZero;
    CGSize shown = CGSizeZero;
    int32_t quarterTurns = 0;
    bool isMirrored = false;
    bool holdsHDR = false;
    bool keepsHDR = false;
    bool dropsEdges = false;
    int64_t stride = 1;
    double frameRate = 0;
    int64_t bitRate = 0;
    NSDictionary* color = nil;

    bool turns() const {
        return quarterTurns != 0 || isMirrored;
    }

    OSType pixelFormat() const {
        return holdsHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    }
};

struct BxFrameTurner {
    VTPixelRotationSessionRef session = nullptr;
    CVPixelBufferPoolRef pool = nullptr;

    ~BxFrameTurner() {
        if (session) {
            VTPixelRotationSessionInvalidate(session);
            CFRelease(session);
        }
        CVPixelBufferPoolRelease(pool);
    }

    bool prepare(const BxVideoPlan& plan) {
        static const CFStringRef rotations[] = {kVTRotation_0, kVTRotation_CW90, kVTRotation_180, kVTRotation_CCW90};
        NSDictionary* attributes = @{
            (NSString*)kCVPixelBufferPixelFormatTypeKey: @(plan.pixelFormat()),
            (NSString*)kCVPixelBufferWidthKey: @(plan.shown.width),
            (NSString*)kCVPixelBufferHeightKey: @(plan.shown.height),
            (NSString*)kCVPixelBufferIOSurfacePropertiesKey: @{},
        };
        if (VTPixelRotationSessionCreate(kCFAllocatorDefault, &session) != noErr ||
                CVPixelBufferPoolCreate(kCFAllocatorDefault, nullptr, (CFDictionaryRef)attributes, &pool) != kCVReturnSuccess) {
            return false;
        }
        CFBooleanRef flips = plan.isMirrored ? kCFBooleanTrue : kCFBooleanFalse;
        int32_t turnsBeforeFlip = plan.isMirrored ? (4 - plan.quarterTurns) % 4 : plan.quarterTurns;
        return VTSessionSetProperty(session, kVTPixelRotationPropertyKey_Rotation, rotations[turnsBeforeFlip]) == noErr &&
            VTSessionSetProperty(session, kVTPixelRotationPropertyKey_FlipHorizontalOrientation, flips) == noErr;
    }

    CVPixelBufferRef copyTurned(CVPixelBufferRef frame) {
        CVPixelBufferRef turned = nullptr;
        if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &turned) != kCVReturnSuccess) {
            return nullptr;
        }
        if (VTPixelRotationSessionRotateImage(session, frame, turned) != noErr) {
            CVPixelBufferRelease(turned);
            return nullptr;
        }
        return turned;
    }
};

struct BxVideoPump {
    AVAssetReader* videoReader = nil;
    AVAssetReader* audioReader = nil;
    AVAssetReaderOutput* videoOutput = nil;
    AVAssetReaderOutput* audioOutput = nil;
    AVAssetWriter* writer = nil;
    AVAssetWriterInput* videoInput = nil;
    AVAssetWriterInput* audioInput = nil;
    BxFrameTurner turner;
    int64_t framesRead = 0;
    int64_t framesWritten = 0;

    ~BxVideoPump() {
        [videoReader cancelReading];
        [audioReader cancelReading];
        if (writer.status == AVAssetWriterStatusWriting) {
            [writer cancelWriting];
        }
        [videoOutput release];
        [audioOutput release];
        [videoReader release];
        [audioReader release];
        [videoInput release];
        [audioInput release];
        [writer release];
    }
};

static BxVideoRendition*
getVideo(void* pointer) {
    return static_cast<BxVideoRendition*>(static_cast<BxRendition*>(pointer));
}

static BxRenditionOutcome
cancelledOutcome() {
    return BxRenditionOutcome(kBxRenditionCancelled, "The conversion was cancelled");
}

static void
signalProgress(BxVideoRendition& job) {
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now - job.signalled < kBxProgressNanoseconds) {
        return;
    }
    job.signalled = now;
    uint8_t byte = 1;
    ssize_t written = write(job.signalEnd, &byte, 1);
    (void)written;
}

static double
evenLength(double length) {
    return std::max(2.0, std::round(length / 2) * 2);
}

static bool
hidesEdges(AVAssetTrack* track) {
    CMFormatDescriptionRef format = static_cast<CMFormatDescriptionRef>(track.formatDescriptions.firstObject);
    if (!format) {
        return false;
    }
    CMVideoDimensions stored = CMVideoFormatDescriptionGetDimensions(format);
    CGRect clean = CMVideoFormatDescriptionGetCleanAperture(format, true);
    return !CGRectIsEmpty(clean) && (std::lround(clean.size.width) != stored.width || std::lround(clean.size.height) != stored.height);
}

static int64_t
bitRateForSize(CGSize size) {
    double share = std::min(1.0, size.width * size.height / kBxFullBitRatePixels);
    return llround(kBxFullBitRate * std::pow(share, kBxBitRateGrowth));
}

static BxVideoPlan
planVideo(AVAssetTrack* track, const BxVideoRendition& job) {
    BxVideoPlan plan;
    CGSize shown = CGSizeApplyAffineTransform(bxMediaShownSize(track), track.preferredTransform);
    double width = std::fabs(shown.width);
    double height = std::fabs(shown.height);
    double scale = std::min(1.0, job.shortEdge / std::max(1.0, std::min(width, height)));
    plan.shown = CGSizeMake(evenLength(width * scale), evenLength(height * scale));
    plan.quarterTurns = bxMediaQuarterTurns(track.preferredTransform, plan.isMirrored);
    plan.dropsEdges = !plan.turns() && hidesEdges(track);
    plan.decoded = plan.quarterTurns % 2 ? CGSizeMake(plan.shown.height, plan.shown.width) : plan.shown;

    CMFormatDescriptionRef format = static_cast<CMFormatDescriptionRef>(track.formatDescriptions.firstObject);
    NSString* transfer = format ? (NSString*)CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_TransferFunction) : nil;
    plan.holdsHDR = [transfer isEqual:AVVideoTransferFunction_ITU_R_2100_HLG] || [transfer isEqual:AVVideoTransferFunction_SMPTE_ST_2084_PQ];
    plan.keepsHDR = plan.holdsHDR && job.keepsHDR;
    plan.color = @{
        AVVideoColorPrimariesKey: plan.keepsHDR ? AVVideoColorPrimaries_ITU_R_2020 : AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: plan.keepsHDR ? transfer : AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: plan.keepsHDR ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2,
    };

    double rate = track.nominalFrameRate;
    if (job.maxFrameRate > 0 && rate > job.maxFrameRate * kBxFrameRateSlack) {
        plan.stride = static_cast<int64_t>(std::ceil(rate / (job.maxFrameRate * kBxFrameRateSlack)));
    }
    plan.frameRate = rate / static_cast<double>(plan.stride);
    int64_t sourceRate = llround(track.estimatedDataRate);
    int64_t wantedRate = job.bitRate > 0 ? job.bitRate : bitRateForSize(plan.shown);
    plan.bitRate = sourceRate > 0 ? std::min(wantedRate, sourceRate) : wantedRate;
    return plan;
}

static NSDictionary*
videoSettings(const BxVideoPlan& plan, const BxVideoRendition& job) {
    bool isHEVC = job.codec == kBxRenditionHEVC;
    NSString* profile = AVVideoProfileLevelH264HighAutoLevel;
    if (isHEVC) {
        profile = (NSString*)(plan.keepsHDR ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel);
    }
    NSMutableDictionary* compression = [NSMutableDictionary dictionary];
    compression[AVVideoAverageBitRateKey] = @(plan.bitRate);
    compression[AVVideoMaxKeyFrameIntervalDurationKey] = @(job.keyframeSeconds);
    compression[AVVideoProfileLevelKey] = profile;
    if (isHEVC) {
        compression[(NSString*)kVTCompressionPropertyKey_AllowOpenGOP] = @NO;
    }
    if (plan.frameRate > 0) {
        compression[AVVideoExpectedSourceFrameRateKey] = @(plan.frameRate);
    }
    return @{
        AVVideoCodecKey: isHEVC ? AVVideoCodecTypeHEVC : AVVideoCodecTypeH264,
        AVVideoWidthKey: @(plan.shown.width),
        AVVideoHeightKey: @(plan.shown.height),
        AVVideoScalingModeKey: AVVideoScalingModeResize,
        AVVideoColorPropertiesKey: plan.color,
        AVVideoCompressionPropertiesKey: compression,
    };
}

static NSArray<AVAssetTrack*>*
soundTracks(AVAsset* asset) {
    NSMutableArray<AVAssetTrack*>* chosen = [NSMutableArray array];
    NSMutableSet<NSNumber*>* alternates = [NSMutableSet set];
    NSArray<AVAssetTrack*>* tracks = [asset tracksWithMediaType:AVMediaTypeAudio];
    for (int32_t pass = 0; pass < 2 && chosen.count == 0; ++pass) {
        for (AVAssetTrack* track in tracks) {
            bool isWanted = pass == 0 ? track.enabled : chosen.count == 0;
            if (!isWanted || !track.decodable || [alternates containsObject:@(track.trackID)]) {
                continue;
            }
            [chosen addObject:track];
            for (AVAssetTrackGroup* group in asset.trackGroups) {
                if ([group.trackIDs containsObject:@(track.trackID)]) {
                    [alternates addObjectsFromArray:group.trackIDs];
                }
            }
        }
    }
    return chosen;
}

static BxRenditionOutcome
prepareAudio(AVAsset* asset, BxVideoPump& pump) {
    NSArray<AVAssetTrack*>* tracks = soundTracks(asset);
    if (tracks.count == 0) {
        return BxRenditionOutcome();
    }
    int32_t channels = 1;
    double sampleRate = kBxDefaultSampleRate;
    for (AVAssetTrack* track in tracks) {
        CMAudioFormatDescriptionRef format = static_cast<CMAudioFormatDescriptionRef>(track.formatDescriptions.firstObject);
        const AudioStreamBasicDescription* basic = format ? CMAudioFormatDescriptionGetStreamBasicDescription(format) : nullptr;
        channels = !basic || basic->mChannelsPerFrame != 1 ? 2 : channels;
        sampleRate = basic && basic->mSampleRate == kBxDiscSampleRate ? kBxDiscSampleRate : sampleRate;
    }
    NSDictionary* decoded = @{
        AVFormatIDKey: @(kAudioFormatLinearPCM),
        AVSampleRateKey: @(sampleRate),
        AVNumberOfChannelsKey: @(channels),
        AVLinearPCMBitDepthKey: @32,
        AVLinearPCMIsFloatKey: @YES,
        AVLinearPCMIsBigEndianKey: @NO,
        AVLinearPCMIsNonInterleaved: @NO,
    };
    NSDictionary* encoded = @{
        AVFormatIDKey: @(kAudioFormatMPEG4AAC),
        AVSampleRateKey: @(sampleRate),
        AVNumberOfChannelsKey: @(channels),
        AVEncoderBitRateKey: @(channels == 1 ? kBxMonoBitRate : kBxStereoBitRate),
    };
    NSError* failure = nil;
    pump.audioReader = [[AVAssetReader alloc] initWithAsset:asset error:&failure];
    if (!pump.audioReader) {
        return bxRenditionOutcomeOf(failure, kBxRenditionUnsupported, "The sound could not be read");
    }
    pump.audioOutput = [[AVAssetReaderAudioMixOutput alloc] initWithAudioTracks:tracks audioSettings:decoded];
    pump.audioOutput.alwaysCopiesSampleData = NO;
    [pump.audioReader addOutput:pump.audioOutput];
    pump.audioInput = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeAudio outputSettings:encoded];
    pump.audioInput.expectsMediaDataInRealTime = NO;
    [pump.writer addInput:pump.audioInput];
    return BxRenditionOutcome();
}

static BxRenditionOutcome
prepareVideo(AVAsset* asset, AVAssetTrack* track, const BxVideoPlan& plan, const BxVideoRendition& job, BxVideoPump& pump) {
    NSError* failure = nil;
    pump.videoReader = [[AVAssetReader alloc] initWithAsset:asset error:&failure];
    if (!pump.videoReader) {
        return bxRenditionOutcomeOf(failure, kBxRenditionUnsupported, "The video could not be read");
    }
    NSMutableDictionary* decoded = [NSMutableDictionary dictionaryWithObject:@(plan.pixelFormat()) forKey:(NSString*)kCVPixelBufferPixelFormatTypeKey];
    if (!plan.dropsEdges) {
        decoded[(NSString*)kCVPixelBufferWidthKey] = @(plan.decoded.width);
        decoded[(NSString*)kCVPixelBufferHeightKey] = @(plan.decoded.height);
    }
    pump.videoOutput = [[AVAssetReaderTrackOutput alloc] initWithTrack:track outputSettings:decoded];
    pump.videoOutput.alwaysCopiesSampleData = NO;
    [pump.videoReader addOutput:pump.videoOutput];

    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:job.destination.c_str() isDirectory:NO relativeToURL:nil];
    pump.writer = [[AVAssetWriter alloc] initWithURL:url fileType:AVFileTypeMPEG4 error:&failure];
    if (!pump.writer) {
        return bxRenditionOutcomeOf(failure, kBxRenditionUnwritable, "The movie file could not be created");
    }
    pump.writer.shouldOptimizeForNetworkUse = YES;
    NSDictionary* settings = videoSettings(plan, job);
    if (![pump.writer canApplyOutputSettings:settings forMediaType:AVMediaTypeVideo]) {
        return BxRenditionOutcome(kBxRenditionFailed, "The system cannot encode video of this size");
    }
    pump.videoInput = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeVideo outputSettings:settings];
    pump.videoInput.expectsMediaDataInRealTime = NO;
    pump.videoInput.mediaTimeScale = track.naturalTimeScale;
    [pump.writer addInput:pump.videoInput];
    if (plan.turns() && !pump.turner.prepare(plan)) {
        return BxRenditionOutcome(kBxRenditionFailed, "The system cannot turn video frames");
    }
    return prepareAudio(asset, pump);
}

static BxRenditionOutcome
startPump(BxVideoPump& pump) {
    if (![pump.videoReader startReading]) {
        return bxRenditionOutcomeOf(pump.videoReader.error, kBxRenditionUnsupported, "The video could not be read");
    }
    if (pump.audioReader && ![pump.audioReader startReading]) {
        return bxRenditionOutcomeOf(pump.audioReader.error, kBxRenditionUnsupported, "The sound could not be read");
    }
    if (![pump.writer startWriting]) {
        return bxRenditionOutcomeOf(pump.writer.error, kBxRenditionUnwritable, "The movie file could not be written");
    }
    [pump.writer startSessionAtSourceTime:kCMTimeZero];
    return BxRenditionOutcome();
}

static CMSampleBufferRef
copySample(CVPixelBufferRef frame, CMSampleTimingInfo timing) {
    CMVideoFormatDescriptionRef format = nullptr;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, frame, &format) != noErr) {
        return nullptr;
    }
    CMSampleBufferRef sample = nullptr;
    CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, frame, format, &timing, &sample);
    CFRelease(format);
    return sample;
}

static bool
appendFrame(BxVideoPump& pump, const BxVideoPlan& plan, CMSampleBufferRef sample) {
    CVPixelBufferRef frame = CMSampleBufferGetImageBuffer(sample);
    if (!frame || pump.framesRead++ % plan.stride != 0) {
        return true;
    }
    CMSampleTimingInfo timing = kCMTimingInfoInvalid;
    timing.presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(sample);
    CMTime duration = CMSampleBufferGetDuration(sample);
    if (CMTIME_IS_NUMERIC(duration)) {
        timing.duration = CMTimeMultiply(duration, static_cast<int32_t>(plan.stride));
    }
    CVPixelBufferRef turned = plan.turns() ? pump.turner.copyTurned(frame) : CVPixelBufferRetain(frame);
    CMSampleBufferRef shown = turned ? copySample(turned, timing) : nullptr;
    CVPixelBufferRelease(turned);
    bool isAppended = shown && [pump.videoInput appendSampleBuffer:shown];
    if (shown) {
        CFRelease(shown);
    }
    pump.framesWritten += isAppended ? 1 : 0;
    return isAppended;
}

static BxRenditionOutcome
writerOutcome(const BxVideoPump& pump) {
    return bxRenditionOutcomeOf(pump.writer.error, kBxRenditionFailed, "The video could not be encoded");
}

static BxRenditionOutcome
pumpVideo(BxVideoPump& pump, const BxVideoPlan& plan, double seconds, BxVideoRendition& job, bool& isFinished) {
    CMSampleBufferRef sample = [pump.videoOutput copyNextSampleBuffer];
    if (!sample) {
        isFinished = true;
        if (pump.videoReader.status == AVAssetReaderStatusFailed) {
            return bxRenditionOutcomeOf(pump.videoReader.error, kBxRenditionDamaged, "The video could not be decoded");
        }
        [pump.videoInput markAsFinished];
        return BxRenditionOutcome();
    }
    double reached = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample));
    bool isAppended = appendFrame(pump, plan, sample);
    CFRelease(sample);
    if (std::isfinite(reached) && seconds > 0) {
        job.progress = std::max(job.progress.load(), std::min(1.0, reached / seconds));
    }
    return isAppended ? BxRenditionOutcome() : writerOutcome(pump);
}

static BxRenditionOutcome
pumpAudio(BxVideoPump& pump, bool& isFinished) {
    CMSampleBufferRef sample = [pump.audioOutput copyNextSampleBuffer];
    if (!sample) {
        isFinished = true;
        if (pump.audioReader.status == AVAssetReaderStatusFailed) {
            return bxRenditionOutcomeOf(pump.audioReader.error, kBxRenditionDamaged, "The sound could not be decoded");
        }
        [pump.audioInput markAsFinished];
        return BxRenditionOutcome();
    }
    bool isAppended = [pump.audioInput appendSampleBuffer:sample];
    CFRelease(sample);
    return isAppended ? BxRenditionOutcome() : writerOutcome(pump);
}

static BxRenditionOutcome
runPump(BxVideoPump& pump, const BxVideoPlan& plan, double seconds, BxVideoRendition& job) {
    bool isVideoFinished = false;
    bool isAudioFinished = pump.audioInput == nil;
    while (!isVideoFinished || !isAudioFinished) {
        if (job.cancelled) {
            return cancelledOutcome();
        }
        if (pump.writer.status != AVAssetWriterStatusWriting) {
            return writerOutcome(pump);
        }
        bool isIdle = true;
        BxRenditionOutcome outcome;
        @autoreleasepool {
            if (!isVideoFinished && pump.videoInput.readyForMoreMediaData) {
                isIdle = false;
                outcome = pumpVideo(pump, plan, seconds, job, isVideoFinished);
            }
            if (outcome.succeeded() && !isAudioFinished && pump.audioInput.readyForMoreMediaData) {
                isIdle = false;
                outcome = pumpAudio(pump, isAudioFinished);
            }
        }
        if (!outcome.succeeded()) {
            return outcome;
        }
        signalProgress(job);
        if (isIdle) {
            usleep(kBxPumpPause);
        }
    }
    return pump.framesWritten > 0 ? BxRenditionOutcome() : BxRenditionOutcome(kBxRenditionDamaged, "The video has no frames");
}

static BxRenditionOutcome
finishPump(BxVideoPump& pump, BxVideoRendition& job) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [pump.writer finishWritingWithCompletionHandler:^{
        dispatch_semaphore_signal(done);
    }];
    bool isCancelled = false;
    while (!isCancelled && dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, kBxProgressNanoseconds)) != 0) {
        signalProgress(job);
        isCancelled = job.cancelled;
    }
    dispatch_release(done);
    if (isCancelled) {
        [pump.writer cancelWriting];
        return cancelledOutcome();
    }
    if (pump.writer.status == AVAssetWriterStatusCompleted) {
        return BxRenditionOutcome();
    }
    return bxRenditionOutcomeOf(pump.writer.error, kBxRenditionUnwritable, "The movie file could not be finished");
}

static void
setLoading(BxVideoRendition& job, AVURLAsset* asset) {
    std::lock_guard<std::mutex> guard(job.lock);
    [asset retain];
    [job.loading release];
    job.loading = asset;
}

static BxRenditionOutcome
renderAsset(AVURLAsset* asset, BxVideoRendition& job) {
    BxRenditionOutcome outcome = bxRenditionOpenMovie(job.source, asset, @[@"tracks", @"duration", @"trackGroups"]);
    if (!outcome.succeeded()) {
        return outcome;
    }
    AVAssetTrack* track = bxRenditionVideoTrack(asset);
    if (!track) {
        return BxRenditionOutcome(kBxRenditionUnsupported, "The file holds no video");
    }
    NSArray<NSString*>* keys = @[
        @"naturalSize",
        @"preferredTransform",
        @"nominalFrameRate",
        @"naturalTimeScale",
        @"estimatedDataRate",
        @"formatDescriptions",
        @"decodable",
    ];
    std::string message;
    if (!bxMediaWaitForKeys(track, keys, message)) {
        return BxRenditionOutcome(kBxRenditionDamaged, message);
    }
    if (!track.decodable) {
        return BxRenditionOutcome(kBxRenditionUnsupported, "The system cannot decode " + bxRenditionCodecName(track) + " video");
    }
    BxVideoPlan plan = planVideo(track, job);
    BxVideoPump pump;
    outcome = prepareVideo(asset, track, plan, job, pump);
    if (outcome.succeeded()) {
        outcome = startPump(pump);
    }
    if (outcome.succeeded()) {
        outcome = runPump(pump, plan, CMTimeGetSeconds(asset.duration), job);
    }
    if (outcome.succeeded()) {
        outcome = finishPump(pump, job);
    }
    job.pixelWidth = static_cast<int32_t>(plan.shown.width);
    job.pixelHeight = static_cast<int32_t>(plan.shown.height);
    job.durationFlicks = bxFlicksFromTime(asset.duration);
    job.hasAudio = pump.audioInput != nil;
    return outcome;
}

static BxRenditionOutcome
renderVideo(BxVideoRendition& job) {
    struct stat claimed;
    bool isClaimed = stat(job.destination.c_str(), &claimed) == 0;
    if (isClaimed) {
        unlink(job.destination.c_str());
    }
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:job.source.c_str() isDirectory:NO relativeToURL:nil];
    AVURLAsset* asset = bxMediaMovieAsset(url);
    setLoading(job, asset);
    BxRenditionOutcome outcome = job.cancelled ? cancelledOutcome() : renderAsset(asset, job);
    setLoading(job, nil);
    struct stat written;
    if (outcome.succeeded() && stat(job.destination.c_str(), &written) == 0) {
        job.byteCount = written.st_size;
        if (isClaimed) {
            chmod(job.destination.c_str(), claimed.st_mode & kBxPermissionBits);
        }
    }
    return outcome;
}

static void
runVideo(BxVideoRendition* job) {
    BxRenditionOutcome outcome;
    @autoreleasepool {
        @try {
            outcome = renderVideo(*job);
        } @catch (NSException* exception) {
            setLoading(*job, nil);
            outcome = bxRenditionOutcomeOf(exception);
        }
    }
    if (job->cancelled) {
        outcome = cancelledOutcome();
    }
    if (outcome.succeeded()) {
        job->progress = 1;
    }
    job->message = outcome.message;
    job->status = outcome.status;
    close(job->signalEnd);
    bxRenditionRelease(job);
}

extern "C" void*
brixVideoRenditionCreate(
    const char* source,
    const char* destination,
    int32_t shortEdge,
    int32_t codec,
    int64_t bitRate,
    double keyframeSeconds,
    double maxFrameRate,
    bool keepsHDR
) {
    BxVideoRendition* job = new BxVideoRendition();
    job->source = source ? source : "";
    job->destination = destination ? destination : "";
    job->shortEdge = shortEdge;
    job->codec = codec;
    job->bitRate = bitRate;
    job->keyframeSeconds = keyframeSeconds;
    job->maxFrameRate = maxFrameRate;
    job->keepsHDR = keepsHDR;
    return static_cast<BxRendition*>(job);
}

extern "C" int32_t
brixVideoRenditionStart(void* pointer) {
    BxVideoRendition* job = getVideo(pointer);
    int ends[2];
    if (!bxOpenEventPipe(ends)) {
        job->message = "The conversion could not start";
        job->status = kBxRenditionFailed;
        return -1;
    }
    job->signalEnd = ends[1];
    job->references.fetch_add(1, std::memory_order_relaxed);
    dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    dispatch_queue_t queue = dispatch_queue_create("brix.video.rendition", attributes);
    dispatch_async(queue, ^{
        runVideo(job);
    });
    dispatch_release(queue);
    return ends[0];
}

extern "C" int32_t
brixVideoRenditionContinue(void* pointer, int32_t descriptor) {
    bxDrainEventCount(descriptor);
    return getVideo(pointer)->status;
}

extern "C" void
brixVideoRenditionCancel(void* pointer) {
    BxVideoRendition* job = getVideo(pointer);
    job->cancelled = true;
    std::lock_guard<std::mutex> guard(job->lock);
    [job->loading cancelLoading];
}

extern "C" double
brixVideoRenditionGetProgress(void* pointer) {
    return getVideo(pointer)->progress;
}
