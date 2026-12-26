#ifndef BX_MEDIA_RENDITION_STATE_H
#define BX_MEDIA_RENDITION_STATE_H

#include "BxMediaAssetState.h"
#include "include/BxMediaRendition.h"

#import <Foundation/Foundation.h>

#include <atomic>
#include <string>

struct BxRendition {
    std::atomic<int32_t> references{1};
    std::atomic<int32_t> status{kBxRenditionPending};
    std::string source;
    std::string destination;
    std::string message;
    int32_t pixelWidth = 0;
    int32_t pixelHeight = 0;
    int64_t byteCount = 0;
    int64_t durationFlicks = 0;
    bool hasAudio = false;

    virtual ~BxRendition() {
    }
};

struct BxRenditionOutcome {
    int32_t status = kBxRenditionSucceeded;
    std::string message;

    BxRenditionOutcome() {
    }

    BxRenditionOutcome(int32_t status, const std::string& message) : status(status), message(message) {
    }

    bool succeeded() const {
        return status == kBxRenditionSucceeded;
    }
};

BxRenditionOutcome bxRenditionOutcomeOf(NSError* error, int32_t status, const char* fallback);
BxRenditionOutcome bxRenditionOutcomeOf(NSException* exception);
BxRenditionOutcome bxRenditionOpenMovie(const std::string& path, AVURLAsset* asset, NSArray<NSString*>* keys);
AVAssetTrack* bxRenditionVideoTrack(AVAsset* asset);
std::string bxRenditionCodecName(AVAssetTrack* track);
void bxRenditionRelease(BxRendition* rendition);

#endif
