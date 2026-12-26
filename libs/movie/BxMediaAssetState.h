#ifndef BX_MEDIA_ASSET_STATE_H
#define BX_MEDIA_ASSET_STATE_H

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>

#include <atomic>
#include <string>
#include <vector>

static const int64_t kBxFlicksPerSecond = 705600000;

struct BxMediaVideoTrack {
    std::string codec;
    int32_t pixelWidth = 0;
    int32_t pixelHeight = 0;
    double displayWidth = 0;
    double displayHeight = 0;
    int32_t quarterTurns = 0;
    bool isMirrored = false;
    int64_t rateNumerator = 0;
    int64_t rateDenominator = 1;
    bool hasAlpha = false;
    std::string primaries;
    std::string transfer;
    std::string matrix;
    std::vector<int64_t> frameTimes;
};

struct BxMediaAudioTrack {
    std::string codec;
    double sampleRate = 0;
    int32_t channels = 0;
};

struct BxMediaAudioEnvelope {
    int64_t atFlicks = 0;
    int64_t durationFlicks = 0;
    double gain = 1.0;
    int64_t fadeInFlicks = 0;
    int64_t fadeOutFlicks = 0;
};

struct BxMediaAsset {
    std::atomic<int32_t> references{1};
    AVAsset* asset = nil;
    id loader = nil;
    std::vector<BxMediaAsset*> sources;
    CMTime duration = kCMTimeInvalid;
    int64_t durationFlicks = 0;
    std::vector<BxMediaVideoTrack> video;
    std::vector<BxMediaAudioTrack> audio;
    std::vector<BxMediaAudioEnvelope> audioTrackEnvelopes;
    std::string error;
};

bool bxMediaCanReadFile(const char* path, std::string& message);
bool bxMediaIsNamedAsMovie(NSURL* url);
AVURLAsset* bxMediaMovieAsset(NSURL* url);
AVURLAsset* bxMediaFeedAsset(void* feed, const char* name, id* loaderOut);
CGSize bxMediaShownSize(AVAssetTrack* track);
int64_t bxFlicksFromTime(CMTime time);
CMTime bxTimeFromFlicks(int64_t flicks);
bool bxMediaWaitForKeys(id<AVAsynchronousKeyValueLoading> object, NSArray<NSString*>* keys, std::string& error);
int32_t bxMediaQuarterTurns(CGAffineTransform transform, bool& isMirrored);
int64_t bxMediaFrameIndexAt(const BxMediaVideoTrack& track, int64_t flicks);
AVAudioMix* bxMediaAssetCreateAudioMix(
    AVAsset* asset,
    const std::vector<BxMediaAudioEnvelope>& envelopes,
    int64_t repeatCount = 1,
    int64_t cycleFlicks = 0
);
void bxMediaAssetRetain(BxMediaAsset* asset);
void bxMediaAssetRelease(BxMediaAsset* asset);

#endif
