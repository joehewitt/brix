#ifndef BX_GC_COLLECTION_OBSERVER_FILTER_H
#define BX_GC_COLLECTION_OBSERVER_FILTER_H

#include <array>
#include <mutex>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

extern uint8_t brixCollectionObserverBuckets[4096];

#ifdef __cplusplus
}
#endif

class BrixCollectionObserverFilter {
public:
    static constexpr size_t kSlotBits = 12;
    static constexpr size_t kSlotCount = size_t {1} << kSlotBits;
    static constexpr size_t kSlotMask = kSlotCount - 1;

    static size_t bucketIndex(char* collection) {
        uintptr_t key = reinterpret_cast<uintptr_t>(collection);
        return static_cast<size_t>(((key ^ (key >> kSlotBits)) >> 4) & kSlotMask);
    }

    bool retain(char* collection, uint8_t* buckets, size_t* outIndex) {
        size_t index = bucketIndex(collection);
        std::lock_guard<std::mutex> lock(mutex);
        if (counts[index] == UINT32_MAX) {
            return false;
        }
        if (counts[index]++ == 0) {
            __atomic_store_n(&buckets[index], static_cast<uint8_t>(1), __ATOMIC_RELEASE);
        }
        *outIndex = index;
        return true;
    }

    bool release(size_t index, uint8_t* buckets) {
        std::lock_guard<std::mutex> lock(mutex);
        if (index >= kSlotCount || counts[index] == 0) {
            return false;
        }
        if (--counts[index] == 0) {
            __atomic_store_n(&buckets[index], static_cast<uint8_t>(0), __ATOMIC_RELEASE);
        }
        return true;
    }

    static bool mayBeObserved(char* collection, const uint8_t* buckets) {
        return __atomic_load_n(&buckets[bucketIndex(collection)], __ATOMIC_RELAXED) != 0;
    }

private:
    std::mutex mutex;
    std::array<uint32_t, kSlotCount> counts {};
};

#endif
