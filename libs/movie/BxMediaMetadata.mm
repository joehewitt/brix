#include "include/BxMediaMetadata.h"
#include "BxMediaAssetState.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const int32_t kBxSecondsPerDay = 86400;
static const int32_t kBxLargestOffset = 15 * 3600;
static const int32_t kBxNanosecondDigits = 9;
static const size_t kBxUserDataHeaderSize = 4;
static NSString* const kBxAppleContentIdentifierKey = @"17";
static NSString* const kBxCanonCIFFType = @"com.canon.crw-raw-image";

struct BxMediaTime {
    bool isKnown = false;
    int64_t seconds = 0;
    int32_t nanoseconds = 0;
    bool hasOffset = false;
    int32_t offset = 0;
};

struct BxMediaMetadata {
    int32_t status = kBxMediaMetadataSucceeded;
    int32_t kind = kBxMediaKindImage;
    std::string message;
    int64_t duration = -1;
    bool isHeadingMagnetic = false;
    BxMediaTime times[kBxMediaTimeCount];
    double values[kBxMediaValueCount];
    std::string texts[kBxMediaTextCount];

    BxMediaMetadata() {
        std::fill(values, values + kBxMediaValueCount, std::numeric_limits<double>::quiet_NaN());
    }
};

static BxMediaMetadata*
getMetadata(void* pointer) {
    return static_cast<BxMediaMetadata*>(pointer);
}

static int64_t
daysFromCivil(int64_t year, int64_t month, int64_t day) {
    year -= month <= 2 ? 1 : 0;
    int64_t era = (year >= 0 ? year : year - 399) / 400;
    int64_t yearOfEra = year - era * 400;
    int64_t dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
    int64_t dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear;
    return era * 146097 + dayOfEra - 719468;
}

static int32_t
daysInMonth(int32_t year, int32_t month) {
    static const int32_t days[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    bool isLeap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    return month == 2 && isLeap ? 29 : days[month - 1];
}

static bool
isDigit(char character) {
    return character >= '0' && character <= '9';
}

static bool
takeNumber(const char*& cursor, int32_t digits, int32_t& out) {
    int32_t value = 0;
    for (int32_t index = 0; index < digits; ++index) {
        if (!isDigit(cursor[index])) {
            return false;
        }
        value = value * 10 + (cursor[index] - '0');
    }
    cursor += digits;
    out = value;
    return true;
}

static bool
takeAny(const char*& cursor, const char* characters) {
    if (!*cursor || !strchr(characters, *cursor)) {
        return false;
    }
    ++cursor;
    return true;
}

static void
skipSpaces(const char*& cursor) {
    while (*cursor == ' ') {
        ++cursor;
    }
}

static int32_t
takeFraction(const char*& cursor) {
    int32_t value = 0;
    int32_t digits = 0;
    for (; isDigit(*cursor); ++cursor) {
        if (digits < kBxNanosecondDigits) {
            value = value * 10 + (*cursor - '0');
            ++digits;
        }
    }
    for (; digits < kBxNanosecondDigits; ++digits) {
        value *= 10;
    }
    return value;
}

static bool
takeOffset(const char*& cursor, int32_t& out) {
    if (takeAny(cursor, "Zz")) {
        out = 0;
        return true;
    }
    int32_t sign = *cursor == '-' ? -1 : 1;
    int32_t hours = 0;
    int32_t minutes = 0;
    if (!takeAny(cursor, "+-") || !takeNumber(cursor, 2, hours)) {
        return false;
    }
    if (takeAny(cursor, ":") || isDigit(*cursor)) {
        if (!takeNumber(cursor, 2, minutes) || minutes > 59) {
            return false;
        }
    }
    int32_t offset = hours * 3600 + minutes * 60;
    out = sign * offset;
    return offset <= kBxLargestOffset;
}

static bool
parseTime(const std::string& text, BxMediaTime& out) {
    const char* cursor = text.c_str();
    int32_t year = 0;
    int32_t month = 0;
    int32_t day = 0;
    int32_t hour = 0;
    int32_t minute = 0;
    int32_t second = 0;
    if (!takeNumber(cursor, 4, year) || !takeAny(cursor, ":-/") || !takeNumber(cursor, 2, month) ||
            !takeAny(cursor, ":-/") || !takeNumber(cursor, 2, day) || !takeAny(cursor, " T") ||
            !takeNumber(cursor, 2, hour) || !takeAny(cursor, ":") || !takeNumber(cursor, 2, minute)) {
        return false;
    }
    if (takeAny(cursor, ":") && !takeNumber(cursor, 2, second)) {
        return false;
    }
    if (year < 1 || month < 1 || month > 12 || day < 1 || day > daysInMonth(year, month) ||
            hour > 23 || minute > 59 || second > 60) {
        return false;
    }
    BxMediaTime time;
    if (takeAny(cursor, ".,")) {
        time.nanoseconds = takeFraction(cursor);
    }
    skipSpaces(cursor);
    if (*cursor) {
        time.hasOffset = takeOffset(cursor, time.offset);
        skipSpaces(cursor);
        if (!time.hasOffset || *cursor) {
            return false;
        }
    }
    time.isKnown = true;
    time.seconds = daysFromCivil(year, month, day) * kBxSecondsPerDay + hour * 3600 + minute * 60 + second;
    out = time;
    return true;
}

static std::string
trimmed(const std::string& text) {
    static const char blanks[] = " \t\r\n\0";
    std::string set(blanks, sizeof(blanks) - 1);
    size_t start = text.find_first_not_of(set);
    if (start == std::string::npos) {
        return "";
    }
    return text.substr(start, text.find_last_not_of(set) - start + 1);
}

static std::string
textOf(id value) {
    NSString* text = nil;
    if ([value isKindOfClass:[NSString class]]) {
        text = value;
    } else if ([value isKindOfClass:[NSNumber class]]) {
        text = [value stringValue];
    }
    NSData* bytes = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    return bytes ? trimmed(std::string(static_cast<const char*>(bytes.bytes), bytes.length)) : std::string();
}

static double
numberOf(id value) {
    double number = [value isKindOfClass:[NSNumber class]] ? [value doubleValue] : std::numeric_limits<double>::quiet_NaN();
    return std::isfinite(number) ? number : std::numeric_limits<double>::quiet_NaN();
}

static id
propertyOf(NSDictionary* properties, CFStringRef group, CFStringRef key) {
    id values = [properties objectForKey:(id)group];
    return [values isKindOfClass:[NSDictionary class]] ? [values objectForKey:(id)key] : nil;
}

static void
fillText(std::string& out, id value) {
    if (out.empty()) {
        out = textOf(value);
    }
}

static void
adoptOffset(BxMediaTime& time, const BxMediaTime& other) {
    if (time.isKnown && !time.hasOffset && other.hasOffset && other.seconds == time.seconds) {
        time.hasOffset = true;
        time.offset = other.offset;
    }
}

static void
shareOffsets(BxMediaMetadata& out) {
    BxMediaTime& captured = out.times[kBxMediaTimeCaptured];
    BxMediaTime& digitized = out.times[kBxMediaTimeDigitized];
    const BxMediaTime& modified = out.times[kBxMediaTimeModified];
    adoptOffset(captured, digitized);
    adoptOffset(captured, modified);
    adoptOffset(digitized, captured);
    adoptOffset(digitized, modified);
}

static void
fillTime(BxMediaTime& out, id date, id fraction, id offset) {
    BxMediaTime time;
    if (out.isKnown || !parseTime(textOf(date), time)) {
        return;
    }
    std::string digits = textOf(fraction);
    const char* cursor = digits.c_str();
    if (isDigit(*cursor)) {
        time.nanoseconds = takeFraction(cursor);
    }
    std::string zone = textOf(offset);
    cursor = zone.c_str();
    int32_t seconds = 0;
    if (!time.hasOffset && *cursor && takeOffset(cursor, seconds) && !*cursor) {
        time.hasOffset = true;
        time.offset = seconds;
    }
    out = time;
}

static void
setPosition(BxMediaMetadata& out, double latitude, double longitude, double altitude) {
    bool isVoid = latitude == 0 && longitude == 0;
    if (!isVoid && std::fabs(latitude) <= 90 && std::fabs(longitude) <= 180) {
        out.values[kBxMediaValueLatitude] = latitude;
        out.values[kBxMediaValueLongitude] = longitude;
        out.values[kBxMediaValueAltitude] = altitude;
    }
}

static void
readImageLocation(NSDictionary* properties, BxMediaMetadata& out) {
    NSDictionary* gps = [properties objectForKey:(id)kCGImagePropertyGPSDictionary];
    if (![gps isKindOfClass:[NSDictionary class]]) {
        return;
    }
    double latitude = numberOf([gps objectForKey:(id)kCGImagePropertyGPSLatitude]);
    double longitude = numberOf([gps objectForKey:(id)kCGImagePropertyGPSLongitude]);
    bool isSouth = textOf([gps objectForKey:(id)kCGImagePropertyGPSLatitudeRef]) == "S";
    bool isWest = textOf([gps objectForKey:(id)kCGImagePropertyGPSLongitudeRef]) == "W";
    double altitude = numberOf([gps objectForKey:(id)kCGImagePropertyGPSAltitude]);
    double altitudeRef = numberOf([gps objectForKey:(id)kCGImagePropertyGPSAltitudeRef]);
    bool isBelow = altitudeRef == 1 || altitudeRef == 3;
    setPosition(
        out,
        isSouth ? -std::fabs(latitude) : latitude,
        isWest ? -std::fabs(longitude) : longitude,
        isBelow ? -std::fabs(altitude) : altitude);
    out.values[kBxMediaValueHeading] = numberOf([gps objectForKey:(id)kCGImagePropertyGPSImgDirection]);
    out.isHeadingMagnetic = textOf([gps objectForKey:(id)kCGImagePropertyGPSImgDirectionRef]) == "M";

    std::string day = textOf([gps objectForKey:(id)kCGImagePropertyGPSDateStamp]);
    std::string clock = textOf([gps objectForKey:(id)kCGImagePropertyGPSTimeStamp]);
    BxMediaTime located;
    if (parseTime(day + " " + clock, located)) {
        located.hasOffset = true;
        out.times[kBxMediaTimeLocated] = located;
    }
}

static void
readImageProperties(NSDictionary* properties, BxMediaMetadata& out) {
    CFStringRef exif = kCGImagePropertyExifDictionary;
    CFStringRef tiff = kCGImagePropertyTIFFDictionary;
    fillTime(
        out.times[kBxMediaTimeCaptured],
        propertyOf(properties, exif, kCGImagePropertyExifDateTimeOriginal),
        propertyOf(properties, exif, kCGImagePropertyExifSubsecTimeOriginal),
        propertyOf(properties, exif, kCGImagePropertyExifOffsetTimeOriginal));
    fillTime(
        out.times[kBxMediaTimeDigitized],
        propertyOf(properties, exif, kCGImagePropertyExifDateTimeDigitized),
        propertyOf(properties, exif, kCGImagePropertyExifSubsecTimeDigitized),
        propertyOf(properties, exif, kCGImagePropertyExifOffsetTimeDigitized));
    fillTime(
        out.times[kBxMediaTimeModified],
        propertyOf(properties, tiff, kCGImagePropertyTIFFDateTime),
        propertyOf(properties, exif, kCGImagePropertyExifSubsecTime),
        propertyOf(properties, exif, kCGImagePropertyExifOffsetTime));
    shareOffsets(out);

    fillText(out.texts[kBxMediaTextMake], propertyOf(properties, tiff, kCGImagePropertyTIFFMake));
    fillText(out.texts[kBxMediaTextModel], propertyOf(properties, tiff, kCGImagePropertyTIFFModel));
    std::string& serial = out.texts[kBxMediaTextBodySerial];
    fillText(serial, propertyOf(properties, exif, kCGImagePropertyExifBodySerialNumber));
    fillText(serial, propertyOf(properties, kCGImagePropertyExifAuxDictionary, kCGImagePropertyExifAuxSerialNumber));
    fillText(serial, propertyOf(properties, kCGImagePropertyDNGDictionary, kCGImagePropertyDNGCameraSerialNumber));
    fillText(serial, propertyOf(properties, kCGImagePropertyMakerCanonDictionary, kCGImagePropertyMakerCanonCameraSerialNumber));
    fillText(serial, propertyOf(properties, kCGImagePropertyMakerNikonDictionary, kCGImagePropertyMakerNikonCameraSerialNumber));
    fillText(serial, propertyOf(properties, kCGImagePropertyCIFFDictionary, kCGImagePropertyCIFFCameraSerialNumber));
    std::string& lens = out.texts[kBxMediaTextLens];
    fillText(lens, propertyOf(properties, exif, kCGImagePropertyExifLensModel));
    fillText(lens, propertyOf(properties, kCGImagePropertyExifAuxDictionary, kCGImagePropertyExifAuxLensModel));
    fillText(lens, propertyOf(properties, kCGImagePropertyMakerCanonDictionary, kCGImagePropertyMakerCanonLensModel));
    fillText(lens, propertyOf(properties, kCGImagePropertyCIFFDictionary, kCGImagePropertyCIFFLensModel));
    fillText(out.texts[kBxMediaTextContentIdentifier], propertyOf(properties, kCGImagePropertyMakerAppleDictionary, (CFStringRef)kBxAppleContentIdentifierKey));

    out.values[kBxMediaValuePixelWidth] = numberOf([properties objectForKey:(id)kCGImagePropertyPixelWidth]);
    out.values[kBxMediaValuePixelHeight] = numberOf([properties objectForKey:(id)kCGImagePropertyPixelHeight]);
    double orientation = numberOf([properties objectForKey:(id)kCGImagePropertyOrientation]);
    if (orientation >= 1 && orientation <= 8) {
        out.values[kBxMediaValueOrientation] = orientation;
    }
    readImageLocation(properties, out);
}

static void
addMissingFacts(BxMediaMetadata& out, const BxMediaMetadata& other) {
    for (int32_t index = 0; index < kBxMediaTimeCount; ++index) {
        if (!out.times[index].isKnown) {
            out.times[index] = other.times[index];
        }
        adoptOffset(out.times[index], other.times[index]);
    }
    for (int32_t index = 0; index < kBxMediaTextCount; ++index) {
        if (out.texts[index].empty()) {
            out.texts[index] = other.texts[index];
        }
    }
}

static void
readRawAsTIFF(NSURL* url, BxMediaMetadata& out) {
    NSDictionary* options = @{(id)kCGImageSourceTypeIdentifierHint: UTTypeTIFF.identifier};
    CGImageSourceRef source = CGImageSourceCreateWithURL((CFURLRef)url, (CFDictionaryRef)options);
    if (!source) {
        return;
    }
    CFStringRef type = CGImageSourceGetType(source);
    if (type && [(NSString*)type isEqualToString:UTTypeTIFF.identifier] && CGImageSourceGetCount(source) > 0) {
        NSDictionary* properties = [(NSDictionary*)CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr) autorelease];
        BxMediaMetadata other;
        readImageProperties(properties, other);
        addMissingFacts(out, other);
    }
    CFRelease(source);
}

static NSString*
tagOf(CGImageMetadataRef tags, NSString* path) {
    return [(NSString*)CGImageMetadataCopyStringValueWithPath(tags, nullptr, (CFStringRef)path) autorelease];
}

static void
fillTimeFromTags(BxMediaTime& out, CGImageMetadataRef tags, NSArray<NSString*>* paths) {
    for (NSString* path in paths) {
        BxMediaTime time;
        fillTime(time, tagOf(tags, path), nil, nil);
        if (!out.isKnown) {
            out = time;
        }
        adoptOffset(out, time);
    }
}

static void
readImageTags(CGImageSourceRef source, size_t index, BxMediaMetadata& out) {
    CGImageMetadataRef tags = CGImageSourceCopyMetadataAtIndex(source, index, nullptr);
    if (!tags) {
        return;
    }
    fillTimeFromTags(out.times[kBxMediaTimeCaptured], tags, @[@"photoshop:DateCreated", @"exif:DateTimeOriginal"]);
    fillTimeFromTags(out.times[kBxMediaTimeDigitized], tags, @[@"xmp:CreateDate", @"exif:DateTimeDigitized"]);
    fillTime(out.times[kBxMediaTimeModified], tagOf(tags, @"xmp:ModifyDate"), nil, tagOf(tags, @"exif:OffsetTime"));
    shareOffsets(out);
    CFRelease(tags);
}

static bool
needsImageTags(const BxMediaMetadata& metadata) {
    return !metadata.times[kBxMediaTimeCaptured].hasOffset ||
        !metadata.times[kBxMediaTimeDigitized].isKnown ||
        !metadata.times[kBxMediaTimeModified].isKnown;
}

static bool
readImage(NSURL* url, BxMediaMetadata& out) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((CFURLRef)url, nullptr);
    if (!source) {
        return false;
    }
    bool isImage = CGImageSourceGetType(source) && CGImageSourceGetCount(source) > 0;
    if (isImage) {
        size_t index = CGImageSourceGetPrimaryImageIndex(source);
        NSDictionary* properties = [(NSDictionary*)CGImageSourceCopyPropertiesAtIndex(source, index, nullptr) autorelease];
        out.kind = kBxMediaKindImage;
        readImageProperties(properties, out);
        if ([(NSString*)CGImageSourceGetType(source) hasSuffix:@"raw-image"]) {
            readRawAsTIFF(url, out);
        }
        if ([(NSString*)CGImageSourceGetType(source) isEqualToString:kBxCanonCIFFType] && !out.times[kBxMediaTimeCaptured].isKnown) {
            out.times[kBxMediaTimeCaptured] = out.times[kBxMediaTimeModified];
        }
        if (needsImageTags(out)) {
            readImageTags(source, index, out);
        }
    }
    CFRelease(source);
    return isImage;
}

static NSString*
itemText(AVMetadataItem* item) {
    NSString* text = item.stringValue;
    if (text) {
        return text;
    }
    NSData* data = item.dataValue;
    if (data.length <= kBxUserDataHeaderSize) {
        return nil;
    }
    const uint8_t* bytes = static_cast<const uint8_t*>(data.bytes);
    size_t length = (static_cast<size_t>(bytes[0]) << 8) | bytes[1];
    length = std::min(length, static_cast<size_t>(data.length) - kBxUserDataHeaderSize);
    return [[[NSString alloc] initWithBytes:bytes + kBxUserDataHeaderSize length:length encoding:NSUTF8StringEncoding] autorelease];
}

static NSArray<NSString*>*
itemTexts(NSArray<AVMetadataItem*>* items, NSArray<NSString*>* identifiers, AVMetadataKey commonKey) {
    NSMutableArray<NSString*>* texts = [NSMutableArray array];
    for (NSString* identifier in identifiers) {
        for (AVMetadataItem* item in items) {
            NSString* text = [item.identifier isEqualToString:identifier] ? itemText(item) : nil;
            if (text) {
                [texts addObject:text];
            }
        }
    }
    for (AVMetadataItem* item in items) {
        NSString* text = commonKey && [item.commonKey isEqualToString:commonKey] ? itemText(item) : nil;
        if (text) {
            [texts addObject:text];
        }
    }
    return texts;
}

static double
takeSigned(const char*& cursor, int32_t& wholeDigits) {
    double sign = *cursor == '-' ? -1 : 1;
    wholeDigits = 0;
    if (!takeAny(cursor, "+-")) {
        return std::numeric_limits<double>::quiet_NaN();
    }
    double value = 0;
    for (; isDigit(*cursor); ++cursor) {
        value = value * 10 + (*cursor - '0');
        ++wholeDigits;
    }
    double place = 1;
    if (wholeDigits > 0 && takeAny(cursor, ".")) {
        for (; isDigit(*cursor); ++cursor) {
            value = value * 10 + (*cursor - '0');
            place *= 10;
        }
    }
    return wholeDigits > 0 ? sign * value / place : std::numeric_limits<double>::quiet_NaN();
}

static double
takeDegrees(const char*& cursor, int32_t degreeDigits) {
    int32_t wholeDigits = 0;
    double value = takeSigned(cursor, wholeDigits);
    if (wholeDigits < degreeDigits + 2) {
        return value;
    }
    double rest = std::fabs(value);
    double seconds = 0;
    if (wholeDigits >= degreeDigits + 4) {
        seconds = std::fmod(rest, 100);
        rest = std::floor(rest / 100);
    }
    double degrees = std::floor(rest / 100) + std::fmod(rest, 100) / 60 + seconds / 3600;
    return value < 0 ? -degrees : degrees;
}

static void
readPosition(const std::string& text, BxMediaMetadata& out) {
    const char* cursor = text.c_str();
    double latitude = takeDegrees(cursor, 2);
    double longitude = takeDegrees(cursor, 3);
    int32_t wholeDigits = 0;
    double altitude = takeSigned(cursor, wholeDigits);
    setPosition(out, latitude, longitude, altitude);
}

static void
readMovieTimes(AVAsset* asset, NSArray<AVMetadataItem*>* items, BxMediaMetadata& out) {
    NSArray<NSString*>* captured = itemTexts(
        items,
        @[AVMetadataIdentifierQuickTimeMetadataCreationDate, AVMetadataIdentifierQuickTimeUserDataCreationDate, @"uiso/%A9day"],
        AVMetadataCommonKeyCreationDate);
    for (NSString* text in captured) {
        fillTime(out.times[kBxMediaTimeCaptured], text, nil, nil);
    }
    for (NSString* text in itemTexts(items, @[@"mdta/com.apple.quicktime.location.date"], nil)) {
        fillTime(out.times[kBxMediaTimeLocated], text, nil, nil);
    }
    bool isHeaderDate = [itemTexts(items, @[], AVMetadataCommonKeyCreationDate) count] == 0;
    NSDate* header = isHeaderDate ? asset.creationDate.dateValue : nil;
    if (header) {
        BxMediaTime& time = out.times[kBxMediaTimeHeader];
        time.isKnown = true;
        time.hasOffset = true;
        time.seconds = static_cast<int64_t>(std::floor(header.timeIntervalSince1970));
    }
}

static void
readMovieItems(NSArray<AVMetadataItem*>* items, BxMediaMetadata& out) {
    for (NSString* text in itemTexts(
            items,
            @[AVMetadataIdentifierQuickTimeMetadataLocationISO6709, AVMetadataIdentifierQuickTimeUserDataLocationISO6709, @"uiso/%A9xyz"],
            AVMetadataCommonKeyLocation)) {
        if (std::isnan(out.values[kBxMediaValueLatitude])) {
            readPosition(textOf(text), out);
        }
    }
    for (NSString* text in itemTexts(items, @[@"mdta/com.apple.quicktime.direction.facing"], nil)) {
        std::string degrees = textOf(text);
        char* end = nullptr;
        double heading = strtod(degrees.c_str(), &end);
        if (end != degrees.c_str() && std::isfinite(heading) && std::isnan(out.values[kBxMediaValueHeading])) {
            out.values[kBxMediaValueHeading] = heading;
        }
    }
    NSString* make = [itemTexts(
        items,
        @[AVMetadataIdentifierQuickTimeMetadataMake, AVMetadataIdentifierQuickTimeUserDataMake, @"uiso/%A9mak", @"mdta/com.android.manufacturer"],
        AVMetadataCommonKeyMake) firstObject];
    NSString* model = [itemTexts(
        items,
        @[AVMetadataIdentifierQuickTimeMetadataModel, AVMetadataIdentifierQuickTimeUserDataModel, @"uiso/%A9mod", @"mdta/com.android.model"],
        AVMetadataCommonKeyModel) firstObject];
    fillText(out.texts[kBxMediaTextMake], make);
    fillText(out.texts[kBxMediaTextModel], model);
    fillText(out.texts[kBxMediaTextLens], [itemTexts(items, @[@"mdta/com.apple.quicktime.camera.lens_model"], nil) firstObject]);
    fillText(
        out.texts[kBxMediaTextContentIdentifier],
        [itemTexts(items, @[AVMetadataIdentifierQuickTimeMetadataContentIdentifier], nil) firstObject]);
}

static bool
readVideoTrack(AVAssetTrack* track, BxMediaMetadata& out) {
    static const int32_t orientations[] = {1, 6, 3, 8};
    static const int32_t mirroredOrientations[] = {2, 7, 4, 5};
    if (!bxMediaWaitForKeys(track, @[@"naturalSize", @"preferredTransform", @"formatDescriptions", @"metadata"], out.message)) {
        return false;
    }
    bool isMirrored = false;
    int32_t turns = bxMediaQuarterTurns(track.preferredTransform, isMirrored);
    CGSize shown = bxMediaShownSize(track);
    out.values[kBxMediaValuePixelWidth] = std::round(shown.width);
    out.values[kBxMediaValuePixelHeight] = std::round(shown.height);
    out.values[kBxMediaValueOrientation] = (isMirrored ? mirroredOrientations : orientations)[turns];
    readMovieItems(track.metadata, out);
    return true;
}

static bool
readMovie(NSURL* url, BxMediaMetadata& out) {
    AVURLAsset* asset = bxMediaMovieAsset(url);
    if (!bxMediaWaitForKeys(asset, @[@"tracks", @"duration", @"metadata", @"creationDate"], out.message)) {
        if ([asset statusOfValueForKey:@"tracks" error:nil] == AVKeyValueStatusLoading) {
            out.status = kBxMediaMetadataUnreadable;
        }
        return false;
    }
    AVAssetTrack* video = [[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
    bool hasAudio = [[asset tracksWithMediaType:AVMediaTypeAudio] count] > 0;
    if (!video && !hasAudio) {
        out.message = "The file holds no audio or video";
        return false;
    }
    out.kind = video ? kBxMediaKindVideo : kBxMediaKindAudio;
    int64_t duration = bxFlicksFromTime(asset.duration);
    out.duration = duration > 0 ? duration : -1;
    readMovieTimes(asset, asset.metadata, out);
    readMovieItems(asset.metadata, out);
    return !video || readVideoTrack(video, out);
}

static bool
readNamedMedia(NSURL* url, BxMediaMetadata& out) {
    UTType* type = [UTType typeWithFilenameExtension:url.pathExtension];
    if (bxMediaIsNamedAsMovie(url)) {
        return readMovie(url, out) || readImage(url, out);
    }
    if ([type conformsToType:UTTypeRAWImage]) {
        out.message = "The raw image format is not supported";
        return readImage(url, out);
    }
    return readImage(url, out) || readMovie(url, out);
}

static void
readMetadata(const char* path, BxMediaMetadata& out) {
    if (!bxMediaCanReadFile(path, out.message)) {
        out.status = kBxMediaMetadataUnreadable;
        return;
    }
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
    if (readNamedMedia(url, out)) {
        out.status = kBxMediaMetadataSucceeded;
        out.message.clear();
    } else if (out.status == kBxMediaMetadataSucceeded) {
        out.status = kBxMediaMetadataUnrecognized;
    }
}

extern "C" void*
brixMediaMetadataRead(const char* path) {
    BxMediaMetadata* metadata = new BxMediaMetadata();
    @autoreleasepool {
        readMetadata(path, *metadata);
    }
    return metadata;
}

extern "C" void
brixMediaMetadataRelease(void* metadata) {
    delete getMetadata(metadata);
}

extern "C" int32_t
brixMediaMetadataGetStatus(void* metadata) {
    return getMetadata(metadata)->status;
}

extern "C" const char*
brixMediaMetadataGetMessage(void* metadata) {
    return getMetadata(metadata)->message.c_str();
}

extern "C" int32_t
brixMediaMetadataGetKind(void* metadata) {
    return getMetadata(metadata)->kind;
}

extern "C" int64_t
brixMediaMetadataGetDuration(void* metadata) {
    return getMetadata(metadata)->duration;
}

extern "C" bool
brixMediaMetadataIsHeadingMagnetic(void* metadata) {
    return getMetadata(metadata)->isHeadingMagnetic;
}

extern "C" double
brixMediaMetadataGetValue(void* metadata, int32_t value) {
    return getMetadata(metadata)->values[value];
}

extern "C" const char*
brixMediaMetadataGetText(void* metadata, int32_t text) {
    return getMetadata(metadata)->texts[text].c_str();
}

extern "C" bool
brixMediaMetadataHasTime(void* metadata, int32_t time) {
    return getMetadata(metadata)->times[time].isKnown;
}

extern "C" int64_t
brixMediaMetadataGetTimeSeconds(void* metadata, int32_t time) {
    return getMetadata(metadata)->times[time].seconds;
}

extern "C" int32_t
brixMediaMetadataGetTimeNanoseconds(void* metadata, int32_t time) {
    return getMetadata(metadata)->times[time].nanoseconds;
}

extern "C" bool
brixMediaMetadataHasTimeOffset(void* metadata, int32_t time) {
    return getMetadata(metadata)->times[time].hasOffset;
}

extern "C" int32_t
brixMediaMetadataGetTimeOffset(void* metadata, int32_t time) {
    return getMetadata(metadata)->times[time].offset;
}
