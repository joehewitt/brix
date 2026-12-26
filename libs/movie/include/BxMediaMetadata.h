#ifndef BX_MEDIA_METADATA_H
#define BX_MEDIA_METADATA_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxMediaMetadataSucceeded = 0,
    kBxMediaMetadataUnreadable = 1,
    kBxMediaMetadataUnrecognized = 2,
};

enum {
    kBxMediaKindImage = 1,
    kBxMediaKindVideo = 2,
    kBxMediaKindAudio = 3,
};

enum {
    kBxMediaTimeCaptured = 0,
    kBxMediaTimeDigitized = 1,
    kBxMediaTimeModified = 2,
    kBxMediaTimeLocated = 3,
    kBxMediaTimeHeader = 4,
    kBxMediaTimeCount = 5,
};

enum {
    kBxMediaValueLatitude = 0,
    kBxMediaValueLongitude = 1,
    kBxMediaValueAltitude = 2,
    kBxMediaValueHeading = 3,
    kBxMediaValuePixelWidth = 4,
    kBxMediaValuePixelHeight = 5,
    kBxMediaValueOrientation = 6,
    kBxMediaValueCount = 7,
};

enum {
    kBxMediaTextMake = 0,
    kBxMediaTextModel = 1,
    kBxMediaTextBodySerial = 2,
    kBxMediaTextLens = 3,
    kBxMediaTextContentIdentifier = 4,
    kBxMediaTextCount = 5,
};

extern "C" void* brixMediaMetadataRead(const char* path);
extern "C" void brixMediaMetadataRelease(void* metadata);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaMetadataGetStatus(void* metadata);
extern "C" const char* brixMediaMetadataGetMessage(void* metadata);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaMetadataGetKind(void* metadata);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaMetadataGetDuration(void* metadata);
extern "C" BRIX_WITHOUT_GC bool brixMediaMetadataIsHeadingMagnetic(void* metadata);
extern "C" BRIX_WITHOUT_GC double brixMediaMetadataGetValue(void* metadata, int32_t value);
extern "C" const char* brixMediaMetadataGetText(void* metadata, int32_t text);
extern "C" BRIX_WITHOUT_GC bool brixMediaMetadataHasTime(void* metadata, int32_t time);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaMetadataGetTimeSeconds(void* metadata, int32_t time);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaMetadataGetTimeNanoseconds(void* metadata, int32_t time);
extern "C" BRIX_WITHOUT_GC bool brixMediaMetadataHasTimeOffset(void* metadata, int32_t time);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaMetadataGetTimeOffset(void* metadata, int32_t time);

#endif
