#include "BxMediaRenditionState.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <CoreGraphics/CoreGraphics.h>
#include <fcntl.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstring>
#include <iterator>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const mode_t kBxImageFileMode = 0666;
static const size_t kBxBoxTypeSize = 4;
static const double kBxSmallestEmbeddedShare = 0.9;
static const double kBxPosterSeconds = 1.0;
static const double kBxPosterToleranceSeconds = 0.5;

static BxRendition*
getRendition(void* pointer) {
    return static_cast<BxRendition*>(pointer);
}

void
bxRenditionRelease(BxRendition* rendition) {
    if (rendition && rendition->references.fetch_sub(1, std::memory_order_acq_rel) == 1) {
        delete rendition;
    }
}

static int32_t
statusOf(NSError* error, int32_t fallback) {
    if (![error.domain isEqualToString:AVFoundationErrorDomain]) {
        return fallback;
    }
    switch (error.code) {
        case AVErrorFileFormatNotRecognized:
        case AVErrorDecoderNotFound:
        case AVErrorContentIsProtected:
        case AVErrorContentIsNotAuthorized:
        case AVErrorOperationNotSupportedForAsset:
        case AVErrorIncompatibleAsset:
            return kBxRenditionUnsupported;
        case AVErrorFileFailedToParse:
        case AVErrorDecodeFailed:
        case AVErrorUndecodableMediaData:
            return kBxRenditionDamaged;
        case AVErrorDiskFull:
            return kBxRenditionUnwritable;
        default:
            return fallback;
    }
}

BxRenditionOutcome
bxRenditionOutcomeOf(NSError* error, int32_t status, const char* fallback) {
    if (!error) {
        return BxRenditionOutcome(status, fallback);
    }
    NSError* cause = error.userInfo[NSUnderlyingErrorKey] ?: error;
    NSString* reason = error.localizedFailureReason;
    NSString* text = [NSString stringWithFormat:@"%@%@%@ (%@ %ld)",
        error.localizedDescription ?: @(fallback),
        reason.length ? @": " : @"",
        reason ?: @"",
        cause.domain,
        static_cast<long>(cause.code)];
    return BxRenditionOutcome(statusOf(error, status), text.UTF8String ?: fallback);
}

BxRenditionOutcome
bxRenditionOutcomeOf(NSException* exception) {
    return BxRenditionOutcome(kBxRenditionFailed, exception.reason.UTF8String ?: "The system refused the conversion");
}

static bool
isNamedAsBox(const char* type) {
    static const char* const boxes[] = {"ftyp", "moov", "mdat", "wide", "free", "skip", "pnot"};
    return std::any_of(std::begin(boxes), std::end(boxes), [type](const char* box) {
        return memcmp(type, box, kBxBoxTypeSize) == 0;
    });
}

static bool
startsLikeMovie(const std::string& path) {
    char header[kBxBoxTypeSize * 2] = {};
    int file = open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (file < 0) {
        return false;
    }
    ssize_t count = read(file, header, sizeof(header));
    close(file);
    return count == static_cast<ssize_t>(sizeof(header)) && isNamedAsBox(header + kBxBoxTypeSize);
}

BxRenditionOutcome
bxRenditionOpenMovie(const std::string& path, AVURLAsset* asset, NSArray<NSString*>* keys) {
    std::string message;
    if (!asset || !bxMediaCanReadFile(path.c_str(), message)) {
        return BxRenditionOutcome(kBxRenditionUnreadable, message);
    }
    if (bxMediaWaitForKeys(asset, keys, message)) {
        return BxRenditionOutcome();
    }
    for (NSString* key in keys) {
        NSError* failure = nil;
        switch ([asset statusOfValueForKey:key error:&failure]) {
            case AVKeyValueStatusFailed: {
                BxRenditionOutcome outcome = bxRenditionOutcomeOf(failure, kBxRenditionUnsupported, message.c_str());
                bool isForeign = outcome.status == kBxRenditionDamaged && !startsLikeMovie(path);
                return isForeign ? BxRenditionOutcome(kBxRenditionUnsupported, "The movie format is not supported") : outcome;
            }
            case AVKeyValueStatusCancelled:
                return BxRenditionOutcome(kBxRenditionCancelled, "The conversion was cancelled");
            default:
                break;
        }
    }
    return BxRenditionOutcome(kBxRenditionUnreadable, message);
}

AVAssetTrack*
bxRenditionVideoTrack(AVAsset* asset) {
    NSArray<AVAssetTrack*>* tracks = [asset tracksWithMediaType:AVMediaTypeVideo];
    for (AVAssetTrack* track in tracks) {
        if (track.enabled) {
            return track;
        }
    }
    return tracks.firstObject;
}

std::string
bxRenditionCodecName(AVAssetTrack* track) {
    CMFormatDescriptionRef format = static_cast<CMFormatDescriptionRef>(track.formatDescriptions.firstObject);
    if (!format) {
        return "unknown";
    }
    FourCharCode code = CFSwapInt32HostToBig(CMFormatDescriptionGetMediaSubType(format));
    std::string name(reinterpret_cast<const char*>(&code), sizeof(code));
    bool isPrintable = std::all_of(name.begin(), name.end(), [](char character) {
        return character >= ' ' && character <= '~';
    });
    return isPrintable ? name : "unknown";
}

static CGImageRef
createScaledImage(CGImageSourceRef source, size_t index, int32_t maxEdge, bool usesEmbedded, bool decodesToSDR) {
    NSMutableDictionary* options = [NSMutableDictionary dictionary];
    CFStringRef origin = usesEmbedded ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways;
    options[(NSString*)origin] = @YES;
    options[(NSString*)kCGImageSourceCreateThumbnailWithTransform] = @YES;
    options[(NSString*)kCGImageSourceThumbnailMaxPixelSize] = @(maxEdge);
    options[(NSString*)kCGImageSourceShouldCache] = @NO;
    if (decodesToSDR) {
        options[(NSString*)kCGImageSourceDecodeRequest] = (NSString*)kCGImageSourceDecodeToSDR;
    }
    return CGImageSourceCreateThumbnailAtIndex(source, index, (CFDictionaryRef)options);
}

static CGImageRef
createRawImage(CGImageSourceRef source, size_t index, int32_t maxEdge, int32_t longestSide) {
    CGImageRef image = createScaledImage(source, index, maxEdge, true, false);
    if (!image) {
        return createScaledImage(source, index, maxEdge, false, false);
    }
    double wanted = longestSide > 0 ? std::min(maxEdge, longestSide) : maxEdge;
    double found = static_cast<double>(std::max(CGImageGetWidth(image), CGImageGetHeight(image)));
    if (found >= wanted * kBxSmallestEmbeddedShare) {
        return image;
    }
    CGImageRef developed = createScaledImage(source, index, maxEdge, false, false);
    if (!developed) {
        return image;
    }
    CGImageRelease(image);
    return developed;
}

static bool
holdsHDR(CGImageSourceRef source, size_t index) {
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, index, (CFDictionaryRef)@{(NSString*)kCGImageSourceShouldCache: @NO});
    CGColorSpaceRef space = image ? CGImageGetColorSpace(image) : nullptr;
    bool isHDR = space && (CGColorSpaceUsesITUR_2100TF(space) || CGColorSpaceUsesExtendedRange(space));
    CGImageRelease(image);
    return isHDR;
}

static bool
holdsPixels(CGImageRef image) {
    CFDataRef pixels = CGDataProviderCopyData(CGImageGetDataProvider(image));
    bool isHeld = pixels && CFDataGetLength(pixels) > 0;
    if (pixels) {
        CFRelease(pixels);
    }
    return isHeld;
}

static bool
isNamed(CGColorSpaceRef space, CFStringRef name) {
    CFStringRef found = space ? CGColorSpaceCopyName(space) : nullptr;
    bool isMatch = found && CFEqual(found, name);
    if (found) {
        CFRelease(found);
    }
    return isMatch;
}

static bool
storesAlpha(CGImageRef image) {
    switch (CGImageGetAlphaInfo(image)) {
        case kCGImageAlphaNone:
        case kCGImageAlphaNoneSkipLast:
        case kCGImageAlphaNoneSkipFirst:
            return false;
        default:
            return true;
    }
}

static CGImageRef
createDisplayImage(CGImageRef image, bool keepsAlpha) {
    CGColorSpaceRef source = CGImageGetColorSpace(image);
    bool isCommonSpace = isNamed(source, kCGColorSpaceSRGB) || isNamed(source, kCGColorSpaceDisplayP3);
    if (isCommonSpace && CGImageGetBitsPerComponent(image) == 8 && storesAlpha(image) == keepsAlpha) {
        return CGImageRetain(image);
    }
    bool isWide = source && CGColorSpaceGetModel(source) == kCGColorSpaceModelRGB && CGColorSpaceIsWideGamutRGB(source);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(isWide ? kCGColorSpaceDisplayP3 : kCGColorSpaceSRGB);
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    uint32_t alpha = keepsAlpha ? static_cast<uint32_t>(kCGImageAlphaPremultipliedFirst) : static_cast<uint32_t>(kCGImageAlphaNoneSkipFirst);
    CGContextRef context = CGBitmapContextCreate(nullptr, width, height, 8, 0, space, alpha | static_cast<uint32_t>(kCGBitmapByteOrder32Little));
    CGColorSpaceRelease(space);
    if (!context) {
        return nullptr;
    }
    CGRect bounds = CGRectMake(0, 0, width, height);
    if (!keepsAlpha) {
        CGContextSetRGBFillColor(context, 1, 1, 1, 1);
        CGContextFillRect(context, bounds);
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextDrawImage(context, bounds, image);
    CGImageRef drawn = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return drawn;
}

static BxRenditionOutcome
writeBytes(NSData* data, const std::string& path) {
    int file = open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, kBxImageFileMode);
    if (file < 0) {
        return BxRenditionOutcome(kBxRenditionUnwritable, strerror(errno));
    }
    const uint8_t* bytes = static_cast<const uint8_t*>(data.bytes);
    size_t length = data.length;
    int problem = 0;
    for (size_t written = 0; written < length && problem == 0;) {
        ssize_t count = write(file, bytes + written, length - written);
        if (count >= 0) {
            written += static_cast<size_t>(count);
        } else if (errno != EINTR) {
            problem = errno;
        }
    }
    if (close(file) != 0 && problem == 0) {
        problem = errno;
    }
    return problem ? BxRenditionOutcome(kBxRenditionUnwritable, strerror(problem)) : BxRenditionOutcome();
}

static BxRenditionOutcome
writeImage(CGImageRef image, bool hasAlpha, int32_t format, double quality, BxRendition& out) {
    bool isHEIC = format == kBxRenditionHEIC;
    CGImageRef shown = createDisplayImage(image, hasAlpha && isHEIC);
    if (!shown) {
        return BxRenditionOutcome(kBxRenditionFailed, "The image could not be converted");
    }
    NSMutableData* data = [NSMutableData data];
    NSString* type = (isHEIC ? UTTypeHEIC : UTTypeJPEG).identifier;
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((CFMutableDataRef)data, (CFStringRef)type, 1, nullptr);
    bool isEncoded = false;
    if (destination) {
        NSDictionary* properties = @{(NSString*)kCGImageDestinationLossyCompressionQuality: @(quality)};
        CGImageDestinationAddImage(destination, shown, (CFDictionaryRef)properties);
        isEncoded = CGImageDestinationFinalize(destination);
        CFRelease(destination);
    }
    out.pixelWidth = static_cast<int32_t>(CGImageGetWidth(shown));
    out.pixelHeight = static_cast<int32_t>(CGImageGetHeight(shown));
    out.byteCount = static_cast<int64_t>(data.length);
    CGImageRelease(shown);
    if (!isEncoded) {
        return BxRenditionOutcome(kBxRenditionFailed, "The image could not be encoded");
    }
    return writeBytes(data, out.destination);
}

static BxRenditionOutcome
renderSource(CGImageSourceRef source, int32_t maxEdge, int32_t format, double quality, BxRendition& out) {
    NSString* name = source ? (NSString*)CGImageSourceGetType(source) : nil;
    if (!name || CGImageSourceGetCount(source) == 0) {
        return BxRenditionOutcome(kBxRenditionUnsupported, "The image format is not supported");
    }
    size_t index = CGImageSourceGetPrimaryImageIndex(source);
    NSDictionary* properties = [(NSDictionary*)CGImageSourceCopyPropertiesAtIndex(source, index, nullptr) autorelease];
    int32_t width = [properties[(NSString*)kCGImagePropertyPixelWidth] intValue];
    int32_t height = [properties[(NSString*)kCGImagePropertyPixelHeight] intValue];
    bool isRaw = [[UTType typeWithIdentifier:name] conformsToType:UTTypeRAWImage];
    CGImageRef image = isRaw
        ? createRawImage(source, index, maxEdge, std::max(width, height))
        : createScaledImage(source, index, maxEdge, false, holdsHDR(source, index));
    if (!image && isRaw) {
        return BxRenditionOutcome(kBxRenditionUnsupported, "The raw image is damaged or its format is not supported");
    }
    if (!image || !holdsPixels(image)) {
        CGImageRelease(image);
        return BxRenditionOutcome(kBxRenditionDamaged, "The image could not be decoded");
    }
    bool hasAlpha = [properties[(NSString*)kCGImagePropertyHasAlpha] boolValue];
    BxRenditionOutcome outcome = writeImage(image, hasAlpha, format, quality, out);
    CGImageRelease(image);
    return outcome;
}

static BxRenditionOutcome
renderImage(int32_t maxEdge, int32_t format, double quality, BxRendition& out) {
    std::string message;
    if (!bxMediaCanReadFile(out.source.c_str(), message)) {
        return BxRenditionOutcome(kBxRenditionUnreadable, message);
    }
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:out.source.c_str() isDirectory:NO relativeToURL:nil];
    CGImageSourceRef source = CGImageSourceCreateWithURL((CFURLRef)url, (CFDictionaryRef)@{(NSString*)kCGImageSourceShouldCache: @NO});
    BxRenditionOutcome outcome = renderSource(source, maxEdge, format, quality, out);
    if (source) {
        CFRelease(source);
    }
    return outcome;
}

static BxRenditionOutcome
renderPoster(int64_t time, int32_t maxEdge, int32_t format, double quality, BxRendition& out) {
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:out.source.c_str() isDirectory:NO relativeToURL:nil];
    AVURLAsset* asset = bxMediaMovieAsset(url);
    BxRenditionOutcome opened = bxRenditionOpenMovie(out.source, asset, @[@"tracks", @"duration"]);
    if (!opened.succeeded()) {
        return opened;
    }
    AVAssetTrack* track = bxRenditionVideoTrack(asset);
    if (!track) {
        return BxRenditionOutcome(kBxRenditionUnsupported, "The file holds no video");
    }
    if (!track.decodable) {
        return BxRenditionOutcome(kBxRenditionUnsupported, "The system cannot decode " + bxRenditionCodecName(track) + " video");
    }
    out.durationFlicks = bxFlicksFromTime(asset.duration);
    AVAssetImageGenerator* generator = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    generator.appliesPreferredTrackTransform = YES;
    generator.maximumSize = CGSizeMake(maxEdge, maxEdge);
    CMTime chosen = kCMTimeZero;
    if (time >= 0) {
        generator.requestedTimeToleranceBefore = kCMTimeZero;
        generator.requestedTimeToleranceAfter = kCMTimeZero;
        chosen = bxTimeFromFlicks(std::min(time, std::max<int64_t>(out.durationFlicks - 1, 0)));
    } else {
        CMTime tolerance = CMTimeMakeWithSeconds(kBxPosterToleranceSeconds, NSEC_PER_SEC);
        generator.requestedTimeToleranceBefore = tolerance;
        generator.requestedTimeToleranceAfter = tolerance;
        chosen = CMTimeMinimum(CMTimeMakeWithSeconds(kBxPosterSeconds, NSEC_PER_SEC), CMTimeMultiplyByRatio(asset.duration, 1, 2));
    }
    NSError* failure = nil;
    CGImageRef image = [generator copyCGImageAtTime:chosen actualTime:nullptr error:&failure];
    if (!image) {
        return bxRenditionOutcomeOf(failure, kBxRenditionDamaged, "The video has no frame to show");
    }
    BxRenditionOutcome outcome = writeImage(image, false, format, quality, out);
    CGImageRelease(image);
    return outcome;
}

template <typename Render>
static void*
finishImage(const char* source, const char* destination, Render render) {
    BxRendition* rendition = new BxRendition();
    rendition->source = source ? source : "";
    rendition->destination = destination ? destination : "";
    BxRenditionOutcome outcome;
    @autoreleasepool {
        @try {
            outcome = render(*rendition);
        } @catch (NSException* exception) {
            outcome = bxRenditionOutcomeOf(exception);
        }
    }
    rendition->message = outcome.message;
    rendition->status = outcome.status;
    return rendition;
}

extern "C" void*
brixImageRenditionWrite(const char* source, const char* destination, int32_t maxEdge, int32_t format, double quality) {
    return finishImage(source, destination, [=](BxRendition& out) {
        return renderImage(maxEdge, format, quality, out);
    });
}

extern "C" void*
brixVideoPosterWrite(
    const char* source,
    const char* destination,
    int64_t time,
    int32_t maxEdge,
    int32_t format,
    double quality
) {
    return finishImage(source, destination, [=](BxRendition& out) {
        return renderPoster(time, maxEdge, format, quality, out);
    });
}

extern "C" void
brixRenditionRelease(void* rendition) {
    bxRenditionRelease(getRendition(rendition));
}

extern "C" int32_t
brixRenditionGetStatus(void* rendition) {
    return getRendition(rendition)->status;
}

extern "C" const char*
brixRenditionGetMessage(void* rendition) {
    return getRendition(rendition)->message.c_str();
}

extern "C" int32_t
brixRenditionGetPixelWidth(void* rendition) {
    return getRendition(rendition)->pixelWidth;
}

extern "C" int32_t
brixRenditionGetPixelHeight(void* rendition) {
    return getRendition(rendition)->pixelHeight;
}

extern "C" int64_t
brixRenditionGetByteCount(void* rendition) {
    return getRendition(rendition)->byteCount;
}

extern "C" int64_t
brixRenditionGetDuration(void* rendition) {
    return getRendition(rendition)->durationFlicks;
}

extern "C" bool
brixRenditionHasAudio(void* rendition) {
    return getRendition(rendition)->hasAudio;
}
