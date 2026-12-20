#ifndef BX_PHOTOS_H
#define BX_PHOTOS_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxPhotosAccessNotDetermined = 0,
    kBxPhotosAccessAuthorized = 1,
    kBxPhotosAccessDenied = 2,
    kBxPhotosAccessRestricted = 3,
    kBxPhotosAccessLimited = 4,
};

enum {
    kBxPhotosLevelAddOnly = 1,
    kBxPhotosLevelReadWrite = 2,
};

enum {
    kBxPhotosResourcePhoto = 1,
    kBxPhotosResourceVideo = 2,
    kBxPhotosResourceAlternatePhoto = 4,
    kBxPhotosResourcePairedVideo = 9,
    kBxPhotosResourcePhotoProxy = 19,
};

enum {
    kBxPhotosSavePending = -1,
    kBxPhotosSaveSucceeded = 0,
    kBxPhotosSaveDenied = 1,
    kBxPhotosSaveInvalid = 2,
    kBxPhotosSaveFailed = 3,
};

extern "C" BRIX_WITHOUT_GC int32_t brixPhotosGetAccess(int32_t level);
extern "C" int32_t brixPhotosRequestAccess(int32_t level);
extern "C" int32_t brixPhotosFinishAccessRequest(int32_t descriptor);

extern "C" void* brixPhotosSaveCreate(bool moves);
extern "C" void brixPhotosSaveRelease(void* save);
extern "C" void brixPhotosSaveAddResource(void* save, int32_t kind, const char* path);
extern "C" void brixPhotosSaveSetLocation(
    void* save,
    double latitude,
    double longitude,
    bool hasAltitude,
    double altitude,
    bool hasHeading,
    double heading,
    bool hasTime,
    int64_t seconds
);
extern "C" void brixPhotosSaveSetCreationTime(void* save, int64_t seconds);
extern "C" void brixPhotosSaveSetAlbum(void* save, const char* album);
extern "C" int32_t brixPhotosSaveStart(void* save);
extern "C" int32_t brixPhotosSaveFinish(void* save, int32_t descriptor);
extern "C" BRIX_WITHOUT_GC const char* brixPhotosSaveGetIdentifier(void* save);
extern "C" BRIX_WITHOUT_GC const char* brixPhotosSaveGetMessage(void* save);

#endif
