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

struct BxMediaAsset {
    std::atomic<int32_t> references{1};
    AVURLAsset* asset = nil;
    CMTime duration = kCMTimeInvalid;
    int64_t durationFlicks = 0;
    std::vector<BxMediaVideoTrack> video;
    std::vector<BxMediaAudioTrack> audio;
    std::string error;
};

int64_t bxFlicksFromTime(CMTime time);
CMTime bxTimeFromFlicks(int64_t flicks);
int64_t bxMediaFrameIndexAt(const BxMediaVideoTrack& track, int64_t flicks);
void bxMediaAssetRetain(BxMediaAsset* asset);
void bxMediaAssetRelease(BxMediaAsset* asset);

#endif
