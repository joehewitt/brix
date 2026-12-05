#include "include/BxMediaAsset.h"
#include "BxMediaAssetState.h"
#include "BxGraphics/BxGraphics.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dispatch/dispatch.h>

#include <algorithm>
#include <cmath>
#include <limits>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const int64_t kBxLoadTimeoutSeconds = 30;
static const double kBxRateTolerance = 0.005;
static const double kBxVariableRateFactor = 1.5;
static const int64_t kBxNominalRates[] = {24, 25, 30, 48, 50, 60, 90, 100, 120, 240};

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

static bool
waitForKeys(id<AVAsynchronousKeyValueLoading> object, NSArray<NSString*>* keys, std::string& error) {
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
    if (times.empty()) {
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
    if (!waitForKeys(track, keys, asset->error)) {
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
    out.isMirrored = transform.a * transform.d - transform.b * transform.c < 0;
    double angle = out.isMirrored ? atan2(-transform.b, -transform.a) : atan2(transform.b, transform.a);
    int32_t turns = static_cast<int32_t>(lround(angle / M_PI_2));
    out.quarterTurns = ((turns % 4) + 4) % 4;
    out.hasAlpha = [track hasMediaCharacteristic:AVMediaCharacteristicContainsAlphaChannel];
    inspectRate(track, out);
    inspectFrameTimes(track, asset, out);
    asset->video.push_back(out);
    return true;
}

static bool
inspectAudio(AVAssetTrack* track, BxMediaAsset* asset) {
    if (!waitForKeys(track, @[@"formatDescriptions"], asset->error)) {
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
    if (!waitForKeys(asset->asset, @[@"tracks", @"duration", @"playable"], asset->error)) {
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
            completionHandler:^(CGImageRef image, CMTime actual, NSError* failure) {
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
