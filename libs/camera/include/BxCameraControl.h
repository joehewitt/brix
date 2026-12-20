#ifndef BX_CAMERA_CONTROL_H
#define BX_CAMERA_CONTROL_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxControlSystemZoom = 0,
    kBxControlSystemExposureBias = 1,
    kBxControlSlider = 2,
    kBxControlPicker = 3,
};

enum {
    kBxControlsInactive = 0,
    kBxControlsActive = 1,
    kBxControlsFullscreen = 2,
};

enum {
    kBxControlChangeValues = 1,
    kBxControlChangeState = 2,
    kBxControlChangeSupport = 4,
};

extern "C" void brixCameraSessionBeginControls(void* session);
extern "C" void brixCameraSessionAddControl(
    void* session,
    int32_t kind,
    const char* title,
    const char* symbol,
    double minimum,
    double maximum,
    double step,
    double value,
    const char* format,
    bool enabled
);
extern "C" void brixCameraSessionAddControlOption(void* session, const char* title);
extern "C" void brixCameraSessionCommitControls(void* session);
extern "C" void brixCameraSessionSetControlValue(void* session, int32_t index, double value);
extern "C" void brixCameraSessionSimulateControl(void* session, int32_t index, double value);
extern "C" void brixCameraSessionSimulateControlsState(void* session, int32_t state);

extern "C" int32_t brixCameraSessionTakeControlDescriptor(void* session);
extern "C" BRIX_WITHOUT_GC uint32_t brixCameraSessionTakeControlChanges(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetControlCount(void* session);
extern "C" BRIX_WITHOUT_GC double brixCameraSessionGetControlValue(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC bool brixCameraSessionIsControlInstalled(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetControlsState(void* session);
extern "C" BRIX_WITHOUT_GC bool brixCameraSessionSupportsControls(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixCameraSessionGetMaxControls(void* session);

#endif
