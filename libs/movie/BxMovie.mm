#include "include/BxMovie.h"
#include "BxGraphics/BxGraphics.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <CoreGraphics/CoreGraphics.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <string>
#include <unistd.h>
#include <vector>

static std::atomic<uint64_t> gMovieTempCounter{0};

static const int32_t kMovieMinTimescale = 600;
static const useconds_t kMovieBackpressurePause = 1000;
static const int32_t kMovieBackpressureLimit = 30000;
static const int32_t kMovieAudioDrainFrames = 4096;
static const double kMovieBitsPerPixel = 0.2;

struct BxMovie {
    std::mutex mutex;
    AVAssetWriter* writer = nil;
    AVAssetWriterInput* videoInput = nil;
    AVAssetWriterInputPixelBufferAdaptor* adaptor = nil;
    AVAssetWriterInput* audioInput = nil;
    CMAudioFormatDescriptionRef audioFormat = nullptr;
    CGColorSpaceRef colorSpace = nullptr;
    std::shared_ptr<std::atomic<bool>> written;
    int32_t width = 0;
    int32_t height = 0;
    int32_t timescale = 0;
    int64_t frameDuration = 0;
    int64_t frameCount = 0;
    bool hasAudio = false;
    int32_t audioSampleRate = 0;
    int32_t audioChannels = 0;
    int64_t audioFrameCount = 0;
    std::vector<float> pendingAudio;
    size_t pendingAudioOffset = 0;
    bool videoFinished = false;
    bool audioEnded = false;
    bool audioFinished = false;
    uint32_t status = kBxMovieClosed;
    std::string destPath;
    std::string tempPath;
    std::string error;
};

static std::string
movieMakeTempPath(const std::string& destPath) {
    size_t slash = destPath.find_last_of('/');
    std::string dir = (slash == std::string::npos) ? "." : (slash == 0 ? "/" : destPath.substr(0, slash));
    std::string name = (slash == std::string::npos) ? destPath : destPath.substr(slash + 1);
    uint64_t seq = gMovieTempCounter.fetch_add(1) + 1;
    std::string prefix = (dir == "/") ? "/." : (dir + "/.");
    return prefix + name + ".tmp." + std::to_string(static_cast<long long>(getpid())) + "." + std::to_string(seq) + ".mp4";
}

static BxMovie*
getMovie(void* ptr) {
    return static_cast<BxMovie*>(ptr);
}

static int64_t
movieGcd(int64_t a, int64_t b) {
    a = a < 0 ? -a : a;
    b = b < 0 ? -b : b;
    while (b) {
        int64_t rest = a % b;
        a = b;
        b = rest;
    }
    return a ? a : 1;
}

static void
movieCloseLocked(BxMovie* movie) {
    [movie->adaptor release];
    [movie->videoInput release];
    [movie->audioInput release];
    [movie->writer release];
    if (movie->audioFormat) {
        CFRelease(movie->audioFormat);
        movie->audioFormat = nullptr;
    }
    movie->adaptor = nil;
    movie->videoInput = nil;
    movie->audioInput = nil;
    movie->writer = nil;
    movie->pendingAudio.clear();
    movie->pendingAudioOffset = 0;
}

static void
movieFailLocked(BxMovie* movie, NSString* fallback) {
    NSError* failure = [movie->writer error];
    if (failure) {
        NSString* desc = [failure localizedDescription] ?: fallback;
        NSString* reason = [failure localizedFailureReason];
        NSError* underlying = [[failure userInfo] objectForKey:NSUnderlyingErrorKey];
        NSMutableString* full = [NSMutableString stringWithString:desc];
        if (reason && [reason length] > 0) {
            [full appendFormat:@": %@", reason];
        }
        if (underlying) {
            [full appendFormat:@" (%@ %ld)", [underlying domain], static_cast<long>([underlying code])];
        } else {
            [full appendFormat:@" (%@ %ld)", [failure domain], static_cast<long>([failure code])];
        }
        movie->error = [full UTF8String] ?: "";
    } else {
        movie->error = [fallback UTF8String] ?: "";
    }
    movie->status = kBxMovieFailed;
}

static void
movieDiscardLocked(BxMovie* movie) {
    if (movie->writer && [movie->writer status] == AVAssetWriterStatusWriting) {
        [movie->writer cancelWriting];
    }
    movieCloseLocked(movie);
    if (!movie->tempPath.empty()) {
        ::unlink(movie->tempPath.c_str());
    }
}

static void
movieSettleLocked(BxMovie* movie) {
    if (movie->status == kBxMovieWriting) {
        if (!movie->writer) {
            movieFailLocked(movie, @"The movie writer is closed");
            return;
        }
        AVAssetWriterStatus writerStatus = [movie->writer status];
        if (writerStatus == AVAssetWriterStatusFailed || writerStatus == AVAssetWriterStatusCancelled) {
            movieFailLocked(movie, @"The encoder failed");
            movieDiscardLocked(movie);
        }
        return;
    }
    if (movie->status != kBxMovieSaving || !movie->written || !movie->written->load()) {
        return;
    }
    if ([movie->writer status] == AVAssetWriterStatusCompleted) {
        movieCloseLocked(movie);
        if (::rename(movie->tempPath.c_str(), movie->destPath.c_str()) == 0) {
            movie->status = kBxMovieSaved;
        } else {
            const char* reason = std::strerror(errno);
            movie->error = reason ? std::string("The movie could not replace the destination: ") + reason : "The movie could not replace the destination";
            ::unlink(movie->tempPath.c_str());
            movie->status = kBxMovieFailed;
        }
    } else {
        movieFailLocked(movie, @"The movie could not be saved");
        movieDiscardLocked(movie);
    }
}

extern "C" void*
brixMovieCreate(
    const char* path,
    int32_t width,
    int32_t height,
    int64_t fpsNumerator,
    int64_t fpsDenominator,
    double audioSampleRate,
    int32_t audioChannels
) {
    BxMovie* movie = new BxMovie();
    movie->width = width;
    movie->height = height;
    movie->colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    movie->status = kBxMovieFailed;

    @autoreleasepool {
        if (!path || !path[0] || width < 2 || height < 2 || (width % 2) || (height % 2)) {
            movie->error = "A movie needs a path and an even width and height";
            return movie;
        }
        if (fpsNumerator <= 0 || fpsDenominator <= 0) {
            movie->error = "A movie needs a positive rational frame rate";
            return movie;
        }
        int64_t divisor = movieGcd(fpsNumerator, fpsDenominator);
        int64_t num = fpsNumerator / divisor;
        int64_t den = fpsDenominator / divisor;
        if (num > std::numeric_limits<int32_t>::max()) {
            double rate = static_cast<double>(num) / static_cast<double>(den);
            num = std::max<int64_t>(1, llround(rate * 1000.0));
            den = 1000;
            divisor = movieGcd(num, den);
            num /= divisor;
            den /= divisor;
        }
        int64_t mult = 1;
        if (num < kMovieMinTimescale) {
            mult = (kMovieMinTimescale + num - 1) / num;
            if (num * mult > std::numeric_limits<int32_t>::max()) {
                mult = 1;
            }
        }
        movie->timescale = static_cast<int32_t>(num * mult);
        movie->frameDuration = den * mult;
        double rate = std::max(static_cast<double>(num) / static_cast<double>(den), 1.0);

        bool wantsAudio = audioSampleRate > 0.0 || audioChannels > 0;
        if (wantsAudio) {
            if (audioSampleRate < 8000.0 || audioSampleRate > 192000.0 || audioChannels < 1 || audioChannels > 8) {
                movie->error = "A movie audio track needs a valid sample rate and channel count";
                return movie;
            }
            movie->hasAudio = true;
            movie->audioSampleRate = static_cast<int32_t>(lround(audioSampleRate));
            movie->audioChannels = audioChannels;
        }

        movie->destPath = path;
        movie->tempPath = movieMakeTempPath(movie->destPath);
        ::unlink(movie->tempPath.c_str());

        NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:movie->tempPath.c_str()]];

        NSError* failure = nil;
        movie->writer = [[AVAssetWriter alloc] initWithURL:url fileType:AVFileTypeMPEG4 error:&failure];
        if (!movie->writer) {
            movie->error = [[failure localizedDescription] UTF8String] ?: "The movie file could not be created";
            return movie;
        }
        movie->writer.shouldOptimizeForNetworkUse = YES;

        NSDictionary* compression = @{
            AVVideoAverageBitRateKey: @(static_cast<double>(width) * height * rate * kMovieBitsPerPixel),
            AVVideoMaxKeyFrameIntervalDurationKey: @2.0,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        };
        NSDictionary* color = @{
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        };
        NSDictionary* settings = @{
            AVVideoCodecKey: AVVideoCodecTypeH264,
            AVVideoWidthKey: @(width),
            AVVideoHeightKey: @(height),
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: color,
        };
        if (![movie->writer canApplyOutputSettings:settings forMediaType:AVMediaTypeVideo]) {
            movie->error = "This size cannot be encoded as H.264";
            movieDiscardLocked(movie);
            return movie;
        }
        movie->videoInput = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeVideo outputSettings:settings];
        movie->videoInput.expectsMediaDataInRealTime = NO;
        movie->videoInput.mediaTimeScale = movie->timescale;
        NSDictionary* buffers = @{
            (NSString*)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (NSString*)kCVPixelBufferWidthKey: @(width),
            (NSString*)kCVPixelBufferHeightKey: @(height),
        };
        movie->adaptor = [[AVAssetWriterInputPixelBufferAdaptor alloc]
            initWithAssetWriterInput:movie->videoInput
            sourcePixelBufferAttributes:buffers];
        [movie->writer addInput:movie->videoInput];

        if (movie->hasAudio) {
            int32_t bitRate = movie->audioChannels == 1 ? 96000 : 192000;
            NSDictionary* audioSettings = @{
                AVFormatIDKey: @(kAudioFormatMPEG4AAC),
                AVSampleRateKey: @(static_cast<double>(movie->audioSampleRate)),
                AVNumberOfChannelsKey: @(movie->audioChannels),
                AVEncoderBitRateKey: @(bitRate),
            };
            if (![movie->writer canApplyOutputSettings:audioSettings forMediaType:AVMediaTypeAudio]) {
                movie->error = "This audio format cannot be encoded as AAC";
                movieDiscardLocked(movie);
                return movie;
            }
            AudioStreamBasicDescription pcm{};
            pcm.mSampleRate = static_cast<Float64>(movie->audioSampleRate);
            pcm.mFormatID = kAudioFormatLinearPCM;
            pcm.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
            pcm.mFramesPerPacket = 1;
            pcm.mChannelsPerFrame = static_cast<UInt32>(movie->audioChannels);
            pcm.mBitsPerChannel = 32;
            pcm.mBytesPerFrame = static_cast<UInt32>(sizeof(float) * movie->audioChannels);
            pcm.mBytesPerPacket = pcm.mBytesPerFrame;
            OSStatus fmtStatus = CMAudioFormatDescriptionCreate(
                kCFAllocatorDefault,
                &pcm,
                0,
                nullptr,
                0,
                nullptr,
                nullptr,
                &movie->audioFormat);
            if (fmtStatus != noErr || !movie->audioFormat) {
                movie->error = "Unable to describe audio PCM format";
                movieDiscardLocked(movie);
                return movie;
            }
            movie->audioInput = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeAudio outputSettings:audioSettings];
            movie->audioInput.expectsMediaDataInRealTime = NO;
            [movie->writer addInput:movie->audioInput];
        }

        if (![movie->writer startWriting]) {
            movieFailLocked(movie, @"The movie could not be started");
            movieDiscardLocked(movie);
            return movie;
        }
        [movie->writer startSessionAtSourceTime:kCMTimeZero];
        movie->status = kBxMovieWriting;
    }
    return movie;
}

extern "C" void
brixMovieRelease(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return;
    }
    brixMovieCancel(movie);
    CGColorSpaceRelease(movie->colorSpace);
    delete movie;
}

extern "C" uint32_t
brixMovieGetStatus(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return kBxMovieClosed;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    @autoreleasepool {
        movieSettleLocked(movie);
    }
    return movie->status;
}

static bool
movieAppendAudioChunkLocked(BxMovie* movie, const float* source, int32_t frameCount) {
    size_t byteCount = static_cast<size_t>(frameCount) * static_cast<size_t>(movie->audioChannels) * sizeof(float);
    CMBlockBufferRef blockBuffer = nullptr;
    OSStatus blockStatus = CMBlockBufferCreateWithMemoryBlock(
        kCFAllocatorDefault,
        nullptr,
        byteCount,
        kCFAllocatorDefault,
        nullptr,
        0,
        byteCount,
        kCMBlockBufferAssureMemoryNowFlag,
        &blockBuffer);
    if (blockStatus != noErr || !blockBuffer) {
        movieFailLocked(movie, @"The encoder has no room for audio");
        movieDiscardLocked(movie);
        return false;
    }
    OSStatus replaceStatus = CMBlockBufferReplaceDataBytes(source, blockBuffer, 0, byteCount);
    if (replaceStatus != noErr) {
        CFRelease(blockBuffer);
        movieFailLocked(movie, @"Audio samples could not be buffered");
        movieDiscardLocked(movie);
        return false;
    }
    CMTime pts = CMTimeMake(movie->audioFrameCount, movie->audioSampleRate);
    CMSampleBufferRef sampleBuffer = nullptr;
    OSStatus sampleStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        kCFAllocatorDefault,
        blockBuffer,
        movie->audioFormat,
        static_cast<CMItemCount>(frameCount),
        pts,
        nullptr,
        &sampleBuffer);
    CFRelease(blockBuffer);
    if (sampleStatus != noErr || !sampleBuffer) {
        movieFailLocked(movie, @"Audio sample buffer could not be created");
        movieDiscardLocked(movie);
        return false;
    }
    BOOL appended = [movie->audioInput appendSampleBuffer:sampleBuffer];
    CFRelease(sampleBuffer);
    if (!appended) {
        movieFailLocked(movie, @"Audio could not be encoded");
        movieDiscardLocked(movie);
        return false;
    }
    movie->audioFrameCount += frameCount;
    return true;
}

static bool
movieDrainAudioLocked(BxMovie* movie) {
    if (movie->status != kBxMovieWriting || !movie->audioInput || !movie->audioFormat || movie->audioFinished) {
        return true;
    }
    size_t channels = static_cast<size_t>(movie->audioChannels);
    while (movie->status == kBxMovieWriting && movie->audioInput && !movie->audioFinished) {
        size_t remainingSamples = movie->pendingAudio.size() - movie->pendingAudioOffset;
        size_t remainingFrames = channels > 0 ? remainingSamples / channels : 0;
        if (remainingFrames == 0) {
            movie->pendingAudio.clear();
            movie->pendingAudioOffset = 0;
            if (movie->audioEnded) {
                [movie->audioInput markAsFinished];
                movie->audioFinished = true;
            }
            return true;
        }
        if (![movie->audioInput isReadyForMoreMediaData]) {
            return true;
        }
        int32_t chunkFrames = static_cast<int32_t>(std::min<size_t>(remainingFrames, static_cast<size_t>(kMovieAudioDrainFrames)));
        const float* source = movie->pendingAudio.data() + movie->pendingAudioOffset;
        if (!movieAppendAudioChunkLocked(movie, source, chunkFrames)) {
            return false;
        }
        movie->pendingAudioOffset += static_cast<size_t>(chunkFrames) * channels;
        if (movie->pendingAudioOffset >= movie->pendingAudio.size()) {
            movie->pendingAudio.clear();
            movie->pendingAudioOffset = 0;
        } else if (movie->pendingAudioOffset > static_cast<size_t>(kMovieAudioDrainFrames) * channels * 16) {
            movie->pendingAudio.erase(movie->pendingAudio.begin(), movie->pendingAudio.begin() + static_cast<ptrdiff_t>(movie->pendingAudioOffset));
            movie->pendingAudioOffset = 0;
        }
    }
    return movie->status == kBxMovieWriting;
}

extern "C" bool
brixMovieIsReady(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    @autoreleasepool {
        movieSettleLocked(movie);
        movieDrainAudioLocked(movie);
        if (movie->status != kBxMovieWriting || !movie->videoInput || movie->videoFinished) {
            return false;
        }
        return [movie->videoInput isReadyForMoreMediaData];
    }
}

extern "C" bool
brixMovieIsAudioReady(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    @autoreleasepool {
        movieSettleLocked(movie);
        movieDrainAudioLocked(movie);
        if (movie->status != kBxMovieWriting || !movie->audioInput || movie->audioFinished || movie->audioEnded) {
            return false;
        }
        return true;
    }
}

extern "C" bool
brixMovieHasAudio(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    return movie->hasAudio;
}

extern "C" int64_t
brixMovieGetFrameCount(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return 0;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    return movie->frameCount;
}

extern "C" int64_t
brixMovieGetAudioFrameCount(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return 0;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    int64_t pending = 0;
    if (movie->audioChannels > 0 && movie->pendingAudio.size() > movie->pendingAudioOffset) {
        pending = static_cast<int64_t>((movie->pendingAudio.size() - movie->pendingAudioOffset) / static_cast<size_t>(movie->audioChannels));
    }
    return movie->audioFrameCount + pending;
}

extern "C" const char*
brixMovieGetError(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return "";
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    return movie->error.c_str();
}

extern "C" bool
brixMovieAppendCanvas(void* ptr, void* canvas) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }

    std::unique_lock<std::mutex> guard(movie->mutex);
    if (movie->status != kBxMovieWriting || !movie->videoInput || movie->videoFinished) {
        return false;
    }

    @autoreleasepool {
        if (!movieDrainAudioLocked(movie)) {
            return false;
        }
        int32_t waited = 0;
        while (movie->status == kBxMovieWriting && movie->videoInput && !movie->videoFinished &&
               ![movie->videoInput isReadyForMoreMediaData]) {
            movieSettleLocked(movie);
            if (!movieDrainAudioLocked(movie)) {
                return false;
            }
            if (movie->status != kBxMovieWriting) {
                return false;
            }
            if ([movie->videoInput isReadyForMoreMediaData]) {
                break;
            }
            if ([movie->writer status] != AVAssetWriterStatusWriting || waited >= kMovieBackpressureLimit) {
                movieFailLocked(movie, @"The encoder stopped accepting frames");
                movieDiscardLocked(movie);
                return false;
            }
            guard.unlock();
            usleep(kMovieBackpressurePause);
            guard.lock();
            waited += 1;
        }
        if (movie->status != kBxMovieWriting || !movie->videoInput || movie->videoFinished) {
            return false;
        }

        CGImageRef image = static_cast<CGImageRef>(brixGraphicsCanvasCreateCGImage(canvas));
        if (!image) {
            movieFailLocked(movie, @"The frame has no pixels");
            movieDiscardLocked(movie);
            return false;
        }

        CVPixelBufferRef buffer = nullptr;
        CVPixelBufferPoolRef pool = [movie->adaptor pixelBufferPool];
        if (!pool || CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) != kCVReturnSuccess) {
            CGImageRelease(image);
            movieFailLocked(movie, @"The encoder has no room for a frame");
            movieDiscardLocked(movie);
            return false;
        }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, movie->colorSpace, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(
            buffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(
            buffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB,
            kCVAttachmentMode_ShouldPropagate);

        CVPixelBufferLockBaseAddress(buffer, 0);
        CGContextRef context = CGBitmapContextCreate(
            CVPixelBufferGetBaseAddress(buffer),
            movie->width,
            movie->height,
            8,
            CVPixelBufferGetBytesPerRow(buffer),
            movie->colorSpace,
            static_cast<uint32_t>(kCGImageAlphaNoneSkipFirst) | static_cast<uint32_t>(kCGBitmapByteOrder32Little));
        CGRect frame = CGRectMake(0, 0, movie->width, movie->height);
        CGContextSetRGBFillColor(context, 1, 1, 1, 1);
        CGContextFillRect(context, frame);
        CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
        CGContextDrawImage(context, frame, image);
        CGContextRelease(context);
        CVPixelBufferUnlockBaseAddress(buffer, 0);
        CGImageRelease(image);

        CMTime time = CMTimeMake(movie->frameCount * movie->frameDuration, movie->timescale);
        BOOL appended = [movie->adaptor appendPixelBuffer:buffer withPresentationTime:time];
        CVPixelBufferRelease(buffer);
        if (!appended) {
            movieFailLocked(movie, @"A frame could not be encoded");
            movieDiscardLocked(movie);
            return false;
        }
        movie->frameCount += 1;
        if (!movieDrainAudioLocked(movie)) {
            return false;
        }
    }
    return true;
}

extern "C" bool
brixMovieAppendAudio(void* ptr, const float* samples, int32_t frameOffset, int32_t frameCount) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }
    if (frameCount <= 0) {
        return true;
    }
    if (!samples || frameOffset < 0) {
        std::lock_guard<std::mutex> guard(movie->mutex);
        movieFailLocked(movie, @"Audio buffer is invalid");
        movieDiscardLocked(movie);
        return false;
    }

    std::lock_guard<std::mutex> guard(movie->mutex);
    if (movie->status != kBxMovieWriting || !movie->audioInput || !movie->audioFormat || movie->audioFinished || movie->audioEnded) {
        return false;
    }

    @autoreleasepool {
        movieSettleLocked(movie);
        if (movie->status != kBxMovieWriting) {
            return false;
        }
        size_t channels = static_cast<size_t>(movie->audioChannels);
        const float* source = samples + static_cast<size_t>(frameOffset) * channels;
        size_t sampleCount = static_cast<size_t>(frameCount) * channels;
        movie->pendingAudio.insert(movie->pendingAudio.end(), source, source + sampleCount);
        if (!movieDrainAudioLocked(movie)) {
            return false;
        }
    }
    return true;
}

extern "C" bool
brixMovieFinishVideo(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    if (movie->status != kBxMovieWriting || !movie->videoInput) {
        return false;
    }
    @autoreleasepool {
        if (!movie->videoFinished) {
            [movie->videoInput markAsFinished];
            movie->videoFinished = true;
        }
        if (!movieDrainAudioLocked(movie)) {
            return false;
        }
    }
    return true;
}

extern "C" bool
brixMovieFinishAudio(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }
    std::lock_guard<std::mutex> guard(movie->mutex);
    if (movie->status != kBxMovieWriting || !movie->audioInput) {
        return false;
    }
    @autoreleasepool {
        movie->audioEnded = true;
        if (!movieDrainAudioLocked(movie)) {
            return false;
        }
    }
    return true;
}

extern "C" bool
brixMovieFinish(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return false;
    }
    std::unique_lock<std::mutex> guard(movie->mutex);
    @autoreleasepool {
        movieSettleLocked(movie);
        if (movie->status != kBxMovieWriting) {
            return false;
        }
        if (movie->videoInput && !movie->videoFinished) {
            [movie->videoInput markAsFinished];
            movie->videoFinished = true;
        }
        if (movie->audioInput) {
            movie->audioEnded = true;
            int32_t waited = 0;
            while (movie->status == kBxMovieWriting && !movie->audioFinished) {
                movieSettleLocked(movie);
                if (!movieDrainAudioLocked(movie)) {
                    return false;
                }
                if (movie->status != kBxMovieWriting || movie->audioFinished) {
                    break;
                }
                if ([movie->writer status] != AVAssetWriterStatusWriting || waited >= kMovieBackpressureLimit) {
                    movieFailLocked(movie, @"The encoder stopped accepting audio while finishing");
                    movieDiscardLocked(movie);
                    return false;
                }
                guard.unlock();
                usleep(kMovieBackpressurePause);
                guard.lock();
                waited += 1;
            }
            if (movie->status != kBxMovieWriting) {
                return false;
            }
        }
        std::shared_ptr<std::atomic<bool>> written = std::make_shared<std::atomic<bool>>(false);
        movie->written = written;
        movie->status = kBxMovieSaving;
        CMTime endTime = CMTimeMake(movie->frameCount * movie->frameDuration, movie->timescale);
        if (movie->audioInput && movie->audioFrameCount > 0) {
            CMTime audioEnd = CMTimeMake(movie->audioFrameCount, movie->audioSampleRate);
            if (movie->frameCount == 0 || CMTimeCompare(audioEnd, endTime) > 0) {
                endTime = audioEnd;
            }
        }
        [movie->writer endSessionAtSourceTime:endTime];
        [movie->writer finishWritingWithCompletionHandler:^{
            written->store(true);
        }];
    }
    return true;
}

extern "C" void
brixMovieCancel(void* ptr) {
    BxMovie* movie = getMovie(ptr);
    if (!movie) {
        return;
    }
    std::unique_lock<std::mutex> guard(movie->mutex);
    @autoreleasepool {
        int32_t waited = 0;
        while (movie->status == kBxMovieSaving && movie->written && !movie->written->load() && waited < kMovieBackpressureLimit) {
            guard.unlock();
            usleep(kMovieBackpressurePause);
            guard.lock();
            waited += 1;
        }
        if (movie->status == kBxMovieWriting || movie->status == kBxMovieSaving) {
            movieDiscardLocked(movie);
            movie->status = kBxMovieClosed;
        }
    }
}
