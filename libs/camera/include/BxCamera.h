#ifndef BX_CAMERA_H
#define BX_CAMERA_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxCameraAccessNotDetermined = 0,
    kBxCameraAccessAuthorized = 1,
    kBxCameraAccessDenied = 2,
    kBxCameraAccessRestricted = 3,
};

enum {
    kBxCameraPositionUnspecified = 0,
    kBxCameraPositionBack = 1,
    kBxCameraPositionFront = 2,
};

enum {
    kBxCameraKindWide = 0,
    kBxCameraKindUltraWide = 1,
    kBxCameraKindTelephoto = 2,
    kBxCameraKindDual = 3,
    kBxCameraKindDualWide = 4,
    kBxCameraKindTriple = 5,
    kBxCameraKindTrueDepth = 6,
    kBxCameraKindLiDARDepth = 7,
    kBxCameraKindExternal = 8,
    kBxCameraKindContinuity = 9,
    kBxCameraKindSynthetic = 10,
    kBxCameraKindOther = 11,
};

enum {
    kBxCameraStatusIdle = 0,
    kBxCameraStatusStarting = 1,
    kBxCameraStatusRunning = 2,
    kBxCameraStatusInterrupted = 3,
    kBxCameraStatusStopped = 4,
    kBxCameraStatusFailed = 5,
    kBxCameraStatusReconfiguring = 6,
};

enum {
    kBxCameraEventStatus = 1,
    kBxCameraEventError = 2,
    kBxCameraEventInterrupted = 3,
    kBxCameraEventResumed = 4,
    kBxCameraEventFormat = 5,
    kBxCameraEventDevice = 6,
    kBxCameraEventConfiguration = 7,
    kBxCameraEventPressure = 8,
};

enum {
    kBxCameraErrorAccessDenied = 1,
    kBxCameraErrorAccessRestricted = 2,
    kBxCameraErrorNoDevice = 3,
    kBxCameraErrorConfiguration = 4,
    kBxCameraErrorRuntime = 5,
};

enum {
    kBxCameraInterruptionOther = 0,
    kBxCameraInterruptionInUse = 1,
    kBxCameraInterruptionBackground = 2,
    kBxCameraInterruptionMultitasking = 3,
    kBxCameraInterruptionSystemPressure = 4,
};

enum {
    kBxCameraPixelOther = 0,
    kBxCameraPixel420Video = 1,
    kBxCameraPixel420Full = 2,
    kBxCameraPixel420TenBitVideo = 3,
    kBxCameraPixel420TenBitFull = 4,
    kBxCameraPixel422TenBitVideo = 5,
    kBxCameraPixel422TenBitFull = 6,
    kBxCameraPixel422 = 7,
    kBxCameraPixelBGRA = 8,
};

enum {
    kBxCameraColorAutomatic = -1,
    kBxCameraColorSRGB = 0,
    kBxCameraColorDisplayP3 = 1,
    kBxCameraColorHLG = 2,
    kBxCameraColorAppleLog = 3,
};

enum {
    kBxCameraStabilizationAuto = -1,
    kBxCameraStabilizationOff = 0,
    kBxCameraStabilizationStandard = 1,
    kBxCameraStabilizationCinematic = 2,
    kBxCameraStabilizationCinematicExtended = 3,
    kBxCameraStabilizationPreviewOptimized = 4,
    kBxCameraStabilizationCinematicExtendedEnhanced = 5,
};

enum {
    kBxCameraFocusContinuous = 0,
    kBxCameraFocusOnce = 1,
    kBxCameraFocusLocked = 2,
};

enum {
    kBxCameraFocusRangeNone = 0,
    kBxCameraFocusRangeNear = 1,
    kBxCameraFocusRangeFar = 2,
};

enum {
    kBxCameraExposureContinuous = 0,
    kBxCameraExposureLocked = 1,
    kBxCameraExposureCustom = 2,
};

enum {
    kBxCameraWhiteBalanceContinuous = 0,
    kBxCameraWhiteBalanceLocked = 1,
    kBxCameraWhiteBalanceTemperature = 2,
    kBxCameraWhiteBalanceGains = 3,
    kBxCameraWhiteBalanceGrayWorld = 4,
};

enum {
    kBxCameraPressureNominal = 0,
    kBxCameraPressureFair = 1,
    kBxCameraPressureSerious = 2,
    kBxCameraPressureCritical = 3,
    kBxCameraPressureShutdown = 4,
};

enum {
    kBxCameraPressureFactorSystemTemperature = 1,
    kBxCameraPressureFactorPeakPower = 2,
    kBxCameraPressureFactorDepthModuleTemperature = 4,
    kBxCameraPressureFactorCameraTemperature = 8,
};

enum {
    kBxCameraPressureLevel = 0,
    kBxCameraPressureFactors = 1,
    kBxCameraPressureThermal = 2,
    kBxCameraPressureSystem = 3,
};

enum {
    kBxCameraFormatWidth = 0,
    kBxCameraFormatHeight = 1,
    kBxCameraFormatPixel = 2,
    kBxCameraFormatFourCC = 3,
    kBxCameraFormatMinRate = 4,
    kBxCameraFormatMaxRate = 5,
    kBxCameraFormatColorSpaces = 6,
    kBxCameraFormatBinned = 7,
    kBxCameraFormatHDR = 8,
    kBxCameraFormatPhotoWidth = 9,
    kBxCameraFormatPhotoHeight = 10,
    kBxCameraFormatFieldOfView = 11,
    kBxCameraFormatMaxZoom = 12,
    kBxCameraFormatMinISO = 13,
    kBxCameraFormatMaxISO = 14,
    kBxCameraFormatMinExposure = 15,
    kBxCameraFormatMaxExposure = 16,
    kBxCameraFormatStabilizations = 17,
    kBxCameraFormatMinFocusDistance = 18,
    kBxCameraFormatValueCount = 19,
};

enum {
    kBxCameraCapabilityFormat = 0,
    kBxCameraCapabilityColorSpace = 1,
    kBxCameraCapabilityStabilization = 2,
    kBxCameraCapabilityMinRate = 3,
    kBxCameraCapabilityMaxRate = 4,
    kBxCameraCapabilityMinZoom = 5,
    kBxCameraCapabilityMaxZoom = 6,
    kBxCameraCapabilityDisplayMultiplier = 7,
    kBxCameraCapabilityMinISO = 8,
    kBxCameraCapabilityMaxISO = 9,
    kBxCameraCapabilityMinExposure = 10,
    kBxCameraCapabilityMaxExposure = 11,
    kBxCameraCapabilityMinBias = 12,
    kBxCameraCapabilityMaxBias = 13,
    kBxCameraCapabilityMaxGain = 14,
    kBxCameraCapabilityMinFocusDistance = 15,
    kBxCameraCapabilityFocusModes = 16,
    kBxCameraCapabilityExposureModes = 17,
    kBxCameraCapabilityWhiteBalanceModes = 18,
    kBxCameraCapabilityFeatures = 19,
    kBxCameraCapabilityStabilizations = 20,
    kBxCameraCapabilityFieldOfView = 21,
    kBxCameraCapabilityAperture = 22,
    kBxCameraCapabilityColorSpaces = 23,
    kBxCameraCapabilityCount = 24,
};

enum {
    kBxCameraFeatureFocusPoint = 1,
    kBxCameraFeatureExposurePoint = 2,
    kBxCameraFeatureFocusRange = 4,
    kBxCameraFeatureLensPosition = 8,
    kBxCameraFeatureCustomGains = 16,
    kBxCameraFeatureTorch = 32,
    kBxCameraFeatureZoom = 64,
    kBxCameraFeatureBias = 128,
    kBxCameraFeatureMaxExposure = 256,
};

enum {
    kBxCameraMeterISO = 0,
    kBxCameraMeterExposureDuration = 1,
    kBxCameraMeterLensPosition = 2,
    kBxCameraMeterExposureOffset = 3,
    kBxCameraMeterExposureBias = 4,
    kBxCameraMeterGainRed = 5,
    kBxCameraMeterGainGreen = 6,
    kBxCameraMeterGainBlue = 7,
    kBxCameraMeterTemperature = 8,
    kBxCameraMeterTint = 9,
    kBxCameraMeterZoom = 10,
    kBxCameraMeterLens = 11,
    kBxCameraMeterFlags = 12,
    kBxCameraMeterTorchLevel = 13,
    kBxCameraMeterAperture = 14,
    kBxCameraMeterFocusMode = 15,
    kBxCameraMeterExposureMode = 16,
    kBxCameraMeterWhiteBalanceMode = 17,
    kBxCameraMeterCount = 18,
};

enum {
    kBxCameraMeterAdjustingFocus = 1,
    kBxCameraMeterAdjustingExposure = 2,
    kBxCameraMeterAdjustingWhiteBalance = 4,
    kBxCameraMeterTorchAvailable = 8,
    kBxCameraMeterTorchActive = 16,
    kBxCameraMeterRampingZoom = 32,
};

enum {
    kBxCameraSimulateInterruption = 1,
    kBxCameraSimulateResume = 2,
    kBxCameraSimulatePressure = 3,
    kBxCameraSimulateMediaReset = 4,
};

extern "C" BRIX_WITHOUT_GC int32_t brixCameraGetAccess(void);
extern "C" int32_t brixCameraRequestAccess(void);
extern "C" int32_t brixCameraFinishAccessRequest(int32_t descriptor);
extern "C" BRIX_WITHOUT_GC bool brixCameraPrefersSynthetic(void);

extern "C" void* brixCameraDevicesCopy(bool synthetic);
extern "C" void brixCameraDevicesRelease(void* devices);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraDevicesCount(void* devices);
extern "C" BRIX_WITHOUT_GC const char* brixCameraDevicesGetId(void* devices, int32_t index);
extern "C" BRIX_WITHOUT_GC const char* brixCameraDevicesGetName(void* devices, int32_t index);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraDevicesGetPosition(void* devices, int32_t index);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraDevicesGetKind(void* devices, int32_t index);

extern "C" void* brixCameraFormatsCopy(const char* device);
extern "C" void brixCameraFormatsRelease(void* formats);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraFormatsCount(void* formats);
extern "C" BRIX_WITHOUT_GC double brixCameraFormatsGetValue(void* formats, int32_t index, int32_t key);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraFormatsGetRateCount(void* formats, int32_t index);
extern "C" BRIX_WITHOUT_GC double brixCameraFormatsGetRate(void* formats, int32_t index, int32_t range, bool maximum);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraFormatsGetLensCount(void* formats);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraFormatsGetLensKind(void* formats, int32_t lens);
extern "C" BRIX_WITHOUT_GC double brixCameraFormatsGetLensZoom(void* formats, int32_t lens);

extern "C" void* brixCameraSessionCreate(const char* device, int32_t position, bool synthetic);
extern "C" void brixCameraSessionRelease(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetEventDescriptor(void* session);
extern "C" int32_t brixCameraSessionDrainEvents(int32_t descriptor);
extern "C" BRIX_WITHOUT_GC bool brixCameraSessionNextEvent(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetEventKind(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetEventCode(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetEventMessage(void* session);

extern "C" void brixCameraSessionStart(void* session);
extern "C" void brixCameraSessionStop(void* session);
extern "C" void brixCameraSessionSelect(void* session, const char* device, int32_t position);
extern "C" void brixCameraSessionSetPreviewLayer(void* session, void* layer);

extern "C" void brixCameraSessionSelectFormat(void* session, const char* device, int32_t index);
extern "C" void brixCameraSessionSetColorSpace(void* session, int32_t space);
extern "C" void brixCameraSessionSetStabilization(void* session, int32_t mode);
extern "C" void brixCameraSessionSetFrameRate(void* session, int64_t numerator, int64_t denominator);

extern "C" void brixCameraSessionSetZoom(void* session, double factor, double rate);
extern "C" void brixCameraSessionSetFocus(void* session, int32_t mode, double lens, bool pointed, double x, double y, int32_t range, bool retrigger);
extern "C" void brixCameraSessionSetExposure(
    void* session,
    int32_t mode,
    int64_t duration,
    double iso,
    double bias,
    bool pointed,
    double x,
    double y,
    int64_t longest,
    bool retrigger
);
extern "C" void brixCameraSessionSetWhiteBalance(
    void* session,
    int32_t mode,
    double temperature,
    double tint,
    double red,
    double green,
    double blue
);
extern "C" void brixCameraSessionSetTorch(void* session, double level);
extern "C" void brixCameraSessionSimulate(void* session, int32_t kind, int32_t code, int32_t detail);

extern "C" BRIX_WITHOUT_GC void brixCameraSessionCopyConfiguration(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetCapability(void* session, int32_t key);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetLensCount(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetLensKind(void* session, int32_t lens);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetLensZoom(void* session, int32_t lens);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetPressure(void* session, int32_t key);
extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionPeekMeter(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetMeter(void* session, int32_t key);

extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetStatus(void* session);
extern "C" BRIX_WITHOUT_GC bool brixCameraSessionIsSynthetic(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixCameraSessionGetDeviceId(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetFrameWidth(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetFrameHeight(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetPreviewAngle(void* session);

extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionGetFrameSerial(void* session);
extern "C" BRIX_WITHOUT_GC void* brixCameraSessionTakeFrame(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionGetTakenSerial(void* session);
extern "C" BRIX_WITHOUT_GC int64_t brixCameraSessionGetTakenTime(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetTakenAngle(void* session);
extern "C" BRIX_WITHOUT_GC bool brixCameraSessionGetTakenMirrored(void* session);
extern "C" BRIX_WITHOUT_GC uint64_t brixCameraSessionGetFramesDropped(void* session);

#endif
