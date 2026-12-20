#ifndef BX_CAMERA_METADATA_H
#define BX_CAMERA_METADATA_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxDetectFace = 0,
    kBxDetectHumanBody = 1,
    kBxDetectHumanFullBody = 2,
    kBxDetectCatBody = 3,
    kBxDetectDogBody = 4,
    kBxDetectSalientObject = 5,
    kBxDetectQRCode = 6,
    kBxDetectMatrixCode = 7,
    kBxDetectBarcode = 8,
    kBxDetectKindCount = 9,
};

enum {
    kBxSymbologyNone = 0,
    kBxSymbologyQR = 1,
    kBxSymbologyMicroQR = 2,
    kBxSymbologyAztec = 3,
    kBxSymbologyDataMatrix = 4,
    kBxSymbologyPDF417 = 5,
    kBxSymbologyMicroPDF417 = 6,
    kBxSymbologyEAN13 = 7,
    kBxSymbologyEAN8 = 8,
    kBxSymbologyUPCE = 9,
    kBxSymbologyCode39 = 10,
    kBxSymbologyCode39Mod43 = 11,
    kBxSymbologyCode93 = 12,
    kBxSymbologyCode128 = 13,
    kBxSymbologyITF14 = 14,
    kBxSymbologyInterleaved2of5 = 15,
    kBxSymbologyCodabar = 16,
    kBxSymbologyGS1DataBar = 17,
    kBxSymbologyGS1DataBarExpanded = 18,
    kBxSymbologyGS1DataBarLimited = 19,
};

enum {
    kBxDetectionChangeObjects = 1,
    kBxDetectionChangeCodes = 2,
    kBxDetectionChangeSupport = 4,
};

enum {
    kBxDetectionX = 0,
    kBxDetectionY = 1,
    kBxDetectionWidth = 2,
    kBxDetectionHeight = 3,
    kBxDetectionYaw = 4,
    kBxDetectionRoll = 5,
    kBxDetectionHasYaw = 6,
    kBxDetectionHasRoll = 7,
    kBxDetectionSymbology = 8,
    kBxDetectionValueCount = 9,
};

extern "C" void brixCameraSessionSetDetections(void* session, uint32_t kinds);
extern "C" int32_t brixCameraSessionTakeDetectionDescriptor(void* session);
extern "C" BRIX_WITHOUT_GC uint32_t brixCameraSessionTakeDetectionChanges(void* session);
extern "C" BRIX_WITHOUT_GC uint32_t brixCameraSessionGetSupportedDetections(void* session);

extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionCopyDetections(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetDetectionCount(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetDetectionKind(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC int64_t brixCameraSessionGetDetectionId(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetDetectionValue(void* session, int32_t index, int32_t key);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetDetectionPayload(void* session, int32_t index);

extern "C" BRIX_WITHOUT_GC bool brixCameraSessionNextCodeScan(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetCodeScanValue(void* session, int32_t key);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetCodeScanCornerCount(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetCodeScanCorner(void* session, int32_t index, bool vertical);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetCodeScanPayload(void* session);

#endif
