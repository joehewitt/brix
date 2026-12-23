#ifndef BX_LOCATION_H
#define BX_LOCATION_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxLocationAuthorizationNotDetermined = 0,
    kBxLocationAuthorizationDenied = 1,
    kBxLocationAuthorizationRestricted = 2,
    kBxLocationAuthorizationWhenInUse = 3,
    kBxLocationAuthorizationAlways = 4,
};

enum {
    kBxLocationAccuracyReduced = 0,
    kBxLocationAccuracyHundredMeters = 1,
    kBxLocationAccuracyNearestTenMeters = 2,
    kBxLocationAccuracyBest = 3,
    kBxLocationAccuracyBestForNavigation = 4,
};

enum {
    kBxLocationStatusIdle = 0,
    kBxLocationStatusStarting = 1,
    kBxLocationStatusRunning = 2,
    kBxLocationStatusPaused = 3,
    kBxLocationStatusFailed = 4,
};

enum {
    kBxLocationEventLocationStatus = 1,
    kBxLocationEventHeadingStatus = 2,
    kBxLocationEventAuthorization = 3,
    kBxLocationEventFix = 4,
    kBxLocationEventHeading = 5,
    kBxLocationEventLocationError = 6,
    kBxLocationEventHeadingError = 7,
};

enum {
    kBxLocationErrorAccessDenied = 1,
    kBxLocationErrorAccessRestricted = 2,
    kBxLocationErrorUnsupported = 3,
    kBxLocationErrorConfiguration = 4,
    kBxLocationErrorRuntime = 5,
};

enum {
    kBxLocationFixLatitude = 0,
    kBxLocationFixLongitude = 1,
    kBxLocationFixAltitude = 2,
    kBxLocationFixHorizontalAccuracy = 3,
    kBxLocationFixVerticalAccuracy = 4,
    kBxLocationFixSpeed = 5,
    kBxLocationFixCourse = 6,
};

enum {
    kBxLocationHeadingTrue = 0,
    kBxLocationHeadingMagnetic = 1,
    kBxLocationHeadingAccuracy = 2,
};

extern "C" int32_t brixLocationGetAuthorization(void);
extern "C" bool brixLocationSupportsHeading(void);

extern "C" void* brixLocationSessionCreate(void);
extern "C" void brixLocationSessionRelease(void* session);
extern "C" void brixLocationSessionConfigure(
    void* session,
    int32_t accuracy,
    double distanceFilter,
    double headingFilter,
    bool allowsBackgroundUpdates,
    bool pausesAutomatically
);
extern "C" void brixLocationSessionStartLocation(void* session);
extern "C" void brixLocationSessionStopLocation(void* session);
extern "C" void brixLocationSessionStartHeading(void* session);
extern "C" void brixLocationSessionStopHeading(void* session);
extern "C" int32_t brixLocationSessionRequestAuthorization(void* session, bool always);
extern "C" int32_t brixLocationFinishAuthorizationRequest(int32_t descriptor);

extern "C" BRIX_WITHOUT_GC int32_t brixLocationSessionGetEventDescriptor(void* session);
extern "C" int32_t brixLocationSessionDrainEvents(int32_t descriptor);
extern "C" BRIX_WITHOUT_GC bool brixLocationSessionNextEvent(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixLocationSessionGetEventKind(void* session);
extern "C" BRIX_WITHOUT_GC int32_t brixLocationSessionGetEventCode(void* session);
extern "C" BRIX_WITHOUT_GC bool brixLocationSessionGetEventIsPrecise(void* session);
extern "C" BRIX_WITHOUT_GC const char* brixLocationSessionGetEventMessage(void* session);
extern "C" BRIX_WITHOUT_GC double brixLocationSessionGetEventValue(void* session, int32_t index);
extern "C" BRIX_WITHOUT_GC int64_t brixLocationSessionGetEventTime(void* session);

#endif
