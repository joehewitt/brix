#include "BxGraphics/BxGraphics.h"
#include "BxGraphicsColor.h"

#import <CoreImage/CoreImage.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>

#include <dispatch/dispatch.h>

#include <algorithm>
#include <cmath>
#include <mutex>
#include <string>

enum {
    BxDevelopExposure = 0,
    BxDevelopHasBalance = 1,
    BxDevelopTemperature = 2,
    BxDevelopTint = 3,
    BxDevelopHighlights = 4,
    BxDevelopShadows = 5,
    BxDevelopContrast = 6,
    BxDevelopSaturation = 7,
    BxDevelopVibrance = 8,
    BxDevelopQuarterTurns = 9,
    BxDevelopAngle = 10,
    BxDevelopCropX = 11,
    BxDevelopCropY = 12,
    BxDevelopCropWidth = 13,
    BxDevelopCropHeight = 14,
    BxDevelopSettingCount = 15,
};

static const double kDevelopNeutralTemperature = 6500.0;
static const double kDevelopShadowRadius = 0.004;
static const double kDevelopLadder = 0.5;

struct BxGraphicsDevelop {
    std::mutex lock;
    CIRAWFilter* raw;
    CIImage* image;
    NSDictionary* properties;
    double width;
    double height;
    double temperature;
    double tint;
    std::string decoder;
    std::string decoders;
};

static CIContext*
developContext() {
    static CIContext* context = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSDictionary* options = @{
            kCIContextCacheIntermediates: @YES,
            kCIContextWorkingFormat: @(kCIFormatRGBAh),
        };
        context = device
            ? [[CIContext contextWithMTLDevice:device options:options] retain]
            : [[CIContext contextWithOptions:options] retain];
        [device release];
    });
    return context;
}

static double
developSetting(const double* settings, int32_t count, int32_t index, double fallback) {
    if (!settings || index >= count || !std::isfinite(settings[index])) {
        return fallback;
    }
    return settings[index];
}

static double
clampUnit(double value) {
    return std::min(1.0, std::max(-1.0, value));
}

static CGImagePropertyOrientation
quarterTurnOrientation(int32_t turns) {
    switch (((turns % 4) + 4) % 4) {
    case 1:
        return kCGImagePropertyOrientationRight;
    case 2:
        return kCGImagePropertyOrientationDown;
    case 3:
        return kCGImagePropertyOrientationLeft;
    default:
        return kCGImagePropertyOrientationUp;
    }
}

static double
inscribedScale(double width, double height, double radians) {
    double c = std::fabs(std::cos(radians));
    double s = std::fabs(std::sin(radians));
    double across = width * c + height * s;
    double down = width * s + height * c;
    if (across <= 0 || down <= 0) {
        return 1.0;
    }
    return std::min(width / across, height / down);
}

struct DevelopGeometry {
    double width;
    double height;
    double radians;
    double frame;
    double cropX;
    double cropY;
    double cropWidth;
    double cropHeight;
};

static DevelopGeometry
developGeometry(BxGraphicsDevelop* develop, const double* settings, int32_t count) {
    DevelopGeometry geometry;
    int32_t turns = static_cast<int32_t>(std::lround(developSetting(settings, count, BxDevelopQuarterTurns, 0)));
    bool sideways = ((turns % 2) + 2) % 2 == 1;
    geometry.width = sideways ? develop->height : develop->width;
    geometry.height = sideways ? develop->width : develop->height;
    geometry.radians = -developSetting(settings, count, BxDevelopAngle, 0) * M_PI / 180.0;
    geometry.frame = inscribedScale(geometry.width, geometry.height, geometry.radians);
    geometry.cropX = std::min(1.0, std::max(0.0, developSetting(settings, count, BxDevelopCropX, 0)));
    geometry.cropY = std::min(1.0, std::max(0.0, developSetting(settings, count, BxDevelopCropY, 0)));
    geometry.cropWidth = std::min(1.0 - geometry.cropX, std::max(0.0, developSetting(settings, count, BxDevelopCropWidth, 1)));
    geometry.cropHeight = std::min(1.0 - geometry.cropY, std::max(0.0, developSetting(settings, count, BxDevelopCropHeight, 1)));
    if (geometry.cropWidth <= 0 || geometry.cropHeight <= 0) {
        geometry.cropX = 0;
        geometry.cropY = 0;
        geometry.cropWidth = 1;
        geometry.cropHeight = 1;
    }
    return geometry;
}

static double
developScale(const DevelopGeometry& geometry, int32_t maxPixelSize) {
    if (maxPixelSize <= 0) {
        return 1.0;
    }
    double longest = std::max(
        geometry.width * geometry.frame * geometry.cropWidth,
        geometry.height * geometry.frame * geometry.cropHeight
    );
    if (longest <= maxPixelSize) {
        return 1.0;
    }
    double wanted = maxPixelSize / longest;
    double step = std::ceil(std::log2(wanted) / kDevelopLadder) * kDevelopLadder;
    return std::min(1.0, std::pow(2.0, step));
}

static CIImage*
applyFilter(CIImage* image, NSString* name, NSDictionary* values) {
    CIFilter* filter = [CIFilter filterWithName:name];
    if (!filter) {
        return image;
    }
    [filter setValue:image forKey:kCIInputImageKey];
    for (NSString* key in values) {
        [filter setValue:values[key] forKey:key];
    }
    CIImage* output = filter.outputImage;
    return output ? output : image;
}

static CIImage*
developBase(BxGraphicsDevelop* develop, const double* settings, int32_t count, const char* decoder, double scale) {
    double exposure = developSetting(settings, count, BxDevelopExposure, 0);
    bool balanced = developSetting(settings, count, BxDevelopHasBalance, 0) != 0;
    double temperature = developSetting(settings, count, BxDevelopTemperature, develop->temperature);
    double tint = developSetting(settings, count, BxDevelopTint, develop->tint);
    CIRAWFilter* raw = develop->raw;
    if (raw) {
        NSString* wanted = decoder && decoder[0] ? [NSString stringWithUTF8String:decoder] : nil;
        if ((!wanted || ![raw.supportedDecoderVersions containsObject:wanted]) && !develop->decoder.empty()) {
            wanted = [NSString stringWithUTF8String:develop->decoder.c_str()];
        }
        if (wanted && ![raw.decoderVersion isEqualToString:wanted]) {
            raw.decoderVersion = wanted;
        }
        if (std::fabs(raw.scaleFactor - scale) > 1e-6) {
            raw.scaleFactor = static_cast<float>(scale);
        }
        raw.exposure = static_cast<float>(exposure);
        raw.neutralTemperature = static_cast<float>(balanced ? temperature : develop->temperature);
        raw.neutralTint = static_cast<float>(balanced ? tint : develop->tint);
        return raw.outputImage;
    }
    CIImage* image = develop->image;
    if (!image) {
        return nil;
    }
    if (scale < 1.0) {
        image = applyFilter(image, @"CILanczosScaleTransform", @{
            kCIInputScaleKey: @(scale),
            kCIInputAspectRatioKey: @1.0,
        });
    }
    if (exposure != 0) {
        image = applyFilter(image, @"CIExposureAdjust", @{kCIInputEVKey: @(exposure)});
    }
    if (balanced && (temperature != kDevelopNeutralTemperature || tint != 0)) {
        image = applyFilter(image, @"CITemperatureAndTint", @{
            @"inputNeutral": [CIVector vectorWithX:temperature Y:tint],
            @"inputTargetNeutral": [CIVector vectorWithX:kDevelopNeutralTemperature Y:0],
        });
    }
    return image;
}

static CIImage*
developTone(CIImage* image, const double* settings, int32_t count) {
    double highlights = clampUnit(developSetting(settings, count, BxDevelopHighlights, 0));
    double shadows = clampUnit(developSetting(settings, count, BxDevelopShadows, 0));
    double contrast = clampUnit(developSetting(settings, count, BxDevelopContrast, 0));
    double saturation = clampUnit(developSetting(settings, count, BxDevelopSaturation, 0));
    double vibrance = clampUnit(developSetting(settings, count, BxDevelopVibrance, 0));
    if (highlights < 0 || shadows != 0) {
        CGRect extent = image.extent;
        double longest = std::max(extent.size.width, extent.size.height);
        image = applyFilter(image, @"CIHighlightShadowAdjust", @{
            @"inputHighlightAmount": @(1.0 + std::min(highlights, 0.0) * 0.85),
            @"inputShadowAmount": @(shadows),
            @"inputRadius": @(longest * kDevelopShadowRadius),
        });
    }
    if (contrast == 0 && highlights <= 0 && saturation == 0 && vibrance == 0) {
        return image;
    }
    image = applyFilter(image, @"CILinearToSRGBToneCurve", @{});
    if (contrast != 0 || highlights > 0) {
        double lift = std::max(highlights, 0.0);
        image = applyFilter(image, @"CIToneCurve", @{
            @"inputPoint0": [CIVector vectorWithX:0 Y:0],
            @"inputPoint1": [CIVector vectorWithX:0.25 Y:0.25 - 0.09 * contrast],
            @"inputPoint2": [CIVector vectorWithX:0.5 Y:0.5 + 0.03 * lift],
            @"inputPoint3": [CIVector vectorWithX:0.75 Y:0.75 + 0.09 * contrast + 0.1 * lift],
            @"inputPoint4": [CIVector vectorWithX:1 Y:1],
        });
    }
    if (saturation != 0) {
        image = applyFilter(image, @"CIColorControls", @{
            kCIInputSaturationKey: @(1.0 + saturation),
            kCIInputBrightnessKey: @0,
            kCIInputContrastKey: @1,
        });
    }
    if (vibrance != 0) {
        image = applyFilter(image, @"CIVibrance", @{@"inputAmount": @(vibrance)});
    }
    return applyFilter(image, @"CISRGBToneCurveToLinear", @{});
}

static CIImage*
developShape(CIImage* image, const DevelopGeometry& geometry, const double* settings, int32_t count) {
    int32_t turns = static_cast<int32_t>(std::lround(developSetting(settings, count, BxDevelopQuarterTurns, 0)));
    if (turns % 4 != 0) {
        image = [image imageByApplyingCGOrientation:quarterTurnOrientation(turns)];
    }
    CGRect extent = image.extent;
    image = [image imageByApplyingTransform:CGAffineTransformMakeTranslation(-extent.origin.x, -extent.origin.y)];
    double width = extent.size.width;
    double height = extent.size.height;
    double centerX = width / 2;
    double centerY = height / 2;
    if (geometry.radians != 0) {
        CGAffineTransform turn = CGAffineTransformMakeTranslation(centerX, centerY);
        turn = CGAffineTransformRotate(turn, geometry.radians);
        turn = CGAffineTransformTranslate(turn, -centerX, -centerY);
        image = [[image imageByClampingToExtent] imageByApplyingTransform:turn];
    }
    double frameWidth = width * geometry.frame;
    double frameHeight = height * geometry.frame;
    double frameX = centerX - frameWidth / 2;
    double frameY = centerY - frameHeight / 2;
    double left = std::ceil(frameX + geometry.cropX * frameWidth - 1e-6);
    double right = std::floor(frameX + (geometry.cropX + geometry.cropWidth) * frameWidth + 1e-6);
    double bottom = std::ceil(frameY + (1 - geometry.cropY - geometry.cropHeight) * frameHeight - 1e-6);
    double top = std::floor(frameY + (1 - geometry.cropY) * frameHeight + 1e-6);
    if (right - left < 1) {
        right = left + 1;
    }
    if (top - bottom < 1) {
        top = bottom + 1;
    }
    image = [image imageByCroppingToRect:CGRectMake(left, bottom, right - left, top - bottom)];
    return [image imageByApplyingTransform:CGAffineTransformMakeTranslation(-left, -bottom)];
}

static CIImage*
developImage(
    BxGraphicsDevelop* develop,
    const double* settings,
    int32_t count,
    const char* decoder,
    int32_t maxPixelSize
) {
    DevelopGeometry geometry = developGeometry(develop, settings, count);
    double scale = developScale(geometry, maxPixelSize);
    CIImage* image = developBase(develop, settings, count, decoder, scale);
    if (!image) {
        return nil;
    }
    image = developTone(image, settings, count);
    image = developShape(image, geometry, settings, count);
    if (maxPixelSize > 0) {
        CGRect extent = image.extent;
        double longest = std::max(extent.size.width, extent.size.height);
        if (longest > maxPixelSize * 1.01) {
            image = applyFilter(image, @"CILanczosScaleTransform", @{
                kCIInputScaleKey: @(maxPixelSize / longest),
                kCIInputAspectRatioKey: @1.0,
            });
            extent = image.extent;
            image = [image imageByCroppingToRect:CGRectMake(
                std::ceil(extent.origin.x),
                std::ceil(extent.origin.y),
                std::floor(extent.size.width),
                std::floor(extent.size.height)
            )];
        }
    }
    return image;
}

static void
recordDecoders(BxGraphicsDevelop* develop) {
    CIRAWFilter* raw = develop->raw;
    if (!raw) {
        return;
    }
    NSString* current = raw.decoderVersion;
    develop->decoder = current ? std::string(current.UTF8String) : std::string();
    NSArray<NSString*>* versions = raw.supportedDecoderVersions;
    develop->decoders = versions ? std::string([versions componentsJoinedByString:@","].UTF8String) : std::string();
}

extern "C" void*
brixGraphicsDevelopOpen(const char* path, double* facts) {
    if (!path || !facts) {
        return nullptr;
    }
    @autoreleasepool {
        NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
        CIRAWFilter* raw = [CIRAWFilter filterWithImageURL:url];
        CIImage* image = nil;
        if (raw && !raw.outputImage) {
            raw = nil;
        }
        if (!raw) {
            image = [CIImage imageWithContentsOfURL:url options:@{kCIImageApplyOrientationProperty: @YES}];
            if (!image || CGRectIsInfinite(image.extent) || CGRectIsEmpty(image.extent)) {
                return nullptr;
            }
        }
        BxGraphicsDevelop* develop = new BxGraphicsDevelop();
        develop->raw = [raw retain];
        develop->image = [image retain];
        if (raw) {
            CIImage* output = raw.outputImage;
            develop->width = output.extent.size.width;
            develop->height = output.extent.size.height;
            develop->temperature = raw.neutralTemperature;
            develop->tint = raw.neutralTint;
            develop->properties = [raw.properties copy];
            recordDecoders(develop);
        } else {
            develop->width = image.extent.size.width;
            develop->height = image.extent.size.height;
            develop->temperature = kDevelopNeutralTemperature;
            develop->tint = 0;
            develop->properties = [image.properties copy];
        }
        facts[0] = develop->width;
        facts[1] = develop->height;
        facts[2] = raw && !develop->decoder.empty() ? 1 : 0;
        facts[3] = develop->temperature;
        facts[4] = develop->tint;
        return develop;
    }
}

extern "C" const char*
brixGraphicsDevelopDecoder(void* handle) {
    BxGraphicsDevelop* develop = static_cast<BxGraphicsDevelop*>(handle);
    return develop ? develop->decoder.c_str() : "";
}

extern "C" const char*
brixGraphicsDevelopDecoders(void* handle) {
    BxGraphicsDevelop* develop = static_cast<BxGraphicsDevelop*>(handle);
    return develop ? develop->decoders.c_str() : "";
}

extern "C" void*
brixGraphicsDevelopRender(
    void* handle,
    const double* settings,
    int32_t count,
    const char* decoder,
    int32_t maxPixelSize
) {
    BxGraphicsDevelop* develop = static_cast<BxGraphicsDevelop*>(handle);
    if (!develop) {
        return nullptr;
    }
    std::lock_guard<std::mutex> guard(develop->lock);
    @autoreleasepool {
        CIImage* image = developImage(develop, settings, count, decoder, maxPixelSize);
        if (!image) {
            return nullptr;
        }
        CGRect extent = image.extent;
        int32_t width = static_cast<int32_t>(extent.size.width);
        int32_t height = static_cast<int32_t>(extent.size.height);
        if (width <= 0 || height <= 0) {
            return nullptr;
        }
        void* canvas = brixGraphicsCanvasCreateFormatted(
            width,
            height,
            1.0,
            BxGraphicsSpaceDisplayP3,
            BxGraphicsFormatRGBA8
        );
        if (!canvas) {
            return nullptr;
        }
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
        [developContext()
            render:image
            toBitmap:brixGraphicsCanvasGetPixelData(canvas)
            rowBytes:static_cast<ptrdiff_t>(brixGraphicsCanvasGetBytesPerRow(canvas))
            bounds:CGRectMake(extent.origin.x, extent.origin.y, width, height)
            format:kCIFormatBGRA8
            colorSpace:space];
        CGColorSpaceRelease(space);
        brixGraphicsCanvasPixelsChanged(canvas);
        return canvas;
    }
}

static NSDictionary*
exportProperties(NSDictionary* properties, CGRect extent) {
    NSMutableDictionary* kept = properties ? [[properties mutableCopy] autorelease] : [NSMutableDictionary dictionary];
    kept[(NSString*)kCGImagePropertyOrientation] = @1;
    kept[(NSString*)kCGImagePropertyPixelWidth] = @(static_cast<int64_t>(extent.size.width));
    kept[(NSString*)kCGImagePropertyPixelHeight] = @(static_cast<int64_t>(extent.size.height));
    [kept removeObjectForKey:(NSString*)kCGImagePropertyProfileName];
    NSDictionary* tiff = kept[(NSString*)kCGImagePropertyTIFFDictionary];
    if (tiff) {
        NSMutableDictionary* fixed = [[tiff mutableCopy] autorelease];
        fixed[(NSString*)kCGImagePropertyTIFFOrientation] = @1;
        kept[(NSString*)kCGImagePropertyTIFFDictionary] = fixed;
    }
    NSDictionary* exif = kept[(NSString*)kCGImagePropertyExifDictionary];
    if (exif) {
        NSMutableDictionary* fixed = [[exif mutableCopy] autorelease];
        fixed[(NSString*)kCGImagePropertyExifPixelXDimension] = @(static_cast<int64_t>(extent.size.width));
        fixed[(NSString*)kCGImagePropertyExifPixelYDimension] = @(static_cast<int64_t>(extent.size.height));
        kept[(NSString*)kCGImagePropertyExifDictionary] = fixed;
    }
    [kept removeObjectForKey:(NSString*)kCGImagePropertyMakerCanonDictionary];
    [kept removeObjectForKey:(NSString*)kCGImagePropertyMakerNikonDictionary];
    [kept removeObjectForKey:(NSString*)kCGImagePropertyDNGDictionary];
    [kept removeObjectForKey:(NSString*)kCGImagePropertyRawDictionary];
    [kept removeObjectForKey:(NSString*)kCGImagePropertyCIFFDictionary];
    return kept;
}

extern "C" void*
brixGraphicsDevelopEncodeJPEG(
    void* handle,
    const double* settings,
    int32_t count,
    const char* decoder,
    int32_t maxPixelSize,
    double quality
) {
    BxGraphicsDevelop* develop = static_cast<BxGraphicsDevelop*>(handle);
    if (!develop) {
        return nullptr;
    }
    std::lock_guard<std::mutex> guard(develop->lock);
    @autoreleasepool {
        CIImage* image = developImage(develop, settings, count, decoder, maxPixelSize);
        if (!image) {
            return nullptr;
        }
        CGRect extent = image.extent;
        image = [image imageBySettingProperties:exportProperties(develop->properties, extent)];
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        NSData* data = [developContext()
            JPEGRepresentationOfImage:image
            colorSpace:space
            options:@{(NSString*)kCGImageDestinationLossyCompressionQuality: @(std::min(1.0, std::max(0.0, quality)))}];
        CGColorSpaceRelease(space);
        return data ? static_cast<void*>([data retain]) : nullptr;
    }
}

extern "C" void
brixGraphicsDevelopRelease(void* handle) {
    BxGraphicsDevelop* develop = static_cast<BxGraphicsDevelop*>(handle);
    if (!develop) {
        return;
    }
    {
        std::lock_guard<std::mutex> guard(develop->lock);
        [develop->raw release];
        [develop->image release];
        [develop->properties release];
        develop->raw = nil;
        develop->image = nil;
        develop->properties = nil;
    }
    delete develop;
}
