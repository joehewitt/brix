#ifndef BX_MEDIA_ASSET_H
#define BX_MEDIA_ASSET_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

extern "C" void* brixMediaAssetLoad(const char* path);
extern "C" void* brixMediaAssetLoadFeed(void* feed, const char* name);
extern "C" void* brixMediaAssetCreateSequence(
    void* const* assets,
    const int64_t* starts,
    const int64_t* durations,
    int32_t count,
    void* const* audioAssets,
    const int64_t* audioTimelineStarts,
    const int64_t* audioSourceStarts,
    const int64_t* audioDurations,
    const double* audioGainDb,
    const int64_t* audioFadeIns,
    const int64_t* audioFadeOuts,
    int32_t audioCount,
    int64_t minDuration
);
extern "C" void brixMediaAssetRetain(void* asset);
extern "C" void brixMediaAssetRelease(void* asset);
extern "C" const char* brixMediaAssetGetError(void* asset);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaAssetGetDuration(void* asset);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaAssetGetVideoTrackCount(void* asset);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaAssetGetAudioTrackCount(void* asset);

extern "C" const char* brixMediaAssetVideoCodec(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaAssetVideoPixelWidth(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaAssetVideoPixelHeight(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC double brixMediaAssetVideoDisplayWidth(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC double brixMediaAssetVideoDisplayHeight(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaAssetVideoQuarterTurns(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC bool brixMediaAssetVideoIsMirrored(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaAssetVideoRateNumerator(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaAssetVideoRateDenominator(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC bool brixMediaAssetVideoHasAlpha(void* asset, int32_t track);
extern "C" const char* brixMediaAssetVideoColorPrimaries(void* asset, int32_t track);
extern "C" const char* brixMediaAssetVideoTransferFunction(void* asset, int32_t track);
extern "C" const char* brixMediaAssetVideoColorMatrix(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaAssetVideoFrameCount(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaAssetVideoFrameTime(void* asset, int32_t track, int64_t index);
extern "C" BRIX_WITHOUT_GC int64_t brixMediaAssetVideoFrameIndexAt(void* asset, int32_t track, int64_t time);

extern "C" const char* brixMediaAssetAudioCodec(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC double brixMediaAssetAudioSampleRate(void* asset, int32_t track);
extern "C" BRIX_WITHOUT_GC int32_t brixMediaAssetAudioChannels(void* asset, int32_t track);

extern "C" void* brixMediaAssetCopyImage(void* asset, int64_t time, int32_t maxPixelSize, bool exact);
extern "C" int64_t brixMediaAssetReadAudioPCM(
    void* asset,
    int64_t startFlicks,
    int64_t durationFlicks,
    double sampleRate,
    int32_t channels,
    float* outSamples,
    int64_t maxFrames
);

#endif
