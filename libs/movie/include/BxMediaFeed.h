#ifndef BX_MEDIA_FEED_H
#define BX_MEDIA_FEED_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

extern "C" void* brixMediaFeedCreate(int64_t size, const char* type);
extern "C" void brixMediaFeedRelease(void* feed);
extern "C" void brixMediaFeedClose(void* feed);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaFeedGetEventDescriptor(void* feed);
extern "C" int32_t brixMediaFeedDrainEvents(int32_t descriptor);
extern "C" int64_t brixMediaFeedNextRequest(void* feed);
extern "C" int64_t brixMediaFeedNextCancel(void* feed);
extern "C" int64_t brixMediaFeedRequestOffset(void* feed, int64_t request);
extern "C" int64_t brixMediaFeedRequestLength(void* feed, int64_t request);
extern "C" bool brixMediaFeedRespond(void* feed, int64_t request, const uint8_t* bytes, int64_t count);
extern "C" void brixMediaFeedFinish(void* feed, int64_t request, const char* problem);

#endif
