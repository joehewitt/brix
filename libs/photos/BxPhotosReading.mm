#include "BxPhotosInternal.h"

#import <CoreLocation/CoreLocation.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <string.h>
#include <unistd.h>

#include <atomic>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

static const int64_t pageLimit = 200;

struct BxPhotosOutcome {
    int32_t result = kBxPhotosReadSucceeded;
    std::string message;

    BxPhotosOutcome() {
    }

    BxPhotosOutcome(int32_t code, const std::string& text) : result(code), message(text) {
    }
};

struct BxPhotosReading {
    std::mutex lock;
    std::atomic<bool> cancelled{false};
    int writeEnd = -1;
    bool signalled = false;
    BxPhotosOutcome outcome;

    BxPhotosReading() {
        outcome.result = kBxPhotosReadPending;
    }

    ~BxPhotosReading() {
        if (writeEnd >= 0) {
            close(writeEnd);
        }
    }

    int32_t begin() {
        std::lock_guard<std::mutex> guard(lock);
        int ends[2];
        if (writeEnd >= 0 || !bxOpenEventPipe(ends)) {
            return -1;
        }
        writeEnd = ends[1];
        signalled = false;
        outcome = BxPhotosOutcome(kBxPhotosReadPending, "");
        return ends[0];
    }

    void signal() {
        if (writeEnd < 0 || signalled) {
            return;
        }
        uint8_t value = 1;
        ssize_t written = write(writeEnd, &value, 1);
        (void)written;
        signalled = true;
    }

    void notify() {
        std::lock_guard<std::mutex> guard(lock);
        signal();
    }

    void finish(const BxPhotosOutcome& ending) {
        std::lock_guard<std::mutex> guard(lock);
        if (outcome.result != kBxPhotosReadPending) {
            return;
        }
        outcome = ending;
        signal();
        close(writeEnd);
        writeEnd = -1;
    }

    int32_t drain(int descriptor) {
        std::lock_guard<std::mutex> guard(lock);
        bxDrainEventCount(descriptor);
        signalled = false;
        return outcome.result;
    }
};

struct BxPhotosListedAsset {
    std::string identifier;
    std::string burst;
    BxPhotosAsset record;
    std::vector<std::pair<std::string, std::string>> names;
    std::vector<BxPhotosAssetResource> resources;
};

struct BxPhotosListing : BxPhotosReading {
    bool includesResources = true;
    bool isNamed = false;
    std::vector<std::string> identifiers;
    int32_t kind = 0;
    bool hasSince = false;
    int64_t since = 0;

    PHFetchResult<PHAsset*>* found = nil;
    int64_t position = 0;
    bool hasMore = true;
    std::vector<std::unique_ptr<BxPhotosListedAsset>> page;
};

struct BxPhotosExport : BxPhotosReading {
    std::string identifier;
    int32_t kind = 0;
    std::string filename;
    int32_t position = 0;
    std::string path;
    bool allowsDownload = true;

    int file = -1;
    PHAssetResourceDataRequestID request = PHInvalidAssetResourceDataRequestID;
    std::atomic<double> downloaded{0};
    std::atomic<int64_t> written{0};

    ~BxPhotosExport() {
        if (file >= 0) {
            close(file);
        }
    }
};

struct BxPhotosHistory : BxPhotosReading {
    bool hasToken = false;
    std::string token;
    std::vector<std::string> changes[3];
};

template <typename Reading>
static std::shared_ptr<Reading>
readingOf(void* pointer) {
    return pointer ? *static_cast<std::shared_ptr<Reading>*>(pointer) : std::shared_ptr<Reading>();
}

template <typename Reading>
static void
releaseReading(void* pointer) {
    if (!pointer) {
        return;
    }
    std::shared_ptr<Reading>* reading = static_cast<std::shared_ptr<Reading>*>(pointer);
    (*reading)->cancelled = true;
    delete reading;
}

static std::string
textOf(NSString* text) {
    const char* bytes = text.UTF8String;
    return bytes ? std::string(bytes) : std::string();
}

static NSString*
stringOf(const std::string& text) {
    return [NSString stringWithUTF8String:text.c_str()] ?: @"";
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static std::string
filenameOf(PHAssetResource* resource) {
    return textOf(resource.originalFilename);
}

#pragma clang diagnostic pop

static int64_t
secondsOf(NSDate* date) {
    return static_cast<int64_t>(floor(date.timeIntervalSince1970));
}

static int32_t
resultOfCode(NSInteger code) {
    switch (code) {
        case PHPhotosErrorUserCancelled:
            return kBxPhotosReadCancelled;
        case PHPhotosErrorPersistentChangeTokenExpired:
        case PHPhotosErrorPersistentChangeDetailsUnavailable:
            return kBxPhotosReadExpired;
        case PHPhotosErrorLibraryVolumeOffline:
        case PHPhotosErrorRelinquishingLibraryBundleToWriter:
        case PHPhotosErrorSwitchingSystemPhotoLibrary:
            return kBxPhotosReadUnavailable;
        case PHPhotosErrorNetworkAccessRequired:
        case PHPhotosErrorNetworkError:
            return kBxPhotosReadOffline;
        case PHPhotosErrorIdentifierNotFound:
        case PHPhotosErrorMissingResource:
            return kBxPhotosReadMissing;
        case PHPhotosErrorAccessRestricted:
        case PHPhotosErrorAccessUserDenied:
            return kBxPhotosReadDenied;
        default:
            return kBxPhotosReadFailed;
    }
}

static int32_t
resultOf(NSError* error) {
    for (NSError* current = error; current; current = current.userInfo[NSUnderlyingErrorKey]) {
        if ([current.domain isEqualToString:NSURLErrorDomain]) {
            return kBxPhotosReadOffline;
        }
        if ([current.domain isEqualToString:PHPhotosErrorDomain]) {
            int32_t result = resultOfCode(current.code);
            if (result != kBxPhotosReadFailed) {
                return result;
            }
        }
    }
    return kBxPhotosReadFailed;
}

static BxPhotosOutcome
outcomeOf(NSError* error, NSString* fallback) {
    if (!error) {
        return BxPhotosOutcome(kBxPhotosReadFailed, textOf(fallback));
    }
    NSString* message = error.localizedDescription ?: fallback;
    return BxPhotosOutcome(resultOf(error), textOf([NSString stringWithFormat:@"%@ (%@ %ld)", message, error.domain, static_cast<long>(error.code)]));
}

static BxPhotosOutcome
checkLibrary() {
    if (bxPhotosLacksUsageDescription(kBxPhotosLevelReadWrite)) {
        return BxPhotosOutcome(kBxPhotosReadDenied, "The app has no photo library usage description");
    }
    int32_t access = brixPhotosGetAccess(kBxPhotosLevelReadWrite);
    if (access != kBxPhotosAccessAuthorized && access != kBxPhotosAccessLimited) {
        return BxPhotosOutcome(kBxPhotosReadDenied, "Access to read the photo library is not granted");
    }
    NSError* reason = PHPhotoLibrary.sharedPhotoLibrary.unavailabilityReason;
    if (reason) {
        return BxPhotosOutcome(kBxPhotosReadUnavailable, outcomeOf(reason, @"").message);
    }
    return BxPhotosOutcome();
}

template <typename Reading>
static void
startReading(std::shared_ptr<Reading> reading, void (*work)(const std::shared_ptr<Reading>&)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        @autoreleasepool {
            @try {
                BxPhotosOutcome outcome = checkLibrary();
                if (outcome.result == kBxPhotosReadSucceeded) {
                    work(reading);
                } else {
                    reading->finish(outcome);
                }
            } @catch (NSException* exception) {
                reading->finish(BxPhotosOutcome(kBxPhotosReadFailed, textOf(exception.reason ?: exception.name)));
            }
        }
    });
}

static PHFetchOptions*
everyAsset() {
    PHFetchOptions* options = [PHFetchOptions new];
    options.includeHiddenAssets = YES;
    options.includeAllBurstAssets = YES;
    options.includeAssetSourceTypes = PHAssetSourceTypeUserLibrary;
    options.wantsIncrementalChangeDetails = NO;
    return options;
}

static PHFetchResult<PHAsset*>*
findAssets(const BxPhotosListing& listing) {
    PHFetchOptions* options = everyAsset();
    NSMutableArray<NSPredicate*>* conditions = [NSMutableArray array];
    if (listing.kind != 0) {
        [conditions addObject:[NSPredicate predicateWithFormat:@"mediaType == %d", listing.kind]];
    }
    if (listing.hasSince) {
        NSDate* since = [NSDate dateWithTimeIntervalSince1970:static_cast<double>(listing.since)];
        [conditions addObject:[NSPredicate predicateWithFormat:@"creationDate >= %@", since]];
    }
    if (conditions.count > 0) {
        options.predicate = [NSCompoundPredicate andPredicateWithSubpredicates:conditions];
    }
    options.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:YES]];
    return [PHAsset fetchAssetsWithOptions:options];
}

static void
recordLocation(BxPhotosAsset& record, CLLocation* location) {
    if (!location || !CLLocationCoordinate2DIsValid(location.coordinate)) {
        return;
    }
    record.flags |= kBxPhotosAssetHasLocation;
    record.latitude = location.coordinate.latitude;
    record.longitude = location.coordinate.longitude;
    if (location.verticalAccuracy >= 0) {
        record.flags |= kBxPhotosAssetHasAltitude;
        record.altitude = location.altitude;
    }
    if (location.course >= 0) {
        record.flags |= kBxPhotosAssetHasHeading;
        record.heading = location.course;
    }
    if (location.timestamp) {
        record.flags |= kBxPhotosAssetHasLocationTime;
        record.locationTime = secondsOf(location.timestamp);
    }
}

static void
recordResources(BxPhotosListedAsset& listed, PHAsset* asset) {
    NSArray<PHAssetResource*>* resources = [PHAssetResource assetResourcesForAsset:asset];
    listed.names.reserve(resources.count);
    for (PHAssetResource* resource in resources) {
        listed.names.emplace_back(filenameOf(resource), textOf(resource.uniformTypeIdentifier));
        BxPhotosAssetResource record = {};
        record.filename = listed.names.back().first.c_str();
        record.contentType = listed.names.back().second.c_str();
        record.kind = static_cast<int32_t>(resource.type);
        listed.resources.push_back(record);
    }
    listed.record.resourceCount = static_cast<int64_t>(listed.resources.size());
}

static void
listAsset(BxPhotosListing& listing, PHAsset* asset) {
    std::unique_ptr<BxPhotosListedAsset> listed(new BxPhotosListedAsset());
    listed->identifier = textOf(asset.localIdentifier);
    listed->burst = textOf(asset.burstIdentifier);
    BxPhotosAsset& record = listed->record;
    record = BxPhotosAsset();
    record.identifier = listed->identifier.c_str();
    record.burst = listed->burst.empty() ? nullptr : listed->burst.c_str();
    record.kind = static_cast<int32_t>(asset.mediaType);
    record.width = static_cast<int64_t>(asset.pixelWidth);
    record.height = static_cast<int64_t>(asset.pixelHeight);
    record.duration = asset.duration;
    if (asset.creationDate) {
        record.flags |= kBxPhotosAssetHasCreated;
        record.created = secondsOf(asset.creationDate);
    }
    if (asset.modificationDate) {
        record.flags |= kBxPhotosAssetHasModified;
        record.modified = secondsOf(asset.modificationDate);
    }
    record.flags |= asset.favorite ? kBxPhotosAssetIsFavorite : 0;
    record.flags |= asset.hidden ? kBxPhotosAssetIsHidden : 0;
    record.flags |= asset.mediaSubtypes & PHAssetMediaSubtypePhotoLive ? kBxPhotosAssetIsLivePhoto : 0;
    record.flags |= asset.hasAdjustments ? kBxPhotosAssetIsEdited : 0;
    recordLocation(record, asset.location);
    if (listing.includesResources) {
        recordResources(*listed, asset);
    }
    listing.page.push_back(std::move(listed));
}

static void
listNamed(BxPhotosListing& listing, NSRange range) {
    NSMutableArray<NSString*>* identifiers = [NSMutableArray arrayWithCapacity:range.length];
    for (NSUInteger index = range.location; index < NSMaxRange(range); ++index) {
        [identifiers addObject:stringOf(listing.identifiers[index])];
    }
    PHFetchResult<PHAsset*>* found = [PHAsset fetchAssetsWithLocalIdentifiers:identifiers options:everyAsset()];
    NSMutableDictionary<NSString*, PHAsset*>* assets = [NSMutableDictionary dictionaryWithCapacity:found.count];
    for (PHAsset* asset in found) {
        assets[asset.localIdentifier] = asset;
    }
    for (NSString* identifier in identifiers) {
        @autoreleasepool {
            PHAsset* asset = assets[identifier];
            if (asset && !listing.cancelled) {
                listAsset(listing, asset);
            }
        }
    }
}

static void
listFound(BxPhotosListing& listing, NSRange range) {
    BxPhotosListing* target = &listing;
    [listing.found enumerateObjectsAtIndexes:[NSIndexSet indexSetWithIndexesInRange:range]
                                     options:0
                                  usingBlock:^(PHAsset* asset, NSUInteger, BOOL* stop) {
                                      @autoreleasepool {
                                          if (target->cancelled) {
                                              *stop = YES;
                                          } else {
                                              listAsset(*target, asset);
                                          }
                                      }
                                  }];
}

static void
listPage(const std::shared_ptr<BxPhotosListing>& listing) {
    if (!listing->isNamed && !listing->found) {
        listing->found = findAssets(*listing);
    }
    int64_t total = listing->isNamed ? static_cast<int64_t>(listing->identifiers.size()) : static_cast<int64_t>(listing->found.count);
    int64_t count = MIN(pageLimit, total - listing->position);
    NSRange range = NSMakeRange(static_cast<NSUInteger>(listing->position), static_cast<NSUInteger>(count));
    if (listing->isNamed) {
        listNamed(*listing, range);
    } else {
        listFound(*listing, range);
    }
    BxPhotosOutcome outcome = checkLibrary();
    listing->position += count;
    listing->hasMore = listing->position < total;
    listing->finish(outcome);
}

static PHAssetResource*
findResource(const BxPhotosExport& work, BxPhotosOutcome& outcome) {
    PHAsset* asset = [PHAsset fetchAssetsWithLocalIdentifiers:@[stringOf(work.identifier)] options:everyAsset()].firstObject;
    if (!asset) {
        outcome = BxPhotosOutcome(kBxPhotosReadMissing, "The photo library has no asset " + work.identifier);
        return nil;
    }
    PHAssetResource* match = nil;
    int32_t position = 0;
    for (PHAssetResource* resource in [PHAssetResource assetResourcesForAsset:asset]) {
        if (resource.type == work.kind && filenameOf(resource) == work.filename) {
            if (position == work.position) {
                return resource;
            }
            match = match ?: resource;
        }
        ++position;
    }
    if (!match) {
        outcome = BxPhotosOutcome(kBxPhotosReadMissing, "The photo library asset " + work.identifier + " no longer has the resource " + work.filename);
    }
    return match;
}

static bool
writeAll(int file, const uint8_t* bytes, size_t length) {
    while (length > 0) {
        ssize_t count = write(file, bytes, length);
        if (count < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        bytes += count;
        length -= static_cast<size_t>(count);
    }
    return true;
}

static BxPhotosOutcome
fileOutcome(const BxPhotosExport& work, int code) {
    return BxPhotosOutcome(kBxPhotosReadFailed, "Unable to write " + work.path + ": " + strerror(code));
}

static void
stopRequest(BxPhotosExport& work) {
    PHAssetResourceDataRequestID request = PHInvalidAssetResourceDataRequestID;
    {
        std::lock_guard<std::mutex> guard(work.lock);
        work.cancelled = true;
        std::swap(request, work.request);
    }
    if (request != PHInvalidAssetResourceDataRequestID) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            [PHAssetResourceManager.defaultManager cancelDataRequest:request];
        });
    }
}

static void
receiveData(BxPhotosExport& work, NSData* data) {
    if (work.cancelled) {
        return;
    }
    __block int problem = 0;
    int file = work.file;
    [data enumerateByteRangesUsingBlock:^(const void* bytes, NSRange range, BOOL* stop) {
        if (!writeAll(file, static_cast<const uint8_t*>(bytes), range.length)) {
            problem = errno;
            *stop = YES;
        }
    }];
    if (problem != 0) {
        work.finish(fileOutcome(work, problem));
        stopRequest(work);
        return;
    }
    work.written += static_cast<int64_t>(data.length);
    work.notify();
}

static void
completeExport(BxPhotosExport& work, NSError* error) {
    if (error) {
        work.finish(outcomeOf(error, @"The photo library could not read the resource"));
    } else if (work.cancelled) {
        work.finish(BxPhotosOutcome(kBxPhotosReadCancelled, "Reading the resource was cancelled"));
    } else if (work.written == 0) {
        work.finish(BxPhotosOutcome(kBxPhotosReadFailed, "The photo library gave no data for " + work.filename));
    } else if (fsync(work.file) != 0) {
        work.finish(fileOutcome(work, errno));
    } else {
        work.downloaded = 1;
        work.finish(BxPhotosOutcome());
    }
}

static void
exportResource(const std::shared_ptr<BxPhotosExport>& started) {
    std::shared_ptr<BxPhotosExport> work = started;
    BxPhotosOutcome outcome;
    PHAssetResource* resource = findResource(*work, outcome);
    if (!resource) {
        work->finish(outcome);
        return;
    }
    work->file = open(work->path.c_str(), O_WRONLY | O_TRUNC | O_CLOEXEC);
    if (work->file < 0) {
        work->finish(fileOutcome(*work, errno));
        return;
    }
    PHAssetResourceRequestOptions* options = [PHAssetResourceRequestOptions new];
    options.networkAccessAllowed = work->allowsDownload;
    options.progressHandler = ^(double progress) {
        work->downloaded = progress;
        work->notify();
    };
    PHAssetResourceDataRequestID request = [PHAssetResourceManager.defaultManager requestDataForAssetResource:resource
        options:options
        dataReceivedHandler:^(NSData* data) {
            receiveData(*work, data);
        }
        completionHandler:^(NSError* error) {
            completeExport(*work, error);
        }];
    {
        std::lock_guard<std::mutex> guard(work->lock);
        work->request = request;
    }
    if (work->cancelled) {
        stopRequest(*work);
    }
}

struct BxPhotosFate {
    bool wasKnown;
    bool isDeleted;
};

static void
recordFate(std::map<std::string, BxPhotosFate>& fates, NSSet<NSString*>* identifiers, int32_t change) {
    for (NSString* identifier in identifiers) {
        BxPhotosFate first = {change != kBxPhotosChangeAdded, false};
        BxPhotosFate& fate = fates.insert(std::make_pair(textOf(identifier), first)).first->second;
        fate.isDeleted = change == kBxPhotosChangeDeleted;
    }
}

static PHPersistentChangeToken*
decodeToken(const std::string& text) {
    NSData* data = [[NSData alloc] initWithBase64EncodedString:stringOf(text) options:0];
    return data ? [NSKeyedUnarchiver unarchivedObjectOfClass:PHPersistentChangeToken.class fromData:data error:nil] : nil;
}

static NSError*
collectChanges(
    const BxPhotosHistory& history,
    PHPersistentChangeFetchResult* found,
    std::map<std::string, BxPhotosFate>& fates,
    PHPersistentChangeToken* __strong& latest
) {
    const BxPhotosHistory* source = &history;
    std::map<std::string, BxPhotosFate>* target = &fates;
    __block NSError* problem = nil;
    __block PHPersistentChangeToken* last = latest;
    [found enumerateChangesWithBlock:^(PHPersistentChange* change, BOOL* stop) {
        @autoreleasepool {
            NSError* error = nil;
            PHPersistentObjectChangeDetails* details = [change changeDetailsForObjectType:PHObjectTypeAsset error:&error];
            if (!details && error) {
                problem = error;
            } else {
                recordFate(*target, details.insertedLocalIdentifiers, kBxPhotosChangeAdded);
                recordFate(*target, details.updatedLocalIdentifiers, kBxPhotosChangeChanged);
                recordFate(*target, details.deletedLocalIdentifiers, kBxPhotosChangeDeleted);
                last = change.changeToken;
            }
            *stop = problem || source->cancelled;
        }
    }];
    latest = last;
    return problem;
}

static void
readHistory(const std::shared_ptr<BxPhotosHistory>& history) {
    PHPhotoLibrary* library = PHPhotoLibrary.sharedPhotoLibrary;
    PHPersistentChangeToken* latest = library.currentChangeToken;
    std::map<std::string, BxPhotosFate> fates;
    if (history->hasToken) {
        PHPersistentChangeToken* token = decodeToken(history->token);
        if (!token) {
            history->finish(BxPhotosOutcome(kBxPhotosReadExpired, "The saved photo library change token cannot be read"));
            return;
        }
        NSError* error = nil;
        PHPersistentChangeFetchResult* found = [library fetchPersistentChangesSinceToken:token error:&error];
        if (found) {
            error = collectChanges(*history, found, fates, latest);
        }
        if (!found || error) {
            history->finish(outcomeOf(error, @"The photo library could not read its change history"));
            return;
        }
    }
    NSError* error = nil;
    NSData* data = latest ? [NSKeyedArchiver archivedDataWithRootObject:latest requiringSecureCoding:YES error:&error] : nil;
    if (!data) {
        history->finish(outcomeOf(error, @"The photo library gave no change token"));
        return;
    }
    history->token = textOf([data base64EncodedStringWithOptions:0]);
    for (const std::pair<const std::string, BxPhotosFate>& entry : fates) {
        int32_t known = entry.second.wasKnown ? kBxPhotosChangeChanged : kBxPhotosChangeAdded;
        history->changes[entry.second.isDeleted ? kBxPhotosChangeDeleted : known].push_back(entry.first);
    }
    history->finish(checkLibrary());
}

extern "C" void*
brixPhotosListingCreate(bool includesResources, int32_t kind, bool hasSince, int64_t since) {
    std::shared_ptr<BxPhotosListing> listing = std::make_shared<BxPhotosListing>();
    listing->includesResources = includesResources;
    listing->kind = kind;
    listing->hasSince = hasSince;
    listing->since = since;
    return new std::shared_ptr<BxPhotosListing>(listing);
}

extern "C" void*
brixPhotosListingCreateNamed(bool includesResources) {
    std::shared_ptr<BxPhotosListing> listing = std::make_shared<BxPhotosListing>();
    listing->includesResources = includesResources;
    listing->isNamed = true;
    return new std::shared_ptr<BxPhotosListing>(listing);
}

extern "C" void
brixPhotosListingAddName(void* pointer, const char* identifier) {
    std::shared_ptr<BxPhotosListing> listing = readingOf<BxPhotosListing>(pointer);
    if (listing && identifier) {
        listing->identifiers.push_back(identifier);
    }
}

extern "C" void
brixPhotosListingRelease(void* pointer) {
    releaseReading<BxPhotosListing>(pointer);
}

extern "C" int32_t
brixPhotosListingStartPage(void* pointer) {
    std::shared_ptr<BxPhotosListing> listing = readingOf<BxPhotosListing>(pointer);
    int32_t descriptor = listing ? listing->begin() : -1;
    if (descriptor >= 0) {
        listing->page.clear();
        startReading(listing, listPage);
    }
    return descriptor;
}

extern "C" int32_t
brixPhotosListingFinishPage(void* pointer, int32_t descriptor) {
    std::shared_ptr<BxPhotosListing> listing = readingOf<BxPhotosListing>(pointer);
    return listing ? listing->drain(descriptor) : static_cast<int32_t>(kBxPhotosReadFailed);
}

extern "C" bool
brixPhotosListingHasMore(void* pointer) {
    return (*static_cast<std::shared_ptr<BxPhotosListing>*>(pointer))->hasMore;
}

extern "C" int64_t
brixPhotosListingGetCount(void* pointer) {
    return static_cast<int64_t>((*static_cast<std::shared_ptr<BxPhotosListing>*>(pointer))->page.size());
}

extern "C" const struct BxPhotosAsset*
brixPhotosListingGetAsset(void* pointer, int64_t index) {
    return &(*static_cast<std::shared_ptr<BxPhotosListing>*>(pointer))->page[static_cast<size_t>(index)]->record;
}

extern "C" const struct BxPhotosAssetResource*
brixPhotosListingGetResource(void* pointer, int64_t asset, int64_t index) {
    const std::shared_ptr<BxPhotosListing>& listing = *static_cast<std::shared_ptr<BxPhotosListing>*>(pointer);
    return &listing->page[static_cast<size_t>(asset)]->resources[static_cast<size_t>(index)];
}

extern "C" const char*
brixPhotosListingGetMessage(void* pointer) {
    return (*static_cast<std::shared_ptr<BxPhotosListing>*>(pointer))->outcome.message.c_str();
}

extern "C" void*
brixPhotosExportCreate(
    const char* identifier,
    int32_t kind,
    const char* filename,
    int32_t position,
    const char* path,
    bool allowsDownload
) {
    std::shared_ptr<BxPhotosExport> work = std::make_shared<BxPhotosExport>();
    work->identifier = identifier ? identifier : "";
    work->kind = kind;
    work->filename = filename ? filename : "";
    work->position = position;
    work->path = path ? path : "";
    work->allowsDownload = allowsDownload;
    return new std::shared_ptr<BxPhotosExport>(work);
}

extern "C" void
brixPhotosExportRelease(void* pointer) {
    std::shared_ptr<BxPhotosExport> work = readingOf<BxPhotosExport>(pointer);
    if (work) {
        stopRequest(*work);
    }
    releaseReading<BxPhotosExport>(pointer);
}

extern "C" int32_t
brixPhotosExportStart(void* pointer) {
    std::shared_ptr<BxPhotosExport> work = readingOf<BxPhotosExport>(pointer);
    int32_t descriptor = work ? work->begin() : -1;
    if (descriptor >= 0) {
        startReading(work, exportResource);
    }
    return descriptor;
}

extern "C" int32_t
brixPhotosExportContinue(void* pointer, int32_t descriptor) {
    std::shared_ptr<BxPhotosExport> work = readingOf<BxPhotosExport>(pointer);
    return work ? work->drain(descriptor) : static_cast<int32_t>(kBxPhotosReadFailed);
}

extern "C" double
brixPhotosExportGetDownloaded(void* pointer) {
    return (*static_cast<std::shared_ptr<BxPhotosExport>*>(pointer))->downloaded;
}

extern "C" int64_t
brixPhotosExportGetWritten(void* pointer) {
    return (*static_cast<std::shared_ptr<BxPhotosExport>*>(pointer))->written;
}

extern "C" const char*
brixPhotosExportGetMessage(void* pointer) {
    return (*static_cast<std::shared_ptr<BxPhotosExport>*>(pointer))->outcome.message.c_str();
}

extern "C" void*
brixPhotosHistoryCreate(const char* token) {
    std::shared_ptr<BxPhotosHistory> history = std::make_shared<BxPhotosHistory>();
    history->hasToken = token != nullptr;
    history->token = token ? token : "";
    return new std::shared_ptr<BxPhotosHistory>(history);
}

extern "C" void
brixPhotosHistoryRelease(void* pointer) {
    releaseReading<BxPhotosHistory>(pointer);
}

extern "C" int32_t
brixPhotosHistoryStart(void* pointer) {
    std::shared_ptr<BxPhotosHistory> history = readingOf<BxPhotosHistory>(pointer);
    int32_t descriptor = history ? history->begin() : -1;
    if (descriptor >= 0) {
        startReading(history, readHistory);
    }
    return descriptor;
}

extern "C" int32_t
brixPhotosHistoryFinish(void* pointer, int32_t descriptor) {
    std::shared_ptr<BxPhotosHistory> history = readingOf<BxPhotosHistory>(pointer);
    return history ? history->drain(descriptor) : static_cast<int32_t>(kBxPhotosReadFailed);
}

extern "C" const char*
brixPhotosHistoryGetToken(void* pointer) {
    return (*static_cast<std::shared_ptr<BxPhotosHistory>*>(pointer))->token.c_str();
}

extern "C" int64_t
brixPhotosHistoryGetCount(void* pointer, int32_t change) {
    return static_cast<int64_t>((*static_cast<std::shared_ptr<BxPhotosHistory>*>(pointer))->changes[change].size());
}

extern "C" const char*
brixPhotosHistoryGetIdentifier(void* pointer, int32_t change, int64_t index) {
    return (*static_cast<std::shared_ptr<BxPhotosHistory>*>(pointer))->changes[change][static_cast<size_t>(index)].c_str();
}

extern "C" const char*
brixPhotosHistoryGetMessage(void* pointer) {
    return (*static_cast<std::shared_ptr<BxPhotosHistory>*>(pointer))->outcome.message.c_str();
}
