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

enum {
    kBxPhotosReadPending = -1,
    kBxPhotosReadSucceeded = 0,
    kBxPhotosReadDenied = 1,
    kBxPhotosReadInvalid = 2,
    kBxPhotosReadFailed = 3,
    kBxPhotosReadCancelled = 4,
    kBxPhotosReadExpired = 5,
    kBxPhotosReadMissing = 6,
    kBxPhotosReadOffline = 7,
    kBxPhotosReadUnavailable = 8,
};

enum {
    kBxPhotosAssetHasCreated = 1 << 0,
    kBxPhotosAssetHasModified = 1 << 1,
    kBxPhotosAssetHasLocation = 1 << 2,
    kBxPhotosAssetHasAltitude = 1 << 3,
    kBxPhotosAssetHasHeading = 1 << 4,
    kBxPhotosAssetHasLocationTime = 1 << 5,
    kBxPhotosAssetIsFavorite = 1 << 6,
    kBxPhotosAssetIsHidden = 1 << 7,
    kBxPhotosAssetIsLivePhoto = 1 << 8,
    kBxPhotosAssetIsEdited = 1 << 9,
};

enum {
    kBxPhotosChangeAdded = 0,
    kBxPhotosChangeChanged = 1,
    kBxPhotosChangeDeleted = 2,
};

struct BxPhotosAsset {
    const char* identifier;
    const char* burst;
    int64_t created;
    int64_t modified;
    int64_t locationTime;
    int64_t width;
    int64_t height;
    int64_t resourceCount;
    double duration;
    double latitude;
    double longitude;
    double altitude;
    double heading;
    int32_t kind;
    int32_t flags;
};

struct BxPhotosAssetResource {
    const char* filename;
    const char* contentType;
    int32_t kind;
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

extern "C" void* brixPhotosListingCreate(bool includesResources, int32_t kind, bool hasSince, int64_t since);
extern "C" void* brixPhotosListingCreateNamed(bool includesResources);
extern "C" void brixPhotosListingAddName(void* listing, const char* identifier);
extern "C" void brixPhotosListingRelease(void* listing);
extern "C" int32_t brixPhotosListingStartPage(void* listing);
extern "C" int32_t brixPhotosListingFinishPage(void* listing, int32_t descriptor);
extern "C" BRIX_WITHOUT_GC bool brixPhotosListingHasMore(void* listing);
extern "C" BRIX_WITHOUT_GC int64_t brixPhotosListingGetCount(void* listing);
extern "C" BRIX_WITHOUT_GC const struct BxPhotosAsset* brixPhotosListingGetAsset(void* listing, int64_t index);
extern "C" BRIX_WITHOUT_GC const struct BxPhotosAssetResource* brixPhotosListingGetResource(void* listing, int64_t asset, int64_t index);
extern "C" BRIX_WITHOUT_GC const char* brixPhotosListingGetMessage(void* listing);

extern "C" void* brixPhotosExportCreate(
    const char* identifier,
    int32_t kind,
    const char* filename,
    int32_t position,
    const char* path,
    bool allowsDownload
);
extern "C" void brixPhotosExportRelease(void* work);
extern "C" int32_t brixPhotosExportStart(void* work);
extern "C" int32_t brixPhotosExportContinue(void* work, int32_t descriptor);
extern "C" BRIX_WITHOUT_GC double brixPhotosExportGetDownloaded(void* work);
extern "C" BRIX_WITHOUT_GC int64_t brixPhotosExportGetWritten(void* work);
extern "C" BRIX_WITHOUT_GC const char* brixPhotosExportGetMessage(void* work);

extern "C" void* brixPhotosHistoryCreate(const char* token);
extern "C" void brixPhotosHistoryRelease(void* history);
extern "C" int32_t brixPhotosHistoryStart(void* history);
extern "C" int32_t brixPhotosHistoryFinish(void* history, int32_t descriptor);
extern "C" BRIX_WITHOUT_GC const char* brixPhotosHistoryGetToken(void* history);
extern "C" BRIX_WITHOUT_GC int64_t brixPhotosHistoryGetCount(void* history, int32_t change);
extern "C" BRIX_WITHOUT_GC const char* brixPhotosHistoryGetIdentifier(void* history, int32_t change, int64_t index);
extern "C" BRIX_WITHOUT_GC const char* brixPhotosHistoryGetMessage(void* history);

#endif
