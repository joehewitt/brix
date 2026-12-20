#ifndef BX_CAMERA_PHOTO_H
#define BX_CAMERA_PHOTO_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxCameraEventPhoto = 32,
    kBxCameraEventReadiness = 33,
    kBxCameraEventShutter = 34,
};

enum {
    kBxPhotoPhaseWillCapture = 1,
    kBxPhotoPhaseCaptured = 2,
    kBxPhotoPhaseFinished = 3,
};

enum {
    kBxPhotoReadinessNotRunning = 0,
    kBxPhotoReadinessReady = 1,
    kBxPhotoReadinessMomentarily = 2,
    kBxPhotoReadinessWaitingForCapture = 3,
    kBxPhotoReadinessWaitingForProcessing = 4,
};

enum {
    kBxPhotoConfigProRaw = 1,
    kBxPhotoConfigLivePhoto = 2,
    kBxPhotoConfigDepth = 4,
    kBxPhotoConfigPortraitMatte = 8,
    kBxPhotoConfigZeroShutterLag = 16,
    kBxPhotoConfigResponsiveCapture = 32,
    kBxPhotoConfigDeferredDelivery = 64,
};

enum {
    kBxPhotoCodecHEIF = 0,
    kBxPhotoCodecJPEG = 1,
};

enum {
    kBxPhotoRawNone = 0,
    kBxPhotoRawProRaw = 1,
    kBxPhotoRawBayer = 2,
};

enum {
    kBxPhotoSettingsSaveProcessedWithRaw = 1,
    kBxPhotoSettingsDepth = 2,
    kBxPhotoSettingsPortraitMatte = 4,
    kBxPhotoSettingsLivePhoto = 8,
    kBxPhotoSettingsDisparity = 16,
};

enum {
    kBxPhotoMatteHair = 1,
    kBxPhotoMatteSkin = 2,
    kBxPhotoMatteTeeth = 4,
    kBxPhotoMatteGlasses = 8,
};

enum {
    kBxPhotoPathProcessed = 0,
    kBxPhotoPathRaw = 1,
    kBxPhotoPathLiveVideo = 2,
    kBxPhotoPathProxy = 3,
    kBxPhotoPathDepth = 4,
    kBxPhotoPathCount = 5,
};

enum {
    kBxPhotoValueWidth = 0,
    kBxPhotoValueHeight = 1,
    kBxPhotoValueRawWidth = 2,
    kBxPhotoValueRawHeight = 3,
    kBxPhotoValueISO = 4,
    kBxPhotoValueExposureDuration = 5,
    kBxPhotoValueAperture = 6,
    kBxPhotoValueFocalLength = 7,
    kBxPhotoValueFocalLength35 = 8,
    kBxPhotoValueOrientation = 9,
    kBxPhotoValueFlashFired = 10,
    kBxPhotoValueTime = 11,
    kBxPhotoValuePortraitMatte = 12,
    kBxPhotoValueMattes = 13,
    kBxPhotoValueDepthWidth = 14,
    kBxPhotoValueDepthHeight = 15,
    kBxPhotoValueDepthKind = 16,
    kBxPhotoValueDepthAccuracy = 17,
    kBxPhotoValueDepthFiltered = 18,
    kBxPhotoValueDepthQuality = 19,
    kBxPhotoValueDepthMin = 20,
    kBxPhotoValueDepthMax = 21,
    kBxPhotoValueCalibrated = 22,
    kBxPhotoValueReferenceWidth = 23,
    kBxPhotoValueReferenceHeight = 24,
    kBxPhotoValuePixelSize = 25,
    kBxPhotoValueDistortionCenterX = 26,
    kBxPhotoValueDistortionCenterY = 27,
    kBxPhotoValueErrorCode = 28,
    kBxPhotoValueLiveDuration = 29,
    kBxPhotoValueLivePhotoTime = 30,
    kBxPhotoValueCount = 31,
};

enum {
    kBxShutterPrimary = 0,
    kBxShutterSecondary = 1,
};

enum {
    kBxShutterBegan = 0,
    kBxShutterEnded = 1,
    kBxShutterCancelled = 2,
};

extern "C" void brixCameraSessionConfigurePhotos(void* session, bool enabled, int32_t maxWidth, int32_t maxHeight, int32_t flags, int32_t quality);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetReadiness(void* session);

extern "C" void* brixCameraPhotoSettingsCreate(int32_t codec, int32_t raw, int32_t flash, int32_t quality, int32_t flags, int32_t mattes);
extern "C" void brixCameraPhotoSettingsRelease(void* settings);
extern "C" void brixCameraPhotoSettingsAddBracket(void* settings, double bias);
extern "C" void brixCameraPhotoSettingsSetLocation(
    void* settings,
    double latitude,
    double longitude,
    bool hasAltitude,
    double altitude,
    bool hasHeading,
    double heading,
    bool hasTime,
    int64_t seconds
);
extern "C" int64_t brixCameraSessionTakePhoto(void* session, void* settings);

extern "C" bool brixCameraSessionNextPhotoEvent(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetPhotoPhase(void* session);
extern "C" BRIX_WITHOUT_GC int64_t brixCameraSessionGetPhotoId(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetPhotoValue(void* session, int32_t key);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetPhotoPath(void* session, int32_t which);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetPhotoBracketCount(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetPhotoBracketPath(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetPhotoLens(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetPhotoError(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetPhotoIntrinsic(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetPhotoExtrinsic(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetPhotoDistortionCount(void* session, bool inverse);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetPhotoDistortion(void* session, bool inverse, int32_t index);

extern "C" int64_t brixCameraPhotoReadDepth(const char* path, float* values, int64_t count);

extern "C" void brixCameraSessionSetHardwareShutter(void* session, void* layer, bool enabled);

#endif
