#include "include/BxMediaAsset.h"
#include "BxMediaAssetState.h"
#include "BxGraphics/BxGraphics.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <MediaToolbox/MediaToolbox.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstring>
#include <limits>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const int64_t kBxLoadTimeoutSeconds = 30;
static const double kBxRateTolerance = 0.005;
static const double kBxVariableRateFactor = 1.5;
static NSString* const kBxFallbackMovieType = @"video/mp4";
static NSString* const kBxRawDVType = @"video/x-dv";
static const uint8_t kBxDVHeader[] = {0x1f, 0x07, 0x00, 0x3f};
static const uint8_t kBxDVHeaderMask[] = {0xff, 0xff, 0xff, 0x7f};
static const int64_t kBxNominalRates[] = {24, 25, 30, 48, 50, 60, 90, 100, 120, 240};

bool
bxMediaCanReadFile(const char* path, std::string& message) {
    int file = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (file < 0) {
        message = strerror(errno);
        return false;
    }
    struct stat info;
    char first = 0;
    if (fstat(file, &info) != 0) {
        message = strerror(errno);
    } else if (!S_ISREG(info.st_mode)) {
        message = "Not a file";
    } else if (read(file, &first, 1) < 0) {
        message = strerror(errno);
    }
    close(file);
    return message.empty();
}

bool
bxMediaIsNamedAsMovie(NSURL* url) {
    return [[UTType typeWithFilenameExtension:url.pathExtension] conformsToType:UTTypeAudiovisualContent];
}

static bool
holdsRawDV(NSURL* url) {
    uint8_t header[sizeof(kBxDVHeader)] = {};
    int file = open(url.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (file < 0) {
        return false;
    }
    ssize_t count = read(file, header, sizeof(header));
    close(file);
    for (size_t index = 0; index < sizeof(header); ++index) {
        if ((header[index] & kBxDVHeaderMask[index]) != kBxDVHeader[index]) {
            return false;
        }
    }
    return count == static_cast<ssize_t>(sizeof(header));
}

AVURLAsset*
bxMediaMovieAsset(NSURL* url) {
    NSString* type = bxMediaIsNamedAsMovie(url) ? nil : kBxFallbackMovieType;
    type = holdsRawDV(url) ? kBxRawDVType : type;
    return [AVURLAsset URLAssetWithURL:url options:type ? @{AVURLAssetOverrideMIMETypeKey: type} : nil];
}

CGSize
bxMediaShownSize(AVAssetTrack* track) {
    CGSize natural = track.naturalSize;
    CMFormatDescriptionRef format = static_cast<CMFormatDescriptionRef>(track.formatDescriptions.firstObject);
    if (!format) {
        return natural;
    }
    CMVideoDimensions stored = CMVideoFormatDescriptionGetDimensions(format);
    bool isStoredSize = std::lround(natural.width) == stored.width && std::lround(natural.height) == stored.height;
    return isStoredSize ? CMVideoFormatDescriptionGetPresentationDimensions(format, true, true) : natural;
}

int64_t
bxFlicksFromTime(CMTime time) {
    if (!CMTIME_IS_NUMERIC(time) || time.timescale <= 0) {
        return 0;
    }
    __int128 scaled = static_cast<__int128>(time.value) * kBxFlicksPerSecond;
    __int128 whole = scaled / time.timescale;
    if (scaled > 0 && scaled % time.timescale != 0) {
        whole += 1;
    }
    if (whole > std::numeric_limits<int64_t>::max()) {
        return std::numeric_limits<int64_t>::max();
    }
    if (whole < std::numeric_limits<int64_t>::min()) {
        return std::numeric_limits<int64_t>::min();
    }
    return static_cast<int64_t>(whole);
}

CMTime
bxTimeFromFlicks(int64_t flicks) {
    return CMTimeMake(flicks, static_cast<int32_t>(kBxFlicksPerSecond));
}

int64_t
bxMediaFrameIndexAt(const BxMediaVideoTrack& track, int64_t flicks) {
    const std::vector<int64_t>& times = track.frameTimes;
    std::vector<int64_t>::const_iterator found = std::upper_bound(times.begin(), times.end(), flicks);
    return static_cast<int64_t>(found - times.begin()) - 1;
}

void
bxMediaAssetRetain(BxMediaAsset* asset) {
    if (asset) {
        asset->references.fetch_add(1, std::memory_order_relaxed);
    }
}

void
bxMediaAssetRelease(BxMediaAsset* asset) {
    if (!asset || asset->references.fetch_sub(1, std::memory_order_acq_rel) != 1) {
        return;
    }
    @autoreleasepool {
        [asset->asset release];
        [asset->loader release];
    }
    for (BxMediaAsset* source : asset->sources) {
        bxMediaAssetRelease(source);
    }
    delete asset;
}

static BxMediaAsset*
getAsset(void* ptr) {
    return static_cast<BxMediaAsset*>(ptr);
}

static const BxMediaVideoTrack*
getVideoTrack(void* ptr, int32_t track) {
    BxMediaAsset* asset = getAsset(ptr);
    if (!asset || track < 0 || static_cast<size_t>(track) >= asset->video.size()) {
        return nullptr;
    }
    return &asset->video[static_cast<size_t>(track)];
}

static const BxMediaAudioTrack*
getAudioTrack(void* ptr, int32_t track) {
    BxMediaAsset* asset = getAsset(ptr);
    if (!asset || track < 0 || static_cast<size_t>(track) >= asset->audio.size()) {
        return nullptr;
    }
    return &asset->audio[static_cast<size_t>(track)];
}

static std::string
fourCharText(FourCharCode code) {
    char text[5] = {
        static_cast<char>((code >> 24) & 0xff),
        static_cast<char>((code >> 16) & 0xff),
        static_cast<char>((code >> 8) & 0xff),
        static_cast<char>(code & 0xff),
        0,
    };
    std::string result(text);
    while (!result.empty() && (result.back() == ' ' || result.back() == 0)) {
        result.pop_back();
    }
    return result;
}

static std::string
extensionText(CMFormatDescriptionRef format, CFStringRef key) {
    CFTypeRef value = CMFormatDescriptionGetExtension(format, key);
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) {
        return "";
    }
    const char* text = [(NSString*)value UTF8String];
    return text ? text : "";
}

static int64_t
greatestDivisor(int64_t a, int64_t b) {
    a = a < 0 ? -a : a;
    b = b < 0 ? -b : b;
    while (b) {
        int64_t rest = a % b;
        a = b;
        b = rest;
    }
    return a ? a : 1;
}

bool
bxMediaWaitForKeys(id<AVAsynchronousKeyValueLoading> object, NSArray<NSString*>* keys, std::string& error) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [object loadValuesAsynchronouslyForKeys:keys completionHandler:^{
        dispatch_semaphore_signal(done);
    }];
    long late = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, kBxLoadTimeoutSeconds * NSEC_PER_SEC));
    dispatch_release(done);
    if (late) {
        error = "The media took too long to load";
        return false;
    }
    for (NSString* key in keys) {
        NSError* failure = nil;
        if ([object statusOfValueForKey:key error:&failure] != AVKeyValueStatusLoaded) {
            const char* text = [[failure localizedDescription] UTF8String];
            error = text ? text : "The media could not be read";
            return false;
        }
    }
    return true;
}

int32_t
bxMediaQuarterTurns(CGAffineTransform transform, bool& isMirrored) {
    isMirrored = transform.a * transform.d - transform.b * transform.c < 0;
    double angle = isMirrored ? atan2(-transform.b, -transform.a) : atan2(transform.b, transform.a);
    int32_t turns = static_cast<int32_t>(lround(angle / M_PI_2));
    return ((turns % 4) + 4) % 4;
}

static void
setRate(BxMediaVideoTrack& out, int64_t numerator, int64_t denominator) {
    int64_t divisor = greatestDivisor(numerator, denominator);
    out.rateNumerator = numerator / divisor;
    out.rateDenominator = denominator / divisor;
}

static void
setNominalRate(BxMediaVideoTrack& out, double rate) {
    for (int64_t base : kBxNominalRates) {
        if (std::fabs(rate - base * 1000.0 / 1001.0) < kBxRateTolerance) {
            setRate(out, base * 1000, 1001);
            return;
        }
        if (std::fabs(rate - static_cast<double>(base)) < kBxRateTolerance) {
            setRate(out, base, 1);
            return;
        }
    }
    setRate(out, std::max<int64_t>(1, llround(rate * 1000)), 1000);
}

static void
inspectRate(AVAssetTrack* track, BxMediaVideoTrack& out) {
    CMTime step = track.minFrameDuration;
    double nominal = track.nominalFrameRate;
    if (CMTIME_IS_NUMERIC(step) && step.value > 0 && step.timescale > 0) {
        double stepped = static_cast<double>(step.timescale) / static_cast<double>(step.value);
        if (nominal <= 0 || stepped <= nominal * kBxVariableRateFactor) {
            setRate(out, step.timescale, step.value);
            return;
        }
    }
    if (nominal > 0) {
        setNominalRate(out, nominal);
    }
}

static void
appendMappedTimes(CMTime time, NSArray<AVAssetTrackSegment*>* segments, std::vector<CMTime>& out) {
    if ([segments count] == 0) {
        out.push_back(time);
        return;
    }
    for (AVAssetTrackSegment* segment in segments) {
        if ([segment isEmpty]) {
            continue;
        }
        CMTimeMapping mapping = [segment timeMapping];
        if (!CMTimeRangeContainsTime(mapping.source, time)) {
            continue;
        }
        CMTime offset = CMTimeSubtract(time, mapping.source.start);
        if (CMTimeCompare(mapping.source.duration, mapping.target.duration) != 0) {
            double source = CMTimeGetSeconds(mapping.source.duration);
            if (source > 0) {
                offset = CMTimeMultiplyByFloat64(offset, CMTimeGetSeconds(mapping.target.duration) / source);
            }
        }
        out.push_back(CMTimeAdd(mapping.target.start, offset));
    }
}

static void
appendSampleTimes(CMSampleBufferRef sample, NSArray<AVAssetTrackSegment*>* segments, std::vector<CMTime>& out) {
    CMItemCount samples = CMSampleBufferGetNumSamples(sample);
    CMItemCount entries = 0;
    CMSampleBufferGetSampleTimingInfoArray(sample, 0, nullptr, &entries);
    if (samples <= 0 || entries <= 0) {
        return;
    }
    std::vector<CMSampleTimingInfo> timing(static_cast<size_t>(entries));
    if (CMSampleBufferGetSampleTimingInfoArray(sample, entries, timing.data(), &entries) != noErr) {
        return;
    }
    if (entries == samples) {
        for (const CMSampleTimingInfo& info : timing) {
            if (CMTIME_IS_NUMERIC(info.presentationTimeStamp)) {
                appendMappedTimes(info.presentationTimeStamp, segments, out);
            }
        }
    } else if (entries == 1 && CMTIME_IS_NUMERIC(timing[0].presentationTimeStamp) && CMTIME_IS_NUMERIC(timing[0].duration)) {
        for (CMItemCount index = 0; index < samples; ++index) {
            appendMappedTimes(CMTimeAdd(timing[0].presentationTimeStamp, CMTimeMultiply(timing[0].duration, static_cast<int32_t>(index))), segments, out);
        }
    }
}

static void
readSampleTimes(AVAssetTrack* track, BxMediaAsset* asset, std::vector<CMTime>& out) {
    NSError* failure = nil;
    AVAssetReader* reader = [[[AVAssetReader alloc] initWithAsset:asset->asset error:&failure] autorelease];
    if (!reader) {
        return;
    }
    AVAssetReaderTrackOutput* output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:nil];
    output.alwaysCopiesSampleData = NO;
    if (![reader canAddOutput:output]) {
        return;
    }
    [reader addOutput:output];
    if (![reader startReading]) {
        return;
    }
    NSArray<AVAssetTrackSegment*>* segments = track.segments;
    std::vector<CMTime> times;
    while (true) {
        @autoreleasepool {
            CMSampleBufferRef sample = [output copyNextSampleBuffer];
            if (!sample) {
                break;
            }
            appendSampleTimes(sample, segments, times);
            CFRelease(sample);
        }
    }
    if (reader.status == AVAssetReaderStatusCompleted) {
        out.swap(times);
    }
}

static void
inspectFrameTimes(AVAssetTrack* track, BxMediaAsset* asset, BxMediaVideoTrack& out) {
    std::vector<CMTime> times;
    if (track.canProvideSampleCursors) {
        AVSampleCursor* cursor = [track makeSampleCursorAtFirstSampleInDecodeOrder];
        NSArray<AVAssetTrackSegment*>* segments = track.segments;
        if (cursor) {
            do {
                appendMappedTimes([cursor presentationTimeStamp], segments, times);
            } while ([cursor stepInDecodeOrderByCount:1] == 1);
        }
    }
    if (times.empty() && !asset->loader) {
        readSampleTimes(track, asset, times);
    }
    std::sort(times.begin(), times.end(), [](const CMTime& a, const CMTime& b) {
        return CMTimeCompare(a, b) < 0;
    });
    for (const CMTime& time : times) {
        if (!CMTIME_IS_NUMERIC(time)) {
            continue;
        }
        int64_t flicks = bxFlicksFromTime(time);
        if (flicks < 0 || (asset->durationFlicks > 0 && flicks >= asset->durationFlicks)) {
            continue;
        }
        if (out.frameTimes.empty() || out.frameTimes.back() != flicks) {
            out.frameTimes.push_back(flicks);
        }
    }
}

static bool
inspectVideo(AVAssetTrack* track, BxMediaAsset* asset) {
    NSArray<NSString*>* keys = @[
        @"naturalSize",
        @"preferredTransform",
        @"minFrameDuration",
        @"nominalFrameRate",
        @"formatDescriptions",
        @"segments",
        @"mediaCharacteristics",
    ];
    if (!bxMediaWaitForKeys(track, keys, asset->error)) {
        return false;
    }
    BxMediaVideoTrack out;
    CGSize natural = track.naturalSize;
    out.pixelWidth = static_cast<int32_t>(lround(natural.width));
    out.pixelHeight = static_cast<int32_t>(lround(natural.height));
    CMFormatDescriptionRef format = static_cast<CMFormatDescriptionRef>([track.formatDescriptions firstObject]);
    if (format) {
        out.codec = fourCharText(CMFormatDescriptionGetMediaSubType(format));
        out.primaries = extensionText(format, kCMFormatDescriptionExtension_ColorPrimaries);
        out.transfer = extensionText(format, kCMFormatDescriptionExtension_TransferFunction);
        out.matrix = extensionText(format, kCMFormatDescriptionExtension_YCbCrMatrix);
    }
    CGAffineTransform transform = track.preferredTransform;
    CGSize shown = CGSizeApplyAffineTransform(natural, transform);
    out.displayWidth = std::fabs(shown.width);
    out.displayHeight = std::fabs(shown.height);
    out.quarterTurns = bxMediaQuarterTurns(transform, out.isMirrored);
    out.hasAlpha = [track hasMediaCharacteristic:AVMediaCharacteristicContainsAlphaChannel];
    inspectRate(track, out);
    inspectFrameTimes(track, asset, out);
    asset->video.push_back(out);
    return true;
}

static bool
inspectAudio(AVAssetTrack* track, BxMediaAsset* asset) {
    if (!bxMediaWaitForKeys(track, @[@"formatDescriptions"], asset->error)) {
        return false;
    }
    BxMediaAudioTrack out;
    CMAudioFormatDescriptionRef format = static_cast<CMAudioFormatDescriptionRef>([track.formatDescriptions firstObject]);
    if (format) {
        out.codec = fourCharText(CMFormatDescriptionGetMediaSubType(format));
        const AudioStreamBasicDescription* basic = CMAudioFormatDescriptionGetStreamBasicDescription(format);
        if (basic) {
            out.sampleRate = basic->mSampleRate;
            out.channels = static_cast<int32_t>(basic->mChannelsPerFrame);
        }
    }
    asset->audio.push_back(out);
    return true;
}

static void inspectTracks(BxMediaAsset* asset);

static void
inspectAsset(BxMediaAsset* asset, const char* path) {
    if (!path || !path[0]) {
        asset->error = "A media file needs a path";
        return;
    }
    NSString* location = [NSString stringWithUTF8String:path];
    if (!location || ![[NSFileManager defaultManager] fileExistsAtPath:location]) {
        asset->error = "No media file exists at that path";
        return;
    }
    NSDictionary* options = @{AVURLAssetPreferPreciseDurationAndTimingKey: @YES};
    asset->asset = [[AVURLAsset alloc] initWithURL:[NSURL fileURLWithPath:location] options:options];
    inspectTracks(asset);
}

static void
inspectFeed(BxMediaAsset* asset, void* feed, const char* name) {
    id loader = nil;
    asset->asset = bxMediaFeedAsset(feed, name, &loader);
    asset->loader = loader;
    if (!asset->asset) {
        asset->error = "The media feed has no usable name";
        return;
    }
    inspectTracks(asset);
}

static void
inspectTracks(BxMediaAsset* asset) {
    if (!bxMediaWaitForKeys(asset->asset, @[@"tracks", @"duration", @"playable"], asset->error)) {
        return;
    }
    asset->duration = asset->asset.duration;
    asset->durationFlicks = bxFlicksFromTime(asset->duration);
    for (AVAssetTrack* track in [asset->asset tracksWithMediaType:AVMediaTypeVideo]) {
        if (!inspectVideo(track, asset)) {
            return;
        }
    }
    for (AVAssetTrack* track in [asset->asset tracksWithMediaType:AVMediaTypeAudio]) {
        if (!inspectAudio(track, asset)) {
            return;
        }
    }
    if (asset->video.empty() && asset->audio.empty()) {
        asset->error = "The file holds no audio or video";
    } else if (!asset->asset.playable || asset->durationFlicks <= 0) {
        asset->error = "The file's media cannot be played";
    }
}

static void*
canvasFromImage(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (!width || !height) {
        return nullptr;
    }
    void* canvas = brixGraphicsCanvasCreateScaled(static_cast<double>(width), static_cast<double>(height), 1.0);
    if (!canvas) {
        return nullptr;
    }
    CGContextRef context = CGBitmapContextCreate(
        brixGraphicsCanvasGetPixelData(canvas),
        width,
        height,
        8,
        brixGraphicsCanvasGetBytesPerRow(canvas),
        static_cast<CGColorSpaceRef>(brixGraphicsCanvasGetColorSpace(canvas)),
        static_cast<uint32_t>(kCGImageAlphaPremultipliedFirst) | static_cast<uint32_t>(kCGBitmapByteOrder32Little));
    if (!context) {
        brixGraphicsCanvasRelease(canvas);
        return nullptr;
    }
    CGContextSetBlendMode(context, kCGBlendModeCopy);
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGContextRelease(context);
    brixGraphicsCanvasPixelsChanged(canvas);
    return canvas;
}

extern "C" void*
brixMediaAssetLoad(const char* path) {
    BxMediaAsset* asset = new BxMediaAsset();
    @autoreleasepool {
        inspectAsset(asset, path);
    }
    return asset;
}

extern "C" void*
brixMediaAssetLoadFeed(void* feed, const char* name) {
    BxMediaAsset* asset = new BxMediaAsset();
    @autoreleasepool {
        inspectFeed(asset, feed, name);
    }
    return asset;
}

struct BxGainTapContext {
    float gain = 1.0f;
    bool isFloat = true;
};

static void
bxGainTapInit(MTAudioProcessingTapRef, void* clientInfo, void** tapStorageOut) {
    *tapStorageOut = clientInfo;
}

static void
bxGainTapFinalize(MTAudioProcessingTapRef tap) {
    BxGainTapContext* ctx = static_cast<BxGainTapContext*>(MTAudioProcessingTapGetStorage(tap));
    delete ctx;
}

static void
bxGainTapPrepare(
    MTAudioProcessingTapRef tap,
    CMItemCount,
    const AudioStreamBasicDescription* processingFormat
) {
    BxGainTapContext* ctx = static_cast<BxGainTapContext*>(MTAudioProcessingTapGetStorage(tap));
    if (ctx && processingFormat) {
        ctx->isFloat = (processingFormat->mFormatFlags & kAudioFormatFlagIsFloat) != 0 &&
                       processingFormat->mBitsPerChannel == 32;
    }
}

static void
bxGainTapUnprepare(MTAudioProcessingTapRef) {
}

static void
bxGainTapProcess(
    MTAudioProcessingTapRef tap,
    CMItemCount numberFrames,
    MTAudioProcessingTapFlags,
    AudioBufferList* bufferListInOut,
    CMItemCount* numberFramesOut,
    MTAudioProcessingTapFlags* flagsOut
) {
    OSStatus status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, nullptr, numberFramesOut);
    if (status != noErr) {
        return;
    }
    BxGainTapContext* ctx = static_cast<BxGainTapContext*>(MTAudioProcessingTapGetStorage(tap));
    if (!ctx || !ctx->isFloat) {
        return;
    }
    float gain = ctx->gain;
    for (UInt32 b = 0; b < bufferListInOut->mNumberBuffers; ++b) {
        AudioBuffer& buf = bufferListInOut->mBuffers[b];
        if (!buf.mData || buf.mDataByteSize == 0) {
            continue;
        }
        float* data = static_cast<float*>(buf.mData);
        size_t sampleCount = buf.mDataByteSize / sizeof(float);
        for (size_t i = 0; i < sampleCount; ++i) {
            float v = data[i] * gain;
            float mag = std::fabs(v);
            if (mag > 0.95f) {
                float excess = (mag - 0.95f) / 0.05f;
                float limited = 0.95f + 0.05f * (excess / (1.0f + excess));
                v = (v < 0.0f) ? -limited : limited;
            }
            data[i] = v;
        }
    }
}

static void
applyTrackEnvelope(
    AVMutableAudioMixInputParameters* params,
    const BxMediaAudioEnvelope& env,
    float rampPeak,
    int64_t repeatCount,
    int64_t cycleFlicks
) {
    int64_t cycles = std::max<int64_t>(1, repeatCount);
    int64_t dur = std::max<int64_t>(0, env.durationFlicks);
    int64_t fadeIn = std::max<int64_t>(0, std::min(env.fadeInFlicks, dur));
    int64_t fadeOut = std::max<int64_t>(0, std::min(env.fadeOutFlicks, dur));
    for (int64_t c = 0; c < cycles; ++c) {
        int64_t base = c * cycleFlicks + env.atFlicks;
        int64_t end = base + dur;
        if (fadeIn > 0 && fadeOut > 0 && fadeIn + fadeOut > dur && dur > 0) {
            int64_t mid = (dur * fadeIn) / (fadeIn + fadeOut);
            mid = std::max<int64_t>(1, std::min(dur - 1, mid));
            double inFrac = static_cast<double>(mid) / static_cast<double>(fadeIn);
            double outFrac = static_cast<double>(dur - mid) / static_cast<double>(fadeOut);
            float midPeak = static_cast<float>(rampPeak * inFrac * outFrac);
            [params setVolumeRampFromStartVolume:0.0f
                                     toEndVolume:midPeak
                                       timeRange:CMTimeRangeMake(bxTimeFromFlicks(base), bxTimeFromFlicks(mid))];
            [params setVolumeRampFromStartVolume:midPeak
                                     toEndVolume:0.0f
                                       timeRange:CMTimeRangeMake(bxTimeFromFlicks(base + mid), bxTimeFromFlicks(dur - mid))];
            continue;
        }
        if (fadeIn > 0) {
            [params setVolumeRampFromStartVolume:0.0f
                                     toEndVolume:rampPeak
                                       timeRange:CMTimeRangeMake(bxTimeFromFlicks(base), bxTimeFromFlicks(fadeIn))];
        } else {
            [params setVolume:rampPeak atTime:bxTimeFromFlicks(base)];
        }
        if (fadeOut > 0) {
            int64_t fadeOutStart = end - fadeOut;
            [params setVolumeRampFromStartVolume:rampPeak
                                     toEndVolume:0.0f
                                       timeRange:CMTimeRangeMake(bxTimeFromFlicks(fadeOutStart), bxTimeFromFlicks(fadeOut))];
        }
    }
}

AVAudioMix*
bxMediaAssetCreateAudioMix(
    AVAsset* asset,
    const std::vector<BxMediaAudioEnvelope>& envelopes,
    int64_t repeatCount,
    int64_t cycleFlicks
) {
    if (!asset || envelopes.empty()) {
        return nil;
    }
    bool needsMix = false;
    for (const BxMediaAudioEnvelope& env : envelopes) {
        if (std::fabs(env.gain - 1.0) > 1e-4 || env.fadeInFlicks > 0 || env.fadeOutFlicks > 0) {
            needsMix = true;
            break;
        }
    }
    if (!needsMix) {
        return nil;
    }
    NSArray<AVAssetTrack*>* audioTracks = [asset tracksWithMediaType:AVMediaTypeAudio];
    if ([audioTracks count] == 0) {
        return nil;
    }
    NSMutableArray<AVAudioMixInputParameters*>* allParams = [NSMutableArray array];
    NSUInteger limit = std::min<NSUInteger>([audioTracks count], envelopes.size());
    for (NSUInteger i = 0; i < limit; ++i) {
        const BxMediaAudioEnvelope& env = envelopes[i];
        double gain = std::max(0.0, env.gain);
        AVAssetTrack* track = [audioTracks objectAtIndex:i];
        AVMutableAudioMixInputParameters* params = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
        bool hasFades = env.fadeInFlicks > 0 || env.fadeOutFlicks > 0;
        if (gain <= 1.001) {
            float peak = static_cast<float>(std::min(1.0, gain));
            if (hasFades) {
                applyTrackEnvelope(params, env, peak, repeatCount, cycleFlicks);
            } else {
                [params setVolume:peak atTime:kCMTimeZero];
            }
        } else {
            if (hasFades) {
                applyTrackEnvelope(params, env, 1.0f, repeatCount, cycleFlicks);
            } else {
                [params setVolume:1.0f atTime:kCMTimeZero];
            }
            BxGainTapContext* ctx = new BxGainTapContext();
            ctx->gain = static_cast<float>(gain);
            MTAudioProcessingTapCallbacks callbacks{};
            callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
            callbacks.clientInfo = ctx;
            callbacks.init = bxGainTapInit;
            callbacks.finalize = bxGainTapFinalize;
            callbacks.prepare = bxGainTapPrepare;
            callbacks.unprepare = bxGainTapUnprepare;
            callbacks.process = bxGainTapProcess;
            MTAudioProcessingTapRef tap = nullptr;
            if (MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr && tap) {
                params.audioTapProcessor = tap;
                CFRelease(tap);
            } else {
                delete ctx;
            }
        }
        [allParams addObject:params];
    }
    AVMutableAudioMix* mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = allParams;
    return mix;
}

static void
buildSequenceAsset(
    BxMediaAsset* out,
    void* const* assets,
    const int64_t* starts,
    const int64_t* durations,
    int32_t count,
    void* const* audioAssets,
    const int64_t* audioTimelineStarts,
    const int64_t* audioSourceStarts,
    const int64_t* audioDurations,
    const double* audioGainDb,
    const int64_t* audioFadeIns,
    const int64_t* audioFadeOuts,
    int32_t audioCount,
    int64_t minDuration
) {
    if (count < 0 || audioCount < 0 || (count == 0 && audioCount == 0)) {
        out->error = "A media sequence needs at least one clip";
        return;
    }
    if (count > 0 && (!assets || !starts || !durations)) {
        out->error = "A media sequence clip list is incomplete";
        return;
    }
    if (audioCount > 0 && (!audioAssets || !audioTimelineStarts || !audioSourceStarts || !audioDurations || !audioGainDb)) {
        out->error = "A media sequence audio clip list is incomplete";
        return;
    }
    bool anyVideo = false;
    for (int32_t i = 0; i < count; ++i) {
        if (durations[i] <= 0) {
            out->error = "A sequence clip needs a positive duration";
            return;
        }
        if (!assets[i]) {
            continue;
        }
        BxMediaAsset* src = getAsset(assets[i]);
        if (!src || !src->asset || !src->error.empty()) {
            out->error = "A sequence clip references an invalid or closed asset";
            return;
        }
        if (starts[i] < 0) {
            out->error = "A sequence clip needs a non-negative start and positive duration";
            return;
        }
        if (starts[i] + durations[i] > src->durationFlicks) {
            out->error = "A sequence clip range extends past the end of its asset";
            return;
        }
        if (!src->video.empty()) {
            anyVideo = true;
        }
    }
    bool anyAudio = false;
    for (int32_t j = 0; j < audioCount; ++j) {
        if (audioDurations[j] <= 0 || audioTimelineStarts[j] < 0 || audioSourceStarts[j] < 0) {
            out->error = "An audio sequence clip needs valid start and positive duration";
            return;
        }
        if (!audioAssets[j]) {
            continue;
        }
        BxMediaAsset* src = getAsset(audioAssets[j]);
        if (!src || !src->asset || !src->error.empty()) {
            out->error = "An audio sequence clip references an invalid or closed asset";
            return;
        }
        if (!src->audio.empty()) {
            anyAudio = true;
        }
    }
    if (!anyVideo && !anyAudio) {
        out->error = "The sequence holds no audio or video";
        return;
    }

    AVMutableComposition* composition = [[AVMutableComposition alloc] init];
    AVMutableCompositionTrack* videoTrack = anyVideo
        ? [composition addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid]
        : nil;

    BxMediaVideoTrack mergedVideo;
    bool hasVideoMeta = false;
    CMTime cursor = kCMTimeZero;
    int64_t cursorFlicks = 0;

    for (int32_t i = 0; i < count; ++i) {
        int64_t durFlicks = durations[i];
        CMTime dur = bxTimeFromFlicks(durFlicks);
        if (!assets[i]) {
            if (videoTrack) {
                [videoTrack insertEmptyTimeRange:CMTimeRangeMake(cursor, dur)];
            }
            cursor = CMTimeAdd(cursor, dur);
            cursorFlicks += durFlicks;
            continue;
        }
        BxMediaAsset* src = getAsset(assets[i]);
        int64_t startFlicks = starts[i];
        int64_t endFlicks = startFlicks + durFlicks;
        CMTime start = bxTimeFromFlicks(startFlicks);
        CMTimeRange range = CMTimeRangeMake(start, dur);

        if (videoTrack) {
            AVAssetTrack* srcVideo = [[src->asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
            if (srcVideo) {
                NSError* failure = nil;
                if (![videoTrack insertTimeRange:range ofTrack:srcVideo atTime:cursor error:&failure]) {
                    const char* text = [[failure localizedDescription] UTF8String];
                    out->error = text ? text : "Unable to add video clip to sequence";
                    [composition release];
                    return;
                }
                if (!hasVideoMeta && !src->video.empty()) {
                    mergedVideo = src->video.front();
                    mergedVideo.frameTimes.clear();
                    hasVideoMeta = true;
                }
                if (!src->video.empty()) {
                    const std::vector<int64_t>& srcFrames = src->video.front().frameTimes;
                    auto it = std::lower_bound(srcFrames.begin(), srcFrames.end(), startFlicks);
                    for (; it != srcFrames.end() && *it < endFlicks; ++it) {
                        int64_t mapped = cursorFlicks + (*it - startFlicks);
                        if (mergedVideo.frameTimes.empty() || mergedVideo.frameTimes.back() != mapped) {
                            mergedVideo.frameTimes.push_back(mapped);
                        }
                    }
                }
            } else {
                [videoTrack insertEmptyTimeRange:CMTimeRangeMake(cursor, dur)];
            }
        }

        bxMediaAssetRetain(src);
        out->sources.push_back(src);
        cursor = CMTimeAdd(cursor, dur);
        cursorFlicks += durFlicks;
    }

    int64_t maxEndFlicks = cursorFlicks;
    std::vector<BxMediaAudioTrack> audioMeta;
    for (int32_t j = 0; j < audioCount; ++j) {
        if (!audioAssets[j]) {
            continue;
        }
        BxMediaAsset* src = getAsset(audioAssets[j]);
        AVAssetTrack* srcAudio = [[src->asset tracksWithMediaType:AVMediaTypeAudio] firstObject];
        if (!srcAudio) {
            continue;
        }
        CMTime srcStart = bxTimeFromFlicks(audioSourceStarts[j]);
        CMTime wantedDur = bxTimeFromFlicks(audioDurations[j]);
        CMTimeRange trackRange = srcAudio.timeRange;
        CMTime trackEnd = CMTimeAdd(trackRange.start, trackRange.duration);
        CMTime aDur = wantedDur;
        if (CMTimeCompare(CMTimeAdd(srcStart, aDur), trackEnd) > 0) {
            aDur = CMTimeSubtract(trackEnd, srcStart);
        }
        if (CMTimeCompare(aDur, kCMTimeZero) <= 0) {
            continue;
        }
        AVMutableCompositionTrack* soundTrack = [composition addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
        CMTime atTime = bxTimeFromFlicks(audioTimelineStarts[j]);
        NSError* failure = nil;
        if (![soundTrack insertTimeRange:CMTimeRangeMake(srcStart, aDur) ofTrack:srcAudio atTime:atTime error:&failure]) {
            const char* text = [[failure localizedDescription] UTF8String];
            out->error = text ? text : "Unable to add sound clip to sequence";
            [composition release];
            return;
        }
        int64_t actualDurFlicks = bxFlicksFromTime(aDur);
        BxMediaAudioEnvelope env;
        env.atFlicks = audioTimelineStarts[j];
        env.durationFlicks = actualDurFlicks;
        env.gain = std::pow(10.0, audioGainDb[j] / 20.0);
        env.fadeInFlicks = audioFadeIns ? std::max<int64_t>(0, audioFadeIns[j]) : 0;
        env.fadeOutFlicks = audioFadeOuts ? std::max<int64_t>(0, audioFadeOuts[j]) : 0;
        out->audioTrackEnvelopes.push_back(env);
        bxMediaAssetRetain(src);
        out->sources.push_back(src);
        int64_t clipEndFlicks = audioTimelineStarts[j] + actualDurFlicks;
        if (clipEndFlicks > maxEndFlicks) {
            maxEndFlicks = clipEndFlicks;
        }
        if (!src->audio.empty()) {
            audioMeta.push_back(src->audio.front());
        }
    }

    if (minDuration > maxEndFlicks) {
        maxEndFlicks = minDuration;
    }

    out->asset = composition;
    out->durationFlicks = maxEndFlicks;
    out->duration = bxTimeFromFlicks(maxEndFlicks);
    if (hasVideoMeta) {
        out->video.push_back(std::move(mergedVideo));
    }
    for (BxMediaAudioTrack& tr : audioMeta) {
        out->audio.push_back(std::move(tr));
    }
}

extern "C" void*
brixMediaAssetCreateSequence(
    void* const* assets,
    const int64_t* starts,
    const int64_t* durations,
    int32_t count,
    void* const* audioAssets,
    const int64_t* audioTimelineStarts,
    const int64_t* audioSourceStarts,
    const int64_t* audioDurations,
    const double* audioGainDb,
    const int64_t* audioFadeIns,
    const int64_t* audioFadeOuts,
    int32_t audioCount,
    int64_t minDuration
) {
    BxMediaAsset* asset = new BxMediaAsset();
    @autoreleasepool {
        buildSequenceAsset(
            asset,
            assets,
            starts,
            durations,
            count,
            audioAssets,
            audioTimelineStarts,
            audioSourceStarts,
            audioDurations,
            audioGainDb,
            audioFadeIns,
            audioFadeOuts,
            audioCount,
            minDuration);
    }
    return asset;
}

extern "C" void
brixMediaAssetRetain(void* ptr) {
    bxMediaAssetRetain(getAsset(ptr));
}

extern "C" void
brixMediaAssetRelease(void* ptr) {
    bxMediaAssetRelease(getAsset(ptr));
}

extern "C" const char*
brixMediaAssetGetError(void* ptr) {
    BxMediaAsset* asset = getAsset(ptr);
    return asset ? asset->error.c_str() : "";
}

extern "C" int64_t
brixMediaAssetGetDuration(void* ptr) {
    BxMediaAsset* asset = getAsset(ptr);
    return asset ? asset->durationFlicks : 0;
}

extern "C" int32_t
brixMediaAssetGetVideoTrackCount(void* ptr) {
    BxMediaAsset* asset = getAsset(ptr);
    return asset ? static_cast<int32_t>(asset->video.size()) : 0;
}

extern "C" int32_t
brixMediaAssetGetAudioTrackCount(void* ptr) {
    BxMediaAsset* asset = getAsset(ptr);
    return asset ? static_cast<int32_t>(asset->audio.size()) : 0;
}

extern "C" const char*
brixMediaAssetVideoCodec(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->codec.c_str() : "";
}

extern "C" int32_t
brixMediaAssetVideoPixelWidth(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->pixelWidth : 0;
}

extern "C" int32_t
brixMediaAssetVideoPixelHeight(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->pixelHeight : 0;
}

extern "C" double
brixMediaAssetVideoDisplayWidth(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->displayWidth : 0;
}

extern "C" double
brixMediaAssetVideoDisplayHeight(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->displayHeight : 0;
}

extern "C" int32_t
brixMediaAssetVideoQuarterTurns(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->quarterTurns : 0;
}

extern "C" bool
brixMediaAssetVideoIsMirrored(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->isMirrored : false;
}

extern "C" int64_t
brixMediaAssetVideoRateNumerator(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->rateNumerator : 0;
}

extern "C" int64_t
brixMediaAssetVideoRateDenominator(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->rateDenominator : 1;
}

extern "C" bool
brixMediaAssetVideoHasAlpha(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->hasAlpha : false;
}

extern "C" const char*
brixMediaAssetVideoColorPrimaries(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->primaries.c_str() : "";
}

extern "C" const char*
brixMediaAssetVideoTransferFunction(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->transfer.c_str() : "";
}

extern "C" const char*
brixMediaAssetVideoColorMatrix(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? video->matrix.c_str() : "";
}

extern "C" int64_t
brixMediaAssetVideoFrameCount(void* ptr, int32_t track) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? static_cast<int64_t>(video->frameTimes.size()) : 0;
}

extern "C" int64_t
brixMediaAssetVideoFrameTime(void* ptr, int32_t track, int64_t index) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    if (!video || index < 0 || static_cast<size_t>(index) >= video->frameTimes.size()) {
        return -1;
    }
    return video->frameTimes[static_cast<size_t>(index)];
}

extern "C" int64_t
brixMediaAssetVideoFrameIndexAt(void* ptr, int32_t track, int64_t time) {
    const BxMediaVideoTrack* video = getVideoTrack(ptr, track);
    return video ? bxMediaFrameIndexAt(*video, time) : -1;
}

extern "C" const char*
brixMediaAssetAudioCodec(void* ptr, int32_t track) {
    const BxMediaAudioTrack* audio = getAudioTrack(ptr, track);
    return audio ? audio->codec.c_str() : "";
}

extern "C" double
brixMediaAssetAudioSampleRate(void* ptr, int32_t track) {
    const BxMediaAudioTrack* audio = getAudioTrack(ptr, track);
    return audio ? audio->sampleRate : 0;
}

extern "C" int32_t
brixMediaAssetAudioChannels(void* ptr, int32_t track) {
    const BxMediaAudioTrack* audio = getAudioTrack(ptr, track);
    return audio ? audio->channels : 0;
}

extern "C" void*
brixMediaAssetCopyImage(void* ptr, int64_t time, int32_t maxPixelSize, bool exact) {
    BxMediaAsset* asset = getAsset(ptr);
    if (!asset || !asset->asset || asset->video.empty() || !asset->error.empty()) {
        return nullptr;
    }
    const std::vector<int64_t>& frames = asset->video.front().frameTimes;
    int64_t wanted = std::max<int64_t>(0, time);
    if (!frames.empty() && wanted > frames.back()) {
        wanted = frames.back();
    }
    void* canvas = nullptr;
    @autoreleasepool {
        AVAssetImageGenerator* generator = [[[AVAssetImageGenerator alloc] initWithAsset:asset->asset] autorelease];
        generator.appliesPreferredTrackTransform = YES;
        if (maxPixelSize > 0) {
            generator.maximumSize = CGSizeMake(maxPixelSize, maxPixelSize);
        }
        CMTime tolerance = exact ? kCMTimeZero : kCMTimePositiveInfinity;
        generator.requestedTimeToleranceBefore = tolerance;
        generator.requestedTimeToleranceAfter = tolerance;
        __block CGImageRef found = nullptr;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [generator generateCGImageAsynchronouslyForTime:bxTimeFromFlicks(wanted)
            completionHandler:^(CGImageRef image, CMTime, NSError*) {
                if (image) {
                    found = CGImageRetain(image);
                }
                dispatch_semaphore_signal(done);
            }];
        long late = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, kBxLoadTimeoutSeconds * NSEC_PER_SEC));
        dispatch_release(done);
        if (!late && found) {
            canvas = canvasFromImage(found);
            CGImageRelease(found);
        }
    }
    return canvas;
}

extern "C" int64_t
brixMediaAssetReadAudioPCM(
    void* ptr,
    int64_t startFlicks,
    int64_t durationFlicks,
    double sampleRate,
    int32_t channels,
    float* outSamples,
    int64_t maxFrames
) {
    BxMediaAsset* asset = getAsset(ptr);
    if (!asset || !asset->asset || !asset->error.empty() || asset->audio.empty()) {
        return 0;
    }
    if (!outSamples || maxFrames <= 0 || sampleRate < 8000.0 || channels < 1 || channels > 8) {
        return -1;
    }
    int64_t writtenFrames = 0;
    @autoreleasepool {
        NSArray<AVAssetTrack*>* tracks = [asset->asset tracksWithMediaType:AVMediaTypeAudio];
        if ([tracks count] == 0) {
            return 0;
        }
        NSError* failure = nil;
        AVAssetReader* reader = [[[AVAssetReader alloc] initWithAsset:asset->asset error:&failure] autorelease];
        if (!reader) {
            return -1;
        }
        if (startFlicks > 0 || durationFlicks > 0) {
            CMTime start = bxTimeFromFlicks(std::max<int64_t>(0, startFlicks));
            CMTime dur = durationFlicks > 0 ? bxTimeFromFlicks(durationFlicks) : kCMTimePositiveInfinity;
            reader.timeRange = CMTimeRangeMake(start, dur);
        }
        NSDictionary* settings = @{
            AVFormatIDKey: @(kAudioFormatLinearPCM),
            AVSampleRateKey: @(sampleRate),
            AVNumberOfChannelsKey: @(channels),
            AVLinearPCMBitDepthKey: @32,
            AVLinearPCMIsFloatKey: @YES,
            AVLinearPCMIsBigEndianKey: @NO,
            AVLinearPCMIsNonInterleaved: @NO,
        };
        AVAssetReaderAudioMixOutput* output = [AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:tracks audioSettings:settings];
        output.alwaysCopiesSampleData = NO;
        AVAudioMix* mix = bxMediaAssetCreateAudioMix(asset->asset, asset->audioTrackEnvelopes);
        if (mix) {
            output.audioMix = mix;
        }
        if (![reader canAddOutput:output]) {
            return -1;
        }
        [reader addOutput:output];
        if (![reader startReading]) {
            return -1;
        }
        size_t bytesPerFrame = static_cast<size_t>(channels) * sizeof(float);
        while (writtenFrames < maxFrames) {
            @autoreleasepool {
                CMSampleBufferRef sample = [output copyNextSampleBuffer];
                if (!sample) {
                    break;
                }
                CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
                if (block) {
                    size_t totalLength = 0;
                    char* dataPtr = nullptr;
                    if (CMBlockBufferGetDataPointer(block, 0, nullptr, &totalLength, &dataPtr) == kCMBlockBufferNoErr && dataPtr && totalLength >= bytesPerFrame) {
                        int64_t framesInBlock = static_cast<int64_t>(totalLength / bytesPerFrame);
                        int64_t takeFrames = std::min(framesInBlock, maxFrames - writtenFrames);
                        std::memcpy(
                            outSamples + static_cast<size_t>(writtenFrames) * static_cast<size_t>(channels),
                            dataPtr,
                            static_cast<size_t>(takeFrames) * bytesPerFrame);
                        writtenFrames += takeFrames;
                    } else if (CMBlockBufferIsRangeContiguous(block, 0, 0) == false) {
                        size_t len = CMBlockBufferGetDataLength(block);
                        int64_t framesInBlock = static_cast<int64_t>(len / bytesPerFrame);
                        int64_t takeFrames = std::min(framesInBlock, maxFrames - writtenFrames);
                        if (takeFrames > 0) {
                            CMBlockBufferCopyDataBytes(
                                block,
                                0,
                                static_cast<size_t>(takeFrames) * bytesPerFrame,
                                outSamples + static_cast<size_t>(writtenFrames) * static_cast<size_t>(channels));
                            writtenFrames += takeFrames;
                        }
                    }
                }
                CFRelease(sample);
            }
        }
        if (reader.status == AVAssetReaderStatusReading) {
            [reader cancelReading];
        } else if (reader.status == AVAssetReaderStatusFailed) {
            return -1;
        }
    }
    return writtenFrames;
}
