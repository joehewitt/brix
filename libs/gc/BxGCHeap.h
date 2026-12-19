#ifndef BX_GC_HEAP_H
#define BX_GC_HEAP_H

#include "BxGCArena.h"
#include "BxGCSpanStore.h"

namespace BxGC {

struct GCPageStats {
    size_t committedPages = 0;
    size_t allocatedPages = 0;
    size_t freeCommittedPages = 0;
    size_t freeCommittedRuns = 0;
    size_t largestFreeCommittedRun = 0;
    size_t peakDemandPages = 0;
    size_t retentionPages = 0;
    size_t debtPages = 0;
};

static const size_t kSpanTrackShardCount = 32;
static const size_t kPageCacheLaneCount = 32;
static const size_t kMaxCachedSmallSpanPages = 8;
static const size_t kMaxPageCacheChunkPages = 64;

struct alignas(128) GCSpanTrackShard {
    std::mutex mutex;
    std::vector<GCSpan*> spans;
};

struct alignas(128) GCPageCacheLane {
    std::mutex mutex;
    GCArena* arena = nullptr;
    char* cursor = nullptr;
    size_t remainingPages = 0;
    bool zeroed = false;
};

struct GCHeap {
    std::vector<GCArena*> arenas;
    GCArena* reserveArena = nullptr;
    std::vector<GCArena*> retiredArenas;
    std::vector<std::pair<char*, size_t>> retiredArenaMappings;
    GCSpanTrackShard* spanTrackShards = nullptr;
    GCPageCacheLane* pageCacheLanes = nullptr;
    std::array<GCSpanStore*, kSizeClassesCount> spanStores {};
    GCSpanList largeSpans;
    size_t nextArenaSearch = 0;
    size_t totalAllocatedPages = 0;
    std::atomic<size_t> cachedPageCount {0};
    std::atomic<size_t> sweepStoreIndex {0};
    std::atomic<GCSpan*> retiredSpanHead {nullptr};
    std::atomic<size_t> retiredSpanQueueCount {0};
    std::atomic<size_t> retiredSpanDestroyCount {0};
    std::vector<GCSpan*> largeSweepSpans;
    std::atomic<size_t> largeSweepSpanCount {0};
    std::atomic<size_t> largeSweepCursor {0};
    std::atomic<size_t> largeSweepLimit {0};
    std::atomic<uint32_t> largeSweepCursorGen {0};
    std::atomic<uint32_t> sweepGen {0};
    std::atomic<size_t> demandHighWaterPages {0};
    std::atomic<size_t> peakDemandPagesEWMA {0};
    std::mutex pageHeapMutex;
    std::mutex largeSpanMutex;

    GCHeap();

    uint32_t currentSweepGen();

    void beginMarkCycle(bool eagerClear);

    void advanceSweepGeneration();

    void clearMarkBits();

    bool registerArena(GCArena* arena);

    GCArena* createArenaUnpublished(size_t dedicatedPageCount = 0);

    GCArena* publishArenaLocked(GCArena* arena);

    GCArena* allocArena(size_t dedicatedPageCount = 0);

    void freeArenaPagesLocked(GCArena* arena, char* pages, size_t pageCount);

    void retireDedicatedArenaLocked(GCArena* arena);

    void unmapRetiredArenaMemory();

    GCArena* findArena(char* pointer);

    static GCSpan* pointerToSpan(char* pointer) {
        return GCAddressIndex::instance().lookupSpan(pointer);
    }

    bool verifyObject(char* pointer);

    void* objectDescriptor(char* pointer);

    char* allocPages(
        size_t pageCount,
        bool bestFit = false,
        bool* zeroed = nullptr,
        size_t pageAlignment = 1);

    char* allocPagesUpTo(
        size_t minPages,
        size_t maxPages,
        size_t& allocatedPages,
        bool* zeroed = nullptr);

    char* allocSpanPages(size_t pageCount, size_t laneIndex, bool* zeroed = nullptr);

    void flushPageCaches();

    void trackSpan(GCSpan* span, size_t shardIndex);

    void untrackSpan(GCSpan* span);

    void snapshotAllSpans(std::vector<GCSpan*>& out);

    GCSpan* createSpan(SizeClass sizeClass, size_t laneIndex = kInheritStoreLane);

    GCSpan* createLargeSpanUnpublished(SizeClass sizeClass);

    void publishLargeSpan(GCSpan* span);

    void releaseLargeSpanUnpublished(GCSpan* span);

    GCSpan* findLargeSpanForAllocationLocked(SizeClass sizeClass);

    bool sweepOneLargeClaimable();

    char* allocObject(
        SizeClass sizeClass,
        size_t objectSize,
        void* descriptor,
        bool allocateBlack = false);

    size_t allocBatch(
        SizeClass sizeClass,
        size_t objectSize,
        void* descriptor,
        size_t preferredCount,
        char*& pointer,
        bool allocateBlack);

    bool releaseBatch(char* cursor, char* limit, size_t slotSize);

    bool discardBatch(char* cursor, char* limit, size_t slotSize, size_t generation);

    bool verifyLifecycle();

    void freeSpan(GCSpan* span);

    void retireQueuedSpansAtSafepoint(
        std::vector<GCSpan*>& spansToDestroy,
        std::vector<GCArena*>& arenasToDestroy);

    void finishRetiredSpanDestruction(
        std::vector<GCSpan*>& spansToDestroy,
        std::vector<GCArena*>& arenasToDestroy);

    void unregisterRetiringSpan(GCSpan* span);

    size_t pendingRetiredSpanCount() const;

    size_t destroyedRetiredSpanCount() const;

    void resetIncrementalSweepCursors();

    void resetLargeSweepCursor();

    void revisitSweepStore(size_t index);

    size_t sweepLargeSpansStep(size_t budget);

    void sweepAll();

    size_t sweepIncrementalStep(size_t workLimit);

    bool incrementalSweepComplete();

    void releaseEmptySpansForScavenge();

    size_t scavengeStep(
        size_t pageBudget,
        bool releaseArenas,
        bool respectRetentionTarget = true);

    size_t scavengeDebtPageCount(bool respectRetentionTarget = true);

    GCPageStats pageStats();

    size_t releaseEmptyArenas(size_t budget);

    size_t committedPageCount();

    size_t decommittedPageCount();

    size_t dirtyPageCount();

    size_t freePageCount();

    size_t reservedArenaBytes();

    size_t largeSpanFragmentationBytes();

    size_t fragmentationBytes();

    size_t sizeClassFragmentationBytes(size_t index);

    size_t sizeClassOccupancyBucketCount(size_t index, size_t bucket);

    size_t sizeClassSweepDebt(size_t index);

    size_t largeSpanSweepDebt();

    bool hasLargeSpanSweepDebt();

    bool hasSweepDebt();

    void recordPageDemandLocked();

    void updatePeakDemandLocked();

    size_t retentionTargetPagesLocked() const;
};

} // namespace BxGC

#endif
