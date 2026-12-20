#include "BxGraphics/BxGraphics.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <mutex>
#include <vector>

namespace {

std::atomic<uint64_t> gDepthCalibrationKeys{0};

struct BxDepthCalibration {
    std::atomic<int32_t> references{1};
    uint64_t key = 0;
    double intrinsics[9];
    double extrinsics[12];
    double values[5];
    std::vector<float> distortion;
    std::vector<float> inverseDistortion;
};

struct BxDepthMap {
    std::atomic<int32_t> references{1};
    const float* meters = nullptr;
    int64_t metersRow = 0;
    const uint8_t* confidence = nullptr;
    int64_t confidenceRow = 0;
    int32_t width = 0;
    int32_t height = 0;
    void* owner = nullptr;
    BxDepthMapRelease release = nullptr;
    uint64_t serial = 0;
    int64_t time = 0;
    uint64_t frameSerial = 0;
    int32_t accuracy = kBxDepthAccuracyAbsolute;
    bool filtered = false;
    BxDepthCalibration* calibration = nullptr;
    std::mutex rangeLock;
    bool ranged = false;
    double low = 0;
    double high = 0;
};

BxDepthCalibration*
calibrationOf(void* pointer) {
    return static_cast<BxDepthCalibration*>(pointer);
}

BxDepthMap*
mapOf(void* pointer) {
    return static_cast<BxDepthMap*>(pointer);
}

bool
inside(const BxDepthMap* map, int32_t x, int32_t y) {
    return map && x >= 0 && y >= 0 && x < map->width && y < map->height;
}

float
sampleAt(const BxDepthMap* map, int32_t x, int32_t y) {
    const uint8_t* row = reinterpret_cast<const uint8_t*>(map->meters) + map->metersRow * y;
    return reinterpret_cast<const float*>(row)[x];
}

double
metric(float value) {
    return std::isfinite(value) && value > 0 ? static_cast<double>(value) : 0.0;
}

void
measure(BxDepthMap* map) {
    std::lock_guard<std::mutex> guard(map->rangeLock);
    if (map->ranged) {
        return;
    }
    double low = std::numeric_limits<double>::infinity();
    double high = 0;
    for (int32_t y = 0; y < map->height; ++y) {
        for (int32_t x = 0; x < map->width; ++x) {
            double meters = metric(sampleAt(map, x, y));
            if (meters > 0) {
                low = std::min(low, meters);
                high = std::max(high, meters);
            }
        }
    }
    map->low = std::isfinite(low) ? low : 0;
    map->high = high;
    map->ranged = true;
}

}

extern "C" void*
brixGraphicsDepthCalibrationCreate(
    const double* intrinsics,
    const double* extrinsics,
    double referenceWidth,
    double referenceHeight,
    double pixelSize,
    double centerX,
    double centerY,
    const float* distortion,
    int32_t distortionCount,
    const float* inverseDistortion,
    int32_t inverseCount
) {
    if (!intrinsics || referenceWidth <= 0 || referenceHeight <= 0) {
        return nullptr;
    }
    BxDepthCalibration* calibration = new BxDepthCalibration();
    calibration->key = gDepthCalibrationKeys.fetch_add(1, std::memory_order_relaxed) + 1;
    std::copy(intrinsics, intrinsics + 9, calibration->intrinsics);
    static const double identity[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
    const double* placed = extrinsics ? extrinsics : identity;
    std::copy(placed, placed + 12, calibration->extrinsics);
    calibration->values[kBxDepthCalibrationReferenceWidth] = referenceWidth;
    calibration->values[kBxDepthCalibrationReferenceHeight] = referenceHeight;
    calibration->values[kBxDepthCalibrationPixelSize] = pixelSize;
    calibration->values[kBxDepthCalibrationCenterX] = centerX;
    calibration->values[kBxDepthCalibrationCenterY] = centerY;
    if (distortion && distortionCount > 0) {
        calibration->distortion.assign(distortion, distortion + distortionCount);
    }
    if (inverseDistortion && inverseCount > 0) {
        calibration->inverseDistortion.assign(inverseDistortion, inverseDistortion + inverseCount);
    }
    return calibration;
}

extern "C" void*
brixGraphicsDepthCalibrationRetain(void* pointer) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    if (calibration) {
        calibration->references.fetch_add(1, std::memory_order_relaxed);
    }
    return calibration;
}

extern "C" void
brixGraphicsDepthCalibrationRelease(void* pointer) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    if (calibration && calibration->references.fetch_sub(1, std::memory_order_acq_rel) == 1) {
        delete calibration;
    }
}

extern "C" bool
brixGraphicsDepthCalibrationMatches(void* pointer, const double* intrinsics, double referenceWidth, double referenceHeight) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    if (!calibration || !intrinsics) {
        return false;
    }
    return calibration->values[kBxDepthCalibrationReferenceWidth] == referenceWidth &&
        calibration->values[kBxDepthCalibrationReferenceHeight] == referenceHeight &&
        std::equal(intrinsics, intrinsics + 9, calibration->intrinsics);
}

extern "C" void*
brixGraphicsDepthMapCreate(
    const float* meters,
    int64_t metersBytesPerRow,
    const uint8_t* confidence,
    int64_t confidenceBytesPerRow,
    int32_t width,
    int32_t height,
    void* owner,
    BxDepthMapRelease release
) {
    if (!meters || width <= 0 || height <= 0 || metersBytesPerRow < static_cast<int64_t>(width) * 4 ||
            (confidence && confidenceBytesPerRow < width)) {
        return nullptr;
    }
    BxDepthMap* map = new BxDepthMap();
    map->meters = meters;
    map->metersRow = metersBytesPerRow;
    map->confidence = confidence;
    map->confidenceRow = confidence ? confidenceBytesPerRow : 0;
    map->width = width;
    map->height = height;
    map->owner = owner;
    map->release = release;
    return map;
}

extern "C" void
brixGraphicsDepthMapDescribe(
    void* pointer,
    uint64_t serial,
    int64_t time,
    uint64_t frameSerial,
    int32_t accuracy,
    bool filtered,
    void* calibration
) {
    BxDepthMap* map = mapOf(pointer);
    if (!map) {
        return;
    }
    map->serial = serial;
    map->time = time;
    map->frameSerial = frameSerial;
    map->accuracy = accuracy == kBxDepthAccuracyRelative ? kBxDepthAccuracyRelative : kBxDepthAccuracyAbsolute;
    map->filtered = filtered;
    if (map->calibration != calibration) {
        brixGraphicsDepthCalibrationRelease(map->calibration);
        map->calibration = calibrationOf(brixGraphicsDepthCalibrationRetain(calibration));
    }
}

extern "C" void*
brixGraphicsDepthMapRetain(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    if (map) {
        map->references.fetch_add(1, std::memory_order_relaxed);
    }
    return map;
}

extern "C" void
brixGraphicsDepthMapRelease(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    if (!map || map->references.fetch_sub(1, std::memory_order_acq_rel) != 1) {
        return;
    }
    if (map->release) {
        map->release(map->owner);
    }
    brixGraphicsDepthCalibrationRelease(map->calibration);
    delete map;
}

extern "C" int32_t
brixGraphicsDepthMapWidth(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map ? map->width : 0;
}

extern "C" int32_t
brixGraphicsDepthMapHeight(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map ? map->height : 0;
}

extern "C" uint64_t
brixGraphicsDepthMapSerial(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map ? map->serial : 0;
}

extern "C" int64_t
brixGraphicsDepthMapTime(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map ? map->time : 0;
}

extern "C" uint64_t
brixGraphicsDepthMapFrameSerial(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map ? map->frameSerial : 0;
}

extern "C" int32_t
brixGraphicsDepthMapAccuracy(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map ? map->accuracy : kBxDepthAccuracyRelative;
}

extern "C" bool
brixGraphicsDepthMapIsFiltered(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map && map->filtered;
}

extern "C" bool
brixGraphicsDepthMapHasConfidence(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map && map->confidence;
}

extern "C" double
brixGraphicsDepthMapMeters(void* pointer, int32_t x, int32_t y) {
    BxDepthMap* map = mapOf(pointer);
    return inside(map, x, y) ? metric(sampleAt(map, x, y)) : 0.0;
}

extern "C" int32_t
brixGraphicsDepthMapConfidence(void* pointer, int32_t x, int32_t y) {
    BxDepthMap* map = mapOf(pointer);
    if (!inside(map, x, y)) {
        return kBxDepthConfidenceLow;
    }
    if (!map->confidence) {
        return metric(sampleAt(map, x, y)) > 0 ? kBxDepthConfidenceHigh : kBxDepthConfidenceLow;
    }
    uint8_t level = map->confidence[map->confidenceRow * y + x];
    return level > kBxDepthConfidenceHigh ? kBxDepthConfidenceHigh : static_cast<int32_t>(level);
}

extern "C" double
brixGraphicsDepthMapMinMeters(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    if (!map) {
        return 0;
    }
    measure(map);
    return map->low;
}

extern "C" double
brixGraphicsDepthMapMaxMeters(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    if (!map) {
        return 0;
    }
    measure(map);
    return map->high;
}

extern "C" int64_t
brixGraphicsDepthMapCopyMeters(void* pointer, float* values, int64_t count) {
    BxDepthMap* map = mapOf(pointer);
    if (!map || !values) {
        return 0;
    }
    int64_t width = map->width;
    int64_t rows = std::min<int64_t>(map->height, count / std::max<int64_t>(width, 1));
    for (int64_t y = 0; y < rows; ++y) {
        const uint8_t* row = reinterpret_cast<const uint8_t*>(map->meters) + map->metersRow * y;
        std::memcpy(values + y * width, row, static_cast<size_t>(width) * sizeof(float));
    }
    return rows * width;
}

extern "C" int64_t
brixGraphicsDepthMapCopyConfidence(void* pointer, uint8_t* values, int64_t count) {
    BxDepthMap* map = mapOf(pointer);
    if (!map || !values) {
        return 0;
    }
    int64_t width = map->width;
    int64_t rows = std::min<int64_t>(map->height, count / std::max<int64_t>(width, 1));
    for (int64_t y = 0; y < rows; ++y) {
        if (map->confidence) {
            std::memcpy(values + y * width, map->confidence + map->confidenceRow * y, static_cast<size_t>(width));
            continue;
        }
        for (int64_t x = 0; x < width; ++x) {
            bool valid = metric(sampleAt(map, static_cast<int32_t>(x), static_cast<int32_t>(y))) > 0;
            values[y * width + x] = static_cast<uint8_t>(valid ? kBxDepthConfidenceHigh : kBxDepthConfidenceLow);
        }
    }
    return rows * width;
}

extern "C" void*
brixGraphicsDepthMapGetCalibration(void* pointer) {
    BxDepthMap* map = mapOf(pointer);
    return map ? map->calibration : nullptr;
}

extern "C" uint64_t
brixGraphicsDepthCalibrationKey(void* pointer) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    return calibration ? calibration->key : 0;
}

extern "C" double
brixGraphicsDepthCalibrationValue(void* pointer, int32_t key) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    if (!calibration || key < 0 || key > kBxDepthCalibrationCenterY) {
        return 0;
    }
    return calibration->values[key];
}

extern "C" double
brixGraphicsDepthCalibrationIntrinsic(void* pointer, int32_t index) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    return calibration && index >= 0 && index < 9 ? calibration->intrinsics[index] : 0;
}

extern "C" double
brixGraphicsDepthCalibrationExtrinsic(void* pointer, int32_t index) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    return calibration && index >= 0 && index < 12 ? calibration->extrinsics[index] : 0;
}

extern "C" int32_t
brixGraphicsDepthCalibrationDistortionCount(void* pointer, bool inverse) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    if (!calibration) {
        return 0;
    }
    return static_cast<int32_t>((inverse ? calibration->inverseDistortion : calibration->distortion).size());
}

extern "C" double
brixGraphicsDepthCalibrationDistortion(void* pointer, bool inverse, int32_t index) {
    BxDepthCalibration* calibration = calibrationOf(pointer);
    if (!calibration || index < 0) {
        return 0;
    }
    const std::vector<float>& table = inverse ? calibration->inverseDistortion : calibration->distortion;
    return static_cast<size_t>(index) < table.size() ? table[static_cast<size_t>(index)] : 0;
}
