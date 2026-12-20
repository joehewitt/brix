#include "include/BxPhotos.h"

#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>
#import <Photos/Photos.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

#include <memory>
#include <mutex>
#include <string>
#include <vector>

struct BxPhotosResource {
    int32_t kind = kBxPhotosResourcePhoto;
    std::string path;
};

struct BxPhotosJob {
    bool moves = true;
    std::vector<BxPhotosResource> resources;
    bool hasLocation = false;
    double latitude = 0;
    double longitude = 0;
    bool hasAltitude = false;
    double altitude = 0;
    bool hasHeading = false;
    double heading = 0;
    bool hasLocationTime = false;
    int64_t locationSeconds = 0;
    bool hasCreation = false;
    int64_t creationSeconds = 0;
    std::string album;

    std::mutex lock;
    bool finished = false;
    int32_t result = kBxPhotosSaveFailed;
    std::string identifier;
    std::string message;
};

struct BxPhotosSave {
    std::shared_ptr<BxPhotosJob> job;
    int32_t result = kBxPhotosSaveFailed;
    std::string identifier;
    std::string message;
};

static BxPhotosSave*
getSave(void* pointer) {
    return static_cast<BxPhotosSave*>(pointer);
}

static int32_t
accessOf(PHAuthorizationStatus status) {
    switch (status) {
        case PHAuthorizationStatusAuthorized:
            return kBxPhotosAccessAuthorized;
        case PHAuthorizationStatusDenied:
            return kBxPhotosAccessDenied;
        case PHAuthorizationStatusRestricted:
            return kBxPhotosAccessRestricted;
        case PHAuthorizationStatusLimited:
            return kBxPhotosAccessLimited;
        default:
            return kBxPhotosAccessNotDetermined;
    }
}

static PHAccessLevel
levelOf(int32_t level) {
    return level == kBxPhotosLevelReadWrite ? PHAccessLevelReadWrite : PHAccessLevelAddOnly;
}

static bool
lacksUsageDescription(int32_t level) {
    NSBundle* bundle = NSBundle.mainBundle;
    if (![bundle.bundlePath.pathExtension isEqualToString:@"app"]) {
        return false;
    }
    NSString* key = level == kBxPhotosLevelReadWrite ? @"NSPhotoLibraryUsageDescription" : @"NSPhotoLibraryAddUsageDescription";
    return [bundle objectForInfoDictionaryKey:key] == nil;
}

static bool
openPipe(int ends[2]) {
    if (pipe(ends) != 0) {
        return false;
    }
    for (int index = 0; index < 2; ++index) {
        fcntl(ends[index], F_SETFD, FD_CLOEXEC);
        fcntl(ends[index], F_SETFL, fcntl(ends[index], F_GETFL) | O_NONBLOCK);
    }
    fcntl(ends[1], F_SETNOSIGPIPE, 1);
    return true;
}

static void
signalEnd(int end, uint8_t value) {
    ssize_t written = write(end, &value, 1);
    (void)written;
    close(end);
}

static void
finishJob(const std::shared_ptr<BxPhotosJob>& job, int32_t result, NSString* identifier, NSString* message) {
    std::lock_guard<std::mutex> guard(job->lock);
    job->finished = true;
    job->result = result;
    job->identifier = identifier ? std::string(identifier.UTF8String ?: "") : std::string();
    job->message = message ? std::string(message.UTF8String ?: "") : std::string();
}

static int32_t
failureOf(NSError* error) {
    if ([error.domain isEqualToString:PHPhotosErrorDomain] &&
            (error.code == PHPhotosErrorAccessUserDenied || error.code == PHPhotosErrorAccessRestricted)) {
        return kBxPhotosSaveDenied;
    }
    return kBxPhotosSaveFailed;
}

static CLLocation*
locationOf(const BxPhotosJob& job) {
    CLLocationCoordinate2D coordinate = CLLocationCoordinate2DMake(job.latitude, job.longitude);
    NSDate* time = job.hasLocationTime ? [NSDate dateWithTimeIntervalSince1970:static_cast<double>(job.locationSeconds)] : [NSDate date];
    return [[CLLocation alloc] initWithCoordinate:coordinate
                                         altitude:job.hasAltitude ? job.altitude : 0
                               horizontalAccuracy:0
                                 verticalAccuracy:job.hasAltitude ? 0 : -1
                                           course:job.hasHeading ? job.heading : -1
                                            speed:-1
                                        timestamp:time];
}

static void
addResources(PHAssetCreationRequest* request, const BxPhotosJob& job) {
    for (const BxPhotosResource& resource : job.resources) {
        NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:resource.path.c_str()]];
        if (resource.kind == kBxPhotosResourcePhotoProxy) {
            if (@available(macOS 14.0, iOS 17.0, *)) {
                NSData* data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
                if (data) {
                    [request addResourceWithType:PHAssetResourceTypePhotoProxy data:data options:nil];
                }
            }
            continue;
        }
        PHAssetResourceCreationOptions* options = [PHAssetResourceCreationOptions new];
        options.shouldMoveFile = job.moves;
        [request addResourceWithType:static_cast<PHAssetResourceType>(resource.kind) fileURL:url options:options];
    }
}

static void
addToAlbum(PHObjectPlaceholder* placeholder, const std::string& album) {
    if (!placeholder || album.empty()) {
        return;
    }
    NSString* title = [NSString stringWithUTF8String:album.c_str()];
    PHFetchOptions* options = [PHFetchOptions new];
    options.predicate = [NSPredicate predicateWithFormat:@"title = %@", title];
    PHFetchResult<PHAssetCollection*>* found = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeAlbum
                                                                                         subtype:PHAssetCollectionSubtypeAlbumRegular
                                                                                         options:options];
    PHAssetCollection* existing = found.firstObject;
    PHAssetCollectionChangeRequest* request = existing ? [PHAssetCollectionChangeRequest changeRequestForAssetCollection:existing]
                                                       : [PHAssetCollectionChangeRequest creationRequestForAssetCollectionWithTitle:title];
    [request addAssets:@[placeholder]];
}

static void
removeMovedProxies(const BxPhotosJob& job) {
    if (!job.moves) {
        return;
    }
    for (const BxPhotosResource& resource : job.resources) {
        if (resource.kind == kBxPhotosResourcePhotoProxy) {
            unlink(resource.path.c_str());
        }
    }
}

static NSString*
problemOf(const BxPhotosJob& job) {
    if (job.resources.empty()) {
        return @"A photo library asset needs at least one resource";
    }
    NSFileManager* files = NSFileManager.defaultManager;
    for (const BxPhotosResource& resource : job.resources) {
        NSString* path = [NSString stringWithUTF8String:resource.path.c_str()];
        if (!path || ![files fileExistsAtPath:path]) {
            return [NSString stringWithFormat:@"No file to save at %@", path ?: @""];
        }
    }
    return nil;
}

extern "C" int32_t
brixPhotosGetAccess(int32_t level) {
    if (@available(macOS 11.0, iOS 14.0, *)) {
        return accessOf([PHPhotoLibrary authorizationStatusForAccessLevel:levelOf(level)]);
    }
    return kBxPhotosAccessRestricted;
}

extern "C" int32_t
brixPhotosRequestAccess(int32_t level) {
    int ends[2];
    if (!openPipe(ends)) {
        return -1;
    }
    int writeEnd = ends[1];
    if (lacksUsageDescription(level)) {
        signalEnd(writeEnd, static_cast<uint8_t>(kBxPhotosAccessRestricted));
        return ends[0];
    }
    if (@available(macOS 11.0, iOS 14.0, *)) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:levelOf(level)
                                                   handler:^(PHAuthorizationStatus status) {
                                                       signalEnd(writeEnd, static_cast<uint8_t>(accessOf(status)));
                                                   }];
    } else {
        signalEnd(writeEnd, static_cast<uint8_t>(kBxPhotosAccessRestricted));
    }
    return ends[0];
}

extern "C" int32_t
brixPhotosFinishAccessRequest(int32_t descriptor) {
    uint8_t value = 0;
    while (true) {
        ssize_t count = read(descriptor, &value, 1);
        if (count == 1) {
            return value;
        }
        if (count < 0 && errno == EINTR) {
            continue;
        }
        return kBxPhotosAccessNotDetermined;
    }
}

extern "C" void*
brixPhotosSaveCreate(bool moves) {
    BxPhotosSave* save = new BxPhotosSave();
    save->job = std::make_shared<BxPhotosJob>();
    save->job->moves = moves;
    return save;
}

extern "C" void
brixPhotosSaveRelease(void* pointer) {
    delete getSave(pointer);
}

extern "C" void
brixPhotosSaveAddResource(void* pointer, int32_t kind, const char* path) {
    BxPhotosSave* save = getSave(pointer);
    if (!save || !path) {
        return;
    }
    BxPhotosResource resource;
    resource.kind = kind;
    resource.path = path;
    save->job->resources.push_back(resource);
}

extern "C" void
brixPhotosSaveSetLocation(
    void* pointer,
    double latitude,
    double longitude,
    bool hasAltitude,
    double altitude,
    bool hasHeading,
    double heading,
    bool hasTime,
    int64_t seconds
) {
    BxPhotosSave* save = getSave(pointer);
    if (!save) {
        return;
    }
    BxPhotosJob& job = *save->job;
    job.hasLocation = true;
    job.latitude = latitude;
    job.longitude = longitude;
    job.hasAltitude = hasAltitude;
    job.altitude = altitude;
    job.hasHeading = hasHeading;
    job.heading = heading;
    job.hasLocationTime = hasTime;
    job.locationSeconds = seconds;
}

extern "C" void
brixPhotosSaveSetCreationTime(void* pointer, int64_t seconds) {
    BxPhotosSave* save = getSave(pointer);
    if (!save) {
        return;
    }
    save->job->hasCreation = true;
    save->job->creationSeconds = seconds;
}

extern "C" void
brixPhotosSaveSetAlbum(void* pointer, const char* album) {
    BxPhotosSave* save = getSave(pointer);
    if (save) {
        save->job->album = album ? album : "";
    }
}

extern "C" int32_t
brixPhotosSaveStart(void* pointer) {
    BxPhotosSave* save = getSave(pointer);
    int ends[2];
    if (!save || !openPipe(ends)) {
        return -1;
    }
    int writeEnd = ends[1];
    std::shared_ptr<BxPhotosJob> job = save->job;
    NSString* problem = problemOf(*job);
    if (problem) {
        finishJob(job, kBxPhotosSaveInvalid, nil, problem);
        signalEnd(writeEnd, 1);
        return ends[0];
    }
    int32_t level = job->album.empty() ? kBxPhotosLevelAddOnly : kBxPhotosLevelReadWrite;
    if (lacksUsageDescription(level)) {
        finishJob(job, kBxPhotosSaveDenied, nil, @"The app has no photo library usage description");
        signalEnd(writeEnd, 1);
        return ends[0];
    }
    __block NSString* created = nil;
    [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
        PHAssetCreationRequest* request = [PHAssetCreationRequest creationRequestForAsset];
        addResources(request, *job);
        if (job->hasLocation) {
            request.location = locationOf(*job);
        }
        if (job->hasCreation) {
            request.creationDate = [NSDate dateWithTimeIntervalSince1970:static_cast<double>(job->creationSeconds)];
        }
        PHObjectPlaceholder* placeholder = request.placeholderForCreatedAsset;
        created = placeholder.localIdentifier;
        addToAlbum(placeholder, job->album);
    }
        completionHandler:^(BOOL success, NSError* error) {
            if (success) {
                removeMovedProxies(*job);
                finishJob(job, kBxPhotosSaveSucceeded, created, nil);
            } else {
                finishJob(job, failureOf(error), nil, error.localizedDescription ?: @"The photo library could not save the asset");
            }
            signalEnd(writeEnd, 1);
        }];
    return ends[0];
}

extern "C" int32_t
brixPhotosSaveFinish(void* pointer, int32_t descriptor) {
    BxPhotosSave* save = getSave(pointer);
    if (!save) {
        return kBxPhotosSaveFailed;
    }
    uint8_t value = 0;
    while (true) {
        ssize_t count = read(descriptor, &value, 1);
        if (count < 0 && errno == EINTR) {
            continue;
        }
        break;
    }
    std::lock_guard<std::mutex> guard(save->job->lock);
    if (!save->job->finished) {
        return kBxPhotosSavePending;
    }
    save->result = save->job->result;
    save->identifier = save->job->identifier;
    save->message = save->job->message;
    return save->result;
}

extern "C" const char*
brixPhotosSaveGetIdentifier(void* pointer) {
    BxPhotosSave* save = getSave(pointer);
    return save ? save->identifier.c_str() : "";
}

extern "C" const char*
brixPhotosSaveGetMessage(void* pointer) {
    BxPhotosSave* save = getSave(pointer);
    return save ? save->message.c_str() : "";
}
