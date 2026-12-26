#include "include/BxMediaFeed.h"
#include "BxMediaAssetState.h"
#include "BxEvents/BxEventPipe.h"

#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dispatch/dispatch.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <deque>
#include <map>
#include <mutex>

static NSString* const kBxFeedErrorDomain = @"BrixMediaFeed";

struct BxMediaFeedRequest {
    AVAssetResourceLoadingRequest* request = nil;
    int64_t offset = 0;
    int64_t length = 0;
};

struct BxMediaFeed {
    std::atomic<int32_t> references{1};
    std::mutex lock;
    int64_t size = 0;
    NSString* type = nil;
    dispatch_queue_t queue = nullptr;
    int eventRead = -1;
    int eventWrite = -1;
    int64_t nextRequest = 1;
    std::map<int64_t, BxMediaFeedRequest> pending;
    std::deque<int64_t> fresh;
    std::deque<int64_t> cancelled;
    bool isClosed = false;
};

static void
retainFeed(BxMediaFeed* feed) {
    feed->references.fetch_add(1, std::memory_order_relaxed);
}

static void
releaseFeed(BxMediaFeed* feed) {
    if (!feed || feed->references.fetch_sub(1, std::memory_order_acq_rel) != 1) {
        return;
    }
    for (auto& entry : feed->pending) {
        [entry.second.request release];
    }
    if (feed->eventWrite >= 0) {
        close(feed->eventWrite);
    }
    [feed->type release];
    if (feed->queue) {
        dispatch_release(feed->queue);
    }
    delete feed;
}

static void
post(BxMediaFeed* feed) {
    if (feed->eventWrite < 0) {
        return;
    }
    uint8_t mark = 1;
    ssize_t written = write(feed->eventWrite, &mark, 1);
    (void)written;
}

static NSError*
feedError(const char* text) {
    NSString* message = text && text[0] ? [NSString stringWithUTF8String:text] : nil;
    return [NSError errorWithDomain:kBxFeedErrorDomain
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"The media could not be read"}];
}

static BOOL
takeRequest(BxMediaFeed* feed, AVAssetResourceLoadingRequest* request) {
    std::lock_guard<std::mutex> guard(feed->lock);
    if (feed->isClosed) {
        return NO;
    }
    AVAssetResourceLoadingContentInformationRequest* information = request.contentInformationRequest;
    if (information) {
        information.contentType = feed->type;
        information.contentLength = feed->size;
        information.byteRangeAccessSupported = YES;
    }
    AVAssetResourceLoadingDataRequest* data = request.dataRequest;
    if (!data) {
        [request finishLoading];
        return YES;
    }
    int64_t offset = std::max<int64_t>(0, data.requestedOffset);
    int64_t rest = std::max<int64_t>(0, feed->size - offset);
    int64_t length = data.requestsAllDataToEndOfResource ? rest : std::min<int64_t>(rest, data.requestedLength);
    if (length <= 0) {
        [request finishLoading];
        return YES;
    }
    int64_t id = feed->nextRequest++;
    BxMediaFeedRequest& entry = feed->pending[id];
    entry.request = [request retain];
    entry.offset = offset;
    entry.length = length;
    feed->fresh.push_back(id);
    post(feed);
    return YES;
}

static void
dropRequest(BxMediaFeed* feed, AVAssetResourceLoadingRequest* request) {
    std::lock_guard<std::mutex> guard(feed->lock);
    for (auto entry = feed->pending.begin(); entry != feed->pending.end(); ++entry) {
        if (entry->second.request == request) {
            [entry->second.request release];
            feed->cancelled.push_back(entry->first);
            feed->pending.erase(entry);
            post(feed);
            return;
        }
    }
}

@interface BxMediaFeedLoader : NSObject <AVAssetResourceLoaderDelegate> {
@public
    BxMediaFeed* feed;
}
@end

@implementation BxMediaFeedLoader

- (BOOL)resourceLoader:(AVAssetResourceLoader*)resourceLoader
    shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest*)loadingRequest {
    return takeRequest(feed, loadingRequest);
}

- (void)resourceLoader:(AVAssetResourceLoader*)resourceLoader
    didCancelLoadingRequest:(AVAssetResourceLoadingRequest*)loadingRequest {
    dropRequest(feed, loadingRequest);
}

- (void)dealloc {
    releaseFeed(feed);
    [super dealloc];
}

@end

static NSString*
typeIdentifier(const char* text) {
    NSString* given = text && text[0] ? [NSString stringWithUTF8String:text] : @"video/mp4";
    UTType* type = [UTType typeWithMIMEType:given];
    type = type ?: [UTType typeWithIdentifier:given];
    type = type ?: [UTType typeWithFilenameExtension:given];
    return type ? type.identifier : UTTypeMPEG4Movie.identifier;
}

AVURLAsset*
bxMediaFeedAsset(void* ptr, const char* name, id* loaderOut) {
    BxMediaFeed* feed = static_cast<BxMediaFeed*>(ptr);
    *loaderOut = nil;
    if (!feed) {
        return nil;
    }
    NSString* file = name && name[0] ? [NSString stringWithUTF8String:name] : @"media.mp4";
    NSString* escaped = [file stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
    NSURL* url = [NSURL URLWithString:[@"brix-feed://media/" stringByAppendingString:escaped ?: @"media.mp4"]];
    if (!url) {
        return nil;
    }
    BxMediaFeedLoader* loader = [[BxMediaFeedLoader alloc] init];
    retainFeed(feed);
    loader->feed = feed;
    NSDictionary* options = @{AVURLAssetPreferPreciseDurationAndTimingKey: @YES};
    AVURLAsset* asset = [[AVURLAsset alloc] initWithURL:url options:options];
    [asset.resourceLoader setDelegate:loader queue:feed->queue];
    *loaderOut = loader;
    return asset;
}

static BxMediaFeed*
getFeed(void* ptr) {
    return static_cast<BxMediaFeed*>(ptr);
}

extern "C" void*
brixMediaFeedCreate(int64_t size, const char* type) {
    BxMediaFeed* feed = new BxMediaFeed();
    feed->size = std::max<int64_t>(0, size);
    @autoreleasepool {
        feed->type = [typeIdentifier(type) retain];
    }
    feed->queue = dispatch_queue_create("brix.media.feed", DISPATCH_QUEUE_SERIAL);
    int ends[2];
    if (bxOpenEventPipe(ends)) {
        feed->eventRead = ends[0];
        feed->eventWrite = ends[1];
    }
    return feed;
}

extern "C" void
brixMediaFeedRelease(void* ptr) {
    releaseFeed(getFeed(ptr));
}

extern "C" void
brixMediaFeedClose(void* ptr) {
    BxMediaFeed* feed = getFeed(ptr);
    if (!feed) {
        return;
    }
    std::map<int64_t, BxMediaFeedRequest> ending;
    {
        std::lock_guard<std::mutex> guard(feed->lock);
        if (feed->isClosed) {
            return;
        }
        feed->isClosed = true;
        ending.swap(feed->pending);
        feed->fresh.clear();
        feed->cancelled.clear();
        if (feed->eventWrite >= 0) {
            close(feed->eventWrite);
            feed->eventWrite = -1;
        }
    }
    @autoreleasepool {
        for (auto& entry : ending) {
            [entry.second.request finishLoadingWithError:feedError("The media was closed")];
            [entry.second.request release];
        }
    }
}

extern "C" int32_t
brixMediaFeedGetEventDescriptor(void* ptr) {
    BxMediaFeed* feed = getFeed(ptr);
    return feed ? feed->eventRead : -1;
}

extern "C" int32_t
brixMediaFeedDrainEvents(int32_t descriptor) {
    return std::min(1, bxDrainEventCount(descriptor));
}

extern "C" int64_t
brixMediaFeedNextRequest(void* ptr) {
    BxMediaFeed* feed = getFeed(ptr);
    if (!feed) {
        return 0;
    }
    std::lock_guard<std::mutex> guard(feed->lock);
    while (!feed->fresh.empty()) {
        int64_t id = feed->fresh.front();
        feed->fresh.pop_front();
        if (feed->pending.count(id)) {
            return id;
        }
    }
    return 0;
}

extern "C" int64_t
brixMediaFeedNextCancel(void* ptr) {
    BxMediaFeed* feed = getFeed(ptr);
    if (!feed) {
        return 0;
    }
    std::lock_guard<std::mutex> guard(feed->lock);
    if (feed->cancelled.empty()) {
        return 0;
    }
    int64_t id = feed->cancelled.front();
    feed->cancelled.pop_front();
    return id;
}

extern "C" int64_t
brixMediaFeedRequestOffset(void* ptr, int64_t request) {
    BxMediaFeed* feed = getFeed(ptr);
    if (!feed) {
        return -1;
    }
    std::lock_guard<std::mutex> guard(feed->lock);
    auto found = feed->pending.find(request);
    return found == feed->pending.end() ? -1 : found->second.offset;
}

extern "C" int64_t
brixMediaFeedRequestLength(void* ptr, int64_t request) {
    BxMediaFeed* feed = getFeed(ptr);
    if (!feed) {
        return -1;
    }
    std::lock_guard<std::mutex> guard(feed->lock);
    auto found = feed->pending.find(request);
    return found == feed->pending.end() ? -1 : found->second.length;
}

static AVAssetResourceLoadingRequest*
copyRequest(BxMediaFeed* feed, int64_t request, bool removes) {
    std::lock_guard<std::mutex> guard(feed->lock);
    auto found = feed->pending.find(request);
    if (found == feed->pending.end()) {
        return nil;
    }
    AVAssetResourceLoadingRequest* held = found->second.request;
    if (removes) {
        feed->pending.erase(found);
    } else {
        [held retain];
    }
    return held;
}

extern "C" bool
brixMediaFeedRespond(void* ptr, int64_t request, const uint8_t* bytes, int64_t count) {
    BxMediaFeed* feed = getFeed(ptr);
    if (!feed || !bytes || count <= 0) {
        return feed && count == 0;
    }
    AVAssetResourceLoadingRequest* held = copyRequest(feed, request, false);
    if (!held) {
        return false;
    }
    @autoreleasepool {
        NSData* data = [[NSData alloc] initWithBytes:bytes length:static_cast<NSUInteger>(count)];
        [held.dataRequest respondWithData:data];
        [data release];
    }
    [held release];
    return true;
}

extern "C" void
brixMediaFeedFinish(void* ptr, int64_t request, const char* problem) {
    BxMediaFeed* feed = getFeed(ptr);
    if (!feed) {
        return;
    }
    AVAssetResourceLoadingRequest* held = copyRequest(feed, request, true);
    if (!held) {
        return;
    }
    @autoreleasepool {
        if (problem && problem[0]) {
            [held finishLoadingWithError:feedError(problem)];
        } else {
            [held finishLoading];
        }
    }
    [held release];
}
