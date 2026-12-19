#include "BxGCHeap.h"
#include "BxGCLockOrder.h"

namespace BxGC {

static bool
scavengeRetentionOverrideBytes(size_t& bytes) {
    const char* value = std::getenv("BRIX_GC_SCAVENGE_RETAIN_BYTES");
    if (!value || !*value) {
        return false;
    }
    char* end = nullptr;
    unsigned long long parsed = std::strtoull(value, &end, 10);
    if (end && *end) {
        return false;
    }
    bytes = static_cast<size_t>(parsed);
    return true;
}

static size_t
scavengeRetentionSlackPercent() {
    const char* value = std::getenv("BRIX_GC_SCAVENGE_SLACK_PERCENT");
    if (!value || !*value) {
        return kScavengeRetentionSlackPercent;
    }
    char* end = nullptr;
    unsigned long long parsed = std::strtoull(value, &end, 10);
    return end && *end
        ? kScavengeRetentionSlackPercent
        : std::min<size_t>(static_cast<size_t>(parsed), 10000);
}

GCHeap&
heap() {
    static GCHeap instance;
    return instance;
}

GCHeap::GCHeap() {
    void* shardMemory = nullptr;
    if (posix_memalign(
            &shardMemory,
            alignof(GCSpanTrackShard),
            sizeof(GCSpanTrackShard) * kSpanTrackShardCount) != 0) {
        abortGC("GC span-track shard allocation failed");
    }
    spanTrackShards = static_cast<GCSpanTrackShard*>(shardMemory);
    for (size_t index = 0; index < kSpanTrackShardCount; ++index) {
        new (&spanTrackShards[index]) GCSpanTrackShard();
    }
    void* cacheMemory = nullptr;
    if (posix_memalign(
            &cacheMemory,
            alignof(GCPageCacheLane),
            sizeof(GCPageCacheLane) * kPageCacheLaneCount) != 0) {
        abortGC("GC page-cache lane allocation failed");
    }
    pageCacheLanes = static_cast<GCPageCacheLane*>(cacheMemory);
    for (size_t index = 0; index < kPageCacheLaneCount; ++index) {
        new (&pageCacheLanes[index]) GCPageCacheLane();
    }
    for (size_t index = 0; index < spanStores.size(); ++index) {
        spanStores[index] = new GCSpanStore(sizeClassForIndex(index));
    }
    reserveArena = allocArena();
}

uint32_t
GCHeap::currentSweepGen() {
    return sweepGen.load(std::memory_order_acquire);
}

void
GCHeap::beginMarkCycle(bool eagerClear) {
    if (eagerClear) {
        clearMarkBits();
    }
}

void
GCHeap::advanceSweepGeneration() {
    uint32_t generation = sweepGen.fetch_add(1, std::memory_order_acq_rel) + 1;
    publishSweepGeneration(generation);
}

void
GCHeap::clearMarkBits() {
    for (size_t shardIndex = 0; shardIndex < kSpanTrackShardCount; ++shardIndex) {
        GCSpanTrackShard& shard = spanTrackShards[shardIndex];
        GCStoreLockGuard lock(shard.mutex);
        for (GCSpan* span : shard.spans) {
            if (span) {
                span->clearMarkBits();
            }
        }
    }
}

bool
GCHeap::registerArena(GCArena* arena) {
    return arena && arena->memory && arena->publishAddressIndex();
}

GCArena*
GCHeap::createArenaUnpublished(size_t dedicatedPageCount) {
    GCArena* arena = nullptr;
    try {
        arena = new GCArena(dedicatedPageCount);
    } catch (...) {
        return nullptr;
    }
    if (!arena->memory) {
        delete arena;
        return nullptr;
    }
    return arena;
}

GCArena*
GCHeap::publishArenaLocked(GCArena* arena) {
    if (!arena) {
        return nullptr;
    }
    if (!registerArena(arena)) {
        return nullptr;
    }
    try {
        arenas.push_back(arena);
    } catch (...) {
        arena->unpublishAddressIndex();
        return nullptr;
    }
    if (!arena->dedicated) {
        nextArenaSearch = arenas.size() - 1;
    }
    brixGCRuntimeRecordArenaAllocation();
    return arena;
}

GCArena*
GCHeap::allocArena(size_t dedicatedPageCount) {
    GCArena* arena = createArenaUnpublished(dedicatedPageCount);
    if (!arena) {
        return nullptr;
    }
    if (!publishArenaLocked(arena)) {
        delete arena;
        return nullptr;
    }
    return arena;
}

void
GCHeap::freeArenaPagesLocked(GCArena* arena, char* pages, size_t pageCount) {
    arena->freePages(pages, pageCount);
    totalAllocatedPages = totalAllocatedPages > pageCount
        ? totalAllocatedPages - pageCount
        : 0;
    if (arena->dedicated) {
        retireDedicatedArenaLocked(arena);
    }
}

void
GCHeap::retireDedicatedArenaLocked(GCArena* arena) {
    auto found = std::find(arenas.begin(), arenas.end(), arena);
    if (found == arenas.end()) {
        abortGC("GC dedicated arena not tracked");
    }
    if (!arena->unpublishAddressIndex()) {
        abortGC("GC dedicated arena address-index unpublication failed");
    }
    *found = arenas.back();
    arenas.pop_back();
    if (nextArenaSearch >= arenas.size()) {
        nextArenaSearch = 0;
    }
    retiredArenaMappings.push_back(std::make_pair(arena->memory, arena->reservationSize));
    arena->memory = nullptr;
    retiredArenas.push_back(arena);
}

void
GCHeap::unmapRetiredArenaMemory() {
    std::vector<std::pair<char*, size_t>> mappings;
    {
        GCPageHeapLockGuard lock(pageHeapMutex);
        mappings.swap(retiredArenaMappings);
    }
    for (const std::pair<char*, size_t>& mapping : mappings) {
        munmap(mapping.first, mapping.second);
    }
}

GCArena*
GCHeap::findArena(char* pointer) {
    ArenaMeta* metadata = GCAddressIndex::instance().lookupArena(pointer);
    return metadata ? metadata->arena : nullptr;
}

bool
GCHeap::verifyObject(char* pointer) {
    GCSpan* span = pointerToSpan(pointer);
    return span && span->ownsObject(pointer);
}

void*
GCHeap::objectDescriptor(char* pointer) {
    GCSpan* span = pointerToSpan(pointer);
    return span ? span->descriptor(pointer) : nullptr;
}

void
GCHeap::recordPageDemandLocked() {
    size_t pages = totalAllocatedPages;
    size_t high = demandHighWaterPages.load(std::memory_order_relaxed);
    while (pages > high && !demandHighWaterPages.compare_exchange_weak(
            high,
            pages,
            std::memory_order_relaxed,
            std::memory_order_relaxed)) {
    }
}

void
GCHeap::updatePeakDemandLocked() {
    size_t currentDemand = totalAllocatedPages;
    size_t sample = std::max(
        currentDemand,
        demandHighWaterPages.exchange(currentDemand, std::memory_order_acq_rel));
    size_t previous = peakDemandPagesEWMA.load(std::memory_order_relaxed);
    size_t next = previous ? previous - previous / 8 + sample / 8 : sample;
    peakDemandPagesEWMA.store(next, std::memory_order_release);
}

size_t
GCHeap::retentionTargetPagesLocked() const {
    size_t overrideBytes = 0;
    if (scavengeRetentionOverrideBytes(overrideBytes)) {
        return overrideBytes > std::numeric_limits<size_t>::max() - (kPageSize - 1)
            ? std::numeric_limits<size_t>::max()
            : (overrideBytes + kPageSize - 1) / kPageSize;
    }
    size_t goal = brixGCRuntimeHeapGoal();
    size_t slack = scavengeRetentionSlackPercent();
    size_t goalWithSlack = goal;
    if (slack) {
        goalWithSlack = goal <= std::numeric_limits<size_t>::max() / (100 + slack)
            ? goal * (100 + slack) / 100
            : std::numeric_limits<size_t>::max();
    }
    size_t goalPages = goalWithSlack == std::numeric_limits<size_t>::max()
        ? std::numeric_limits<size_t>::max()
        : (goalWithSlack + kPageSize - 1) / kPageSize;
    size_t peakPages = std::max(
        peakDemandPagesEWMA.load(std::memory_order_acquire),
        demandHighWaterPages.load(std::memory_order_acquire));
    return std::max(goalPages, peakPages);
}

char*
GCHeap::allocPages(size_t pageCount, bool bestFit, bool* zeroed, size_t pageAlignment) {
    if (!pageCount) {
        return nullptr;
    }
    auto tryExistingArenasLocked = [&]() -> char* {
        size_t count = arenas.size();
        if (!count) {
            return nullptr;
        }
        size_t start = nextArenaSearch < count ? nextArenaSearch : 0;
        for (size_t step = 0; step < count; ++step) {
            size_t index = start + step;
            if (index >= count) {
                index -= count;
            }
            GCArena* candidate = arenas[index];
            if (candidate == reserveArena || candidate->dedicated) {
                continue;
            }
            char* page = candidate->allocPages(pageCount, bestFit, zeroed, pageAlignment);
            if (page) {
                nextArenaSearch = index;
                totalAllocatedPages += pageCount;
                recordPageDemandLocked();
                return page;
            }
        }
        return nullptr;
    };

    if (pageCount > kArenaPageCapacity) {
        GCArena* fresh = createArenaUnpublished(pageCount);
        if (!fresh) {
            return nullptr;
        }
        char* page = nullptr;
        {
            GCPageHeapLockGuard lock(pageHeapMutex);
            GCArena* arena = publishArenaLocked(fresh);
            if (arena) {
                fresh = nullptr;
                page = arena->allocPages(pageCount, false, zeroed, pageAlignment);
                if (page) {
                    totalAllocatedPages += pageCount;
                    recordPageDemandLocked();
                }
            }
        }
        delete fresh;
        return page;
    }

    bool shouldFlush = false;
    {
        GCPageHeapLockGuard lock(pageHeapMutex);
        if (char* page = tryExistingArenasLocked()) {
            return page;
        }
        shouldFlush = cachedPageCount.load(std::memory_order_acquire) != 0;
    }

    if (shouldFlush) {
        flushPageCaches();
        GCPageHeapLockGuard lock(pageHeapMutex);
        if (char* page = tryExistingArenasLocked()) {
            return page;
        }
    }

    GCArena* fresh = createArenaUnpublished();
    char* page = nullptr;
    {
        GCPageHeapLockGuard lock(pageHeapMutex);
        if (char* existing = tryExistingArenasLocked()) {
            page = existing;
        } else {
            GCArena* arena = publishArenaLocked(fresh);
            if (arena) {
                fresh = nullptr;
                page = arena->allocPages(pageCount, bestFit, zeroed, pageAlignment);
                if (page) {
                    totalAllocatedPages += pageCount;
                    recordPageDemandLocked();
                }
            } else if (reserveArena) {
                page = reserveArena->allocPages(pageCount, bestFit, zeroed, pageAlignment);
                if (page) {
                    reserveArena = nullptr;
                    totalAllocatedPages += pageCount;
                    recordPageDemandLocked();
                }
            }
        }
    }
    delete fresh;
    return page;
}

char*
GCHeap::allocPagesUpTo(
    size_t minPages,
    size_t maxPages,
    size_t& allocatedPages,
    bool* zeroed
) {
    allocatedPages = 0;
    if (!minPages || maxPages < minPages) {
        return nullptr;
    }
    if (minPages > kArenaPageCapacity) {
        char* page = allocPages(minPages, false, zeroed);
        if (page) {
            allocatedPages = minPages;
        }
        return page;
    }
    auto tryExistingArenasLocked = [&]() -> char* {
        size_t count = arenas.size();
        if (!count) {
            return nullptr;
        }
        size_t start = nextArenaSearch < count ? nextArenaSearch : 0;
        for (size_t step = 0; step < count; ++step) {
            size_t index = start + step;
            if (index >= count) {
                index -= count;
            }
            GCArena* candidate = arenas[index];
            if (candidate == reserveArena || candidate->dedicated) {
                continue;
            }
            char* page = candidate->allocPagesUpTo(minPages, maxPages, allocatedPages, zeroed);
            if (page) {
                nextArenaSearch = index;
                totalAllocatedPages += allocatedPages;
                recordPageDemandLocked();
                return page;
            }
        }
        return nullptr;
    };

    bool shouldFlush = false;
    {
        GCPageHeapLockGuard lock(pageHeapMutex);
        if (char* page = tryExistingArenasLocked()) {
            return page;
        }
        shouldFlush = cachedPageCount.load(std::memory_order_acquire) != 0;
    }

    if (shouldFlush) {
        flushPageCaches();
        GCPageHeapLockGuard lock(pageHeapMutex);
        if (char* page = tryExistingArenasLocked()) {
            return page;
        }
    }

    GCArena* fresh = createArenaUnpublished();
    char* page = nullptr;
    {
        GCPageHeapLockGuard lock(pageHeapMutex);
        if (char* existing = tryExistingArenasLocked()) {
            page = existing;
        } else {
            GCArena* arena = publishArenaLocked(fresh);
            if (arena) {
                fresh = nullptr;
                page = arena->allocPagesUpTo(minPages, maxPages, allocatedPages, zeroed);
                if (page) {
                    totalAllocatedPages += allocatedPages;
                    recordPageDemandLocked();
                }
            } else if (reserveArena) {
                page = reserveArena->allocPagesUpTo(
                    minPages, maxPages, allocatedPages, zeroed);
                if (page) {
                    reserveArena = nullptr;
                    totalAllocatedPages += allocatedPages;
                    recordPageDemandLocked();
                }
            }
        }
    }
    delete fresh;
    return page;
}

char*
GCHeap::allocSpanPages(size_t pageCount, size_t laneIndex, bool* zeroed) {
    if (!pageCount || pageCount > kMaxCachedSmallSpanPages) {
        return allocPages(pageCount, false, zeroed);
    }
    size_t heapGoal = brixGCRuntimeHeapGoal();
    size_t chunkPages = pageCount;
    if (heapGoal >= 8ull * 1024ull * 1024ull) {
        size_t scaled = heapGoal / (kPageSize * 512);
        chunkPages = std::max(pageCount, std::min<size_t>(kMaxPageCacheChunkPages, scaled));
    }
    if (chunkPages <= pageCount) {
        return allocPages(pageCount, false, zeroed);
    }

    GCPageCacheLane& lane = pageCacheLanes[laneIndex % kPageCacheLaneCount];
    {
        std::lock_guard<std::mutex> lock(lane.mutex);
        if (lane.remainingPages >= pageCount) {
            char* pages = lane.cursor;
            lane.cursor += pageCount * kPageSize;
            lane.remainingPages -= pageCount;
            if (zeroed) {
                *zeroed = lane.zeroed;
            }
            if (lane.remainingPages == 0) {
                lane.arena = nullptr;
                lane.cursor = nullptr;
            }
            cachedPageCount.fetch_sub(pageCount, std::memory_order_relaxed);
            return pages;
        }
    }

    bool chunkZeroed = false;
    size_t actualPages = 0;
    char* chunk = allocPagesUpTo(pageCount, chunkPages, actualPages, &chunkZeroed);
    if (!chunk) {
        return nullptr;
    }
    if (zeroed) {
        *zeroed = chunkZeroed;
    }
    size_t tailPages = actualPages > pageCount ? actualPages - pageCount : 0;
    if (!tailPages) {
        return chunk;
    }
    GCArena* chunkArena = findArena(chunk);
    char* tail = chunk + pageCount * kPageSize;
    GCArena* oldArena = nullptr;
    char* oldCursor = nullptr;
    size_t oldRemaining = 0;
    {
        std::lock_guard<std::mutex> lock(lane.mutex);
        oldArena = lane.arena;
        oldCursor = lane.cursor;
        oldRemaining = lane.remainingPages;
        lane.arena = chunkArena;
        lane.cursor = tail;
        lane.remainingPages = tailPages;
        lane.zeroed = chunkZeroed;
        if (tailPages > oldRemaining) {
            cachedPageCount.fetch_add(tailPages - oldRemaining, std::memory_order_relaxed);
        } else if (oldRemaining > tailPages) {
            cachedPageCount.fetch_sub(oldRemaining - tailPages, std::memory_order_relaxed);
        }
    }
    if (oldRemaining && oldArena && oldCursor) {
        GCPageHeapLockGuard pageHeapLock(pageHeapMutex);
        freeArenaPagesLocked(oldArena, oldCursor, oldRemaining);
    }
    return chunk;
}

void
GCHeap::flushPageCaches() {
    if (cachedPageCount.load(std::memory_order_acquire) == 0) {
        return;
    }
    struct CachedRun {
        GCArena* arena;
        char* cursor;
        size_t pages;
    };
    CachedRun drained[kPageCacheLaneCount];
    size_t drainedCount = 0;
    for (size_t index = 0; index < kPageCacheLaneCount; ++index) {
        GCPageCacheLane& lane = pageCacheLanes[index];
        std::lock_guard<std::mutex> lock(lane.mutex);
        if (lane.remainingPages && lane.arena && lane.cursor) {
            size_t pages = lane.remainingPages;
            drained[drainedCount++] = CachedRun {
                lane.arena,
                lane.cursor,
                pages
            };
            lane.arena = nullptr;
            lane.cursor = nullptr;
            lane.remainingPages = 0;
            lane.zeroed = false;
            cachedPageCount.fetch_sub(pages, std::memory_order_relaxed);
        }
    }
    if (drainedCount) {
        GCPageHeapLockGuard pageHeapLock(pageHeapMutex);
        for (size_t index = 0; index < drainedCount; ++index) {
            freeArenaPagesLocked(
                drained[index].arena,
                drained[index].cursor,
                drained[index].pages);
        }
    }
}

void
GCHeap::trackSpan(GCSpan* span, size_t shardIndex) {
    size_t shardId = shardIndex % kSpanTrackShardCount;
    GCSpanTrackShard& shard = spanTrackShards[shardId];
    GCStoreLockGuard lock(shard.mutex);
    span->heapSpanShard = shardId;
    span->heapSpanIndex = shard.spans.size();
    shard.spans.push_back(span);
}

void
GCHeap::untrackSpan(GCSpan* span) {
    size_t shardId = span->heapSpanShard;
    if (shardId >= kSpanTrackShardCount) {
        abortGC("GC span shard out of range");
    }
    GCSpanTrackShard& shard = spanTrackShards[shardId];
    GCStoreLockGuard lock(shard.mutex);
    size_t index = span->heapSpanIndex;
    if (index >= shard.spans.size() || shard.spans[index] != span) {
        abortGC("GC span not tracked");
    }
    GCSpan* moved = shard.spans.back();
    shard.spans[index] = moved;
    moved->heapSpanIndex = index;
    shard.spans.pop_back();
    span->heapSpanIndex = kInvalidHeapSpanIndex;
}

void
GCHeap::snapshotAllSpans(std::vector<GCSpan*>& out) {
    out.clear();
    for (size_t shardIndex = 0; shardIndex < kSpanTrackShardCount; ++shardIndex) {
        GCSpanTrackShard& shard = spanTrackShards[shardIndex];
        GCStoreLockGuard lock(shard.mutex);
        out.insert(out.end(), shard.spans.begin(), shard.spans.end());
    }
}

GCSpan*
GCHeap::createSpan(SizeClass sizeClass, size_t laneIndex) {
    if (laneIndex == kInheritStoreLane) {
        laneIndex = currentStoreLane();
    }
    size_t pageCount = sizeClassPageCount(sizeClass.index);
    bool zeroed = false;
    char* pages = allocSpanPages(pageCount, laneIndex, &zeroed);
    if (!pages) {
        return nullptr;
    }
    GCArena* arena = findArena(pages);
    GCSpan* span = constructGCSpan(arena, pages, pageCount, sizeClass);
    if (!span) {
        GCPageHeapLockGuard pageHeapLock(pageHeapMutex);
        freeArenaPagesLocked(arena, pages, pageCount);
        return nullptr;
    }
    if (zeroed) {
        span->needsZero.store(false, std::memory_order_relaxed);
    }
    arena->registerSpan(span);
    trackSpan(span, laneIndex);
    brixGCRuntimeRecordSpanAllocation();
    spanStores[sizeClass.index]->registerSpan(span);
    return span;
}

GCSpan*
GCHeap::createLargeSpanUnpublished(SizeClass sizeClass) {
    size_t pageCount = largeSpanPageCount(sizeClass.size);
    size_t pageAlignment = (sizeClass.size % kPageAlignedBufferSize) == 0
        ? kPageAlignedBufferPages
        : 1;
    bool zeroed = false;
    char* pages = allocPages(pageCount, true, &zeroed, pageAlignment);
    if (!pages) {
        return nullptr;
    }
    GCArena* arena = findArena(pages);
    GCSpan* span = constructGCSpan(arena, pages, pageCount, sizeClass);
    if (!span) {
        {
            GCPageHeapLockGuard pageHeapLock(pageHeapMutex);
            freeArenaPagesLocked(arena, pages, pageCount);
        }
        unmapRetiredArenaMemory();
        return nullptr;
    }
    if (zeroed) {
        span->needsZero.store(false, std::memory_order_relaxed);
    }
    return span;
}

void
GCHeap::publishLargeSpan(GCSpan* span) {
    if (!span || !span->sizeClass.isLarge()) {
        abortGC("GC invalid large span publication");
    }
    if (span->isEmpty() || span->listOwner.load(std::memory_order_acquire)) {
        abortGC("GC invalid large span state");
    }
    span->arena->registerSpan(span);
    trackSpan(span, currentStoreLane());
    GCStoreLockGuard largeLock(largeSpanMutex);
    brixGCRuntimeRecordSpanAllocation();
    largeSpans.push(span);
    try {
        span->sweepRegistryIndex = largeSweepSpans.size();
        largeSweepSpans.push_back(span);
    } catch (...) {
        span->sweepRegistryIndex = kInvalidSweepRegistryIndex;
        abortGC("GC large sweep registry allocation failed");
    }
    largeSweepSpanCount.store(largeSweepSpans.size(), std::memory_order_release);
}

void
GCHeap::releaseLargeSpanUnpublished(GCSpan* span) {
    if (!span) {
        return;
    }
    {
        GCPageHeapLockGuard pageHeapLock(pageHeapMutex);
        freeArenaPagesLocked(span->arena, span->memory, span->pageCount);
    }
    unmapRetiredArenaMemory();
    destroyGCSpan(span);
}

GCSpan*
GCHeap::findLargeSpanForAllocationLocked(SizeClass sizeClass) {
    GCSpan* best = nullptr;
    void* large = largeSpans.head;
    while (large) {
        GCSpan* span = static_cast<GCSpan*>(large);
        large = span->listNext;
        if (span->sizeClass.size != sizeClass.size || !span->canAllocateNow()) {
            continue;
        }
        unsigned char reuse = span->rawReuseState;
        bool canReuse = reuse == kSpanReuseNew || reuse == kSpanReuseActive ||
            reuse == kSpanReuseSwept || reuse == kSpanReuseReset;
        if (canReuse && !span->isFull()) {
            // Exact slot geometry is required, then highest occupancy is the best fit: it
            // consumes the least remaining capacity and packs survivors before sparse spans.
            if (!best || span->usedObjects() > best->usedObjects()) {
                best = span;
            }
        }
    }
    return best;
}

bool
GCHeap::sweepOneLargeClaimable() {
    if (publicCollectorPhase() != kPhaseSweep) {
        return false;
    }
    return sweepLargeSpansStep(1) != 0;
}

char*
GCHeap::allocObject(
    SizeClass sizeClass,
    size_t objectSize,
    void* descriptor,
    bool allocateBlack
) {
    if (!sizeClass.isLarge()) {
        GCSpanStore* store = spanStores[sizeClass.index];
        return store ? store->allocObject(objectSize, descriptor, allocateBlack) : nullptr;
    }

    char* pointer = nullptr;
    {
        GCStoreLockGuard lock(largeSpanMutex);
        GCSpan* span = findLargeSpanForAllocationLocked(sizeClass);
        if (span) {
            pointer = span->allocNext(objectSize, descriptor, allocateBlack);
            if (!pointer && !span->isFull() && span->canAllocateNow()) {
                abortGC("GC large object allocation failed");
            }
        }
    }
    if (pointer) {
        return pointer;
    }

    if (sweepOneLargeClaimable()) {
        GCStoreLockGuard lock(largeSpanMutex);
        GCSpan* swept = findLargeSpanForAllocationLocked(sizeClass);
        if (swept) {
            pointer = swept->allocNext(objectSize, descriptor, allocateBlack);
        }
    }
    if (pointer) {
        return pointer;
    }

    GCSpan* span = createLargeSpanUnpublished(sizeClass);
    if (!span) {
        return nullptr;
    }
    pointer = span->allocNext(objectSize, descriptor, allocateBlack);
    if (!pointer) {
        releaseLargeSpanUnpublished(span);
        return nullptr;
    }
    publishLargeSpan(span);
    return pointer;
}

size_t
GCHeap::allocBatch(
    SizeClass sizeClass,
    size_t objectSize,
    void* descriptor,
    size_t preferredCount,
    char*& pointer,
    bool allocateBlack
) {
    if (!sizeClass.isLarge()) {
        GCSpanStore* store = spanStores[sizeClass.index];
        return store
            ? store->allocBatch(
                objectSize, descriptor, preferredCount, pointer, allocateBlack)
            : 0;
    }

    if (!preferredCount) {
        pointer = nullptr;
        return 0;
    }
    size_t count = 0;
    {
        GCStoreLockGuard lock(largeSpanMutex);
        GCSpan* span = findLargeSpanForAllocationLocked(sizeClass);
        if (span) {
            count = span->allocBatch(
                objectSize, descriptor, preferredCount, pointer, allocateBlack);
            if (!count && !span->isFull() && span->canAllocateNow()) {
                abortGC("GC large batch allocation failed");
            }
        }
    }
    if (count) {
        return count;
    }

    if (sweepOneLargeClaimable()) {
        GCStoreLockGuard lock(largeSpanMutex);
        GCSpan* swept = findLargeSpanForAllocationLocked(sizeClass);
        if (swept) {
            count = swept->allocBatch(
                objectSize, descriptor, preferredCount, pointer, allocateBlack);
        }
    }
    if (count) {
        return count;
    }

    GCSpan* span = createLargeSpanUnpublished(sizeClass);
    if (!span) {
        pointer = nullptr;
        return 0;
    }
    count = span->allocBatch(
        objectSize, descriptor, preferredCount, pointer, allocateBlack);
    if (!count) {
        releaseLargeSpanUnpublished(span);
        pointer = nullptr;
        return 0;
    }
    publishLargeSpan(span);
    return count;
}

bool
GCHeap::releaseBatch(char* cursor, char* limit, size_t slotSize) {
    SizeClass sizeClass = sizeClassForSize(slotSize);
    if (!sizeClass.isLarge()) {
        GCSpanStore* store = spanStores[sizeClass.index];
        return store && store->releaseBatch(cursor, limit, slotSize);
    }

    GCStoreLockGuard lock(largeSpanMutex);
    GCSpan* span = pointerToSpan(cursor);
    if (!span || !span->sizeClass.isLarge()) {
        return false;
    }
    size_t released = span->releaseBatch(cursor, limit, slotSize);
    if (!released) {
        return false;
    }
    brixGCRuntimeRecordBatchRelease(released, slotSize);
    brixGCRuntimeRecordSweep(released, released * slotSize);
    return true;
}

bool
GCHeap::discardBatch(char* cursor, char* limit, size_t slotSize, size_t generation) {
    if (!cursor || !limit || !slotSize || limit <= cursor) {
        return false;
    }
    size_t byteCount = static_cast<size_t>(limit - cursor);
    if (byteCount % slotSize != 0) {
        return false;
    }
    SizeClass sizeClass = sizeClassForSize(slotSize);
    if (!sizeClass.isLarge()) {
        GCSpanStore* store = spanStores[sizeClass.index];
        return store && store->discardBatch(cursor, limit, slotSize, generation);
    }

    GCStoreLockGuard lock(largeSpanMutex);
    GCSpan* span = pointerToSpan(cursor);
    if (span && span->sizeClass.isLarge() && span->sweepGeneration() == generation) {
        size_t released = span->discardBatch(cursor, limit, slotSize);
        if (released) {
            brixGCRuntimeRecordSweep(released, released * slotSize);
        }
    }
    brixGCRuntimeRecordBatchDiscard(byteCount / slotSize, slotSize);
    return true;
}

bool
GCHeap::verifyLifecycle() {
    for (GCSpanStore* store : spanStores) {
        if (!store || !store->verifyLifecycle()) {
            return false;
        }
    }
    GCStoreLockGuard lock(largeSpanMutex);
    return largeSpans.verifyLinks();
}

void
GCHeap::freeSpan(GCSpan* span) {
    if (!span) {
        return;
    }
    if (!span->queueForRetirement()) {
        return;
    }
    // Publish the pending count before the intrusive stack link. A coordinator that observes
    // the count and starts a handshake then waits for this mutator to finish the release-CAS.
    retiredSpanQueueCount.fetch_add(1, std::memory_order_relaxed);
    GCSpan* head = retiredSpanHead.load(std::memory_order_relaxed);
    do {
        span->retirementNext = head;
    } while (!retiredSpanHead.compare_exchange_weak(
        head,
        span,
        std::memory_order_release,
        std::memory_order_relaxed));
}

void
GCHeap::unregisterRetiringSpan(GCSpan* span) {
    if (!span) {
        return;
    }
    if (!span->sizeClass.isLarge()) {
        spanStores[span->sizeClass.index]->retireSpan(span);
        return;
    }
    GCStoreLockGuard lock(largeSpanMutex);
    size_t index = span->sweepRegistryIndex;
    if (index == kInvalidSweepRegistryIndex ||
            index >= largeSweepSpans.size() || largeSweepSpans[index] != span) {
        abortGC("GC retiring large span missing from sweep registry");
    }
    size_t lastIndex = largeSweepSpans.size() - 1;
    if (index != lastIndex) {
        GCSpan* moved = largeSweepSpans.back();
        if (!moved) {
            abortGC("GC large sweep registry compaction selected a tombstone");
        }
        largeSweepSpans[index] = moved;
        moved->sweepRegistryIndex = index;
    }
    largeSweepSpans.pop_back();
    span->sweepRegistryIndex = kInvalidSweepRegistryIndex;
    size_t compactedSize = largeSweepSpans.size();
    largeSweepSpanCount.store(compactedSize, std::memory_order_release);
    // The quiescent retirement drain has cleared current-generation debt. Clamp the completed
    // traversal; a moved span skipped or revisited by a stale ordinal is generation/CAS-safe.
    largeSweepLimit.store(
        std::min(largeSweepLimit.load(std::memory_order_relaxed), compactedSize),
        std::memory_order_relaxed);
    largeSweepCursor.store(
        std::min(largeSweepCursor.load(std::memory_order_relaxed), compactedSize),
        std::memory_order_relaxed);
}

void
GCHeap::retireQueuedSpansAtSafepoint(
    std::vector<GCSpan*>& spansToDestroy,
    std::vector<GCArena*>& arenasToDestroy
) {
    {
        GCPageHeapLockGuard pageHeapLock(pageHeapMutex);
        arenasToDestroy.insert(
            arenasToDestroy.end(),
            retiredArenas.begin(),
            retiredArenas.end());
        retiredArenas.clear();
    }
    while (retiredSpanQueueCount.load(std::memory_order_acquire) != 0) {
        GCSpan* spans = retiredSpanHead.exchange(nullptr, std::memory_order_acq_rel);
        if (!spans) {
            abortGC("GC deferred span queue publication incomplete at safepoint");
        }
        size_t batchStart = spansToDestroy.size();
        while (spans) {
            GCSpan* span = spans;
            spans = span->retirementNext;
            span->retirementNext = nullptr;
            if (!span->isEmpty() || span->listOwner.load(std::memory_order_acquire)) {
                abortGC("GC invalid deferred span retirement state");
            }
            unregisterRetiringSpan(span);
            untrackSpan(span);
            spansToDestroy.push_back(span);
        }
        {
            GCPageHeapLockGuard pageHeapLock(pageHeapMutex);
            for (size_t index = batchStart; index < spansToDestroy.size(); ++index) {
                GCSpan* span = spansToDestroy[index];
                span->arena->unregisterSpan(span);
                freeArenaPagesLocked(span->arena, span->memory, span->pageCount);
            }
        }
        size_t batchCount = spansToDestroy.size() - batchStart;
        for (size_t index = batchStart; index < spansToDestroy.size(); ++index) {
            if (!spansToDestroy[index]->markRetired()) {
                abortGC("GC deferred span retired more than once");
            }
        }
        retiredSpanQueueCount.fetch_sub(batchCount, std::memory_order_relaxed);
        retiredSpanDestroyCount.fetch_add(batchCount, std::memory_order_relaxed);
    }
}

void
GCHeap::finishRetiredSpanDestruction(
    std::vector<GCSpan*>& spansToDestroy,
    std::vector<GCArena*>& arenasToDestroy
) {
    bool retiredAny = !spansToDestroy.empty();
    if (retiredAny) {
        destroyGCSpansBatch(spansToDestroy.data(), spansToDestroy.size());
    }
    spansToDestroy.clear();
    if (retiredAny) {
        flushPageCaches();
    }
    for (GCArena* arena : arenasToDestroy) {
        delete arena;
    }
    arenasToDestroy.clear();
}

size_t
GCHeap::pendingRetiredSpanCount() const {
    return retiredSpanQueueCount.load(std::memory_order_acquire);
}

size_t
GCHeap::destroyedRetiredSpanCount() const {
    return retiredSpanDestroyCount.load(std::memory_order_acquire);
}

void
GCHeap::resetIncrementalSweepCursors() {
    for (GCSpanStore* store : spanStores) {
        store->resetSweepCursor();
    }
    sweepStoreIndex.store(0, std::memory_order_relaxed);
    resetLargeSweepCursor();
}

void
GCHeap::resetLargeSweepCursor() {
    size_t limit = largeSweepSpanCount.load(std::memory_order_acquire);
    largeSweepCursor.store(0, std::memory_order_relaxed);
    largeSweepLimit.store(limit, std::memory_order_relaxed);
    largeSweepCursorGen.store(currentSweepGen(), std::memory_order_release);
}

void
GCHeap::revisitSweepStore(size_t index) {
    size_t current = sweepStoreIndex.load(std::memory_order_relaxed);
    while (index < current &&
            !sweepStoreIndex.compare_exchange_weak(
                current,
                index,
                std::memory_order_relaxed,
                std::memory_order_relaxed)) {
    }
}

size_t
GCHeap::sweepLargeSpansStep(size_t budget) {
    if (!budget) {
        return 0;
    }
    uint32_t heapGeneration = currentSweepGen();
    if (largeSweepCursorGen.load(std::memory_order_acquire) != heapGeneration) {
        resetLargeSweepCursor();
    }
    size_t sweptPages = 0;
    size_t limit = largeSweepLimit.load(std::memory_order_acquire);
    while (sweptPages < budget) {
        if (largeSweepCursor.load(std::memory_order_acquire) >= limit) {
            break;
        }
        size_t index = largeSweepCursor.fetch_add(1, std::memory_order_acq_rel);
        if (index >= limit) {
            break;
        }
        GCSpan* span = nullptr;
        {
            GCStoreLockGuard lock(largeSpanMutex);
            if (index < largeSweepSpans.size()) {
                span = largeSweepSpans[index];
            }
            if (!span || !span->tryClaimSweep()) {
                span = nullptr;
            }
        }
        if (!span) {
            continue;
        }
        size_t pages = span->pageCount;
        span->sweepClaimed();
        {
            GCStoreLockGuard lock(largeSpanMutex);
            if (span->isRetirementActive()) {
                largeSpans.remove(span);
                if (span->isEmpty()) {
                    freeSpan(span);
                } else {
                    largeSpans.push(span);
                }
            }
        }
        sweptPages += pages;
    }
    return sweptPages;
}

void
GCHeap::sweepAll() {
    for (GCSpanStore* store : spanStores) {
        store->sweep();
    }
    resetLargeSweepCursor();
    while (largeSweepCursor.load(std::memory_order_acquire) <
            largeSweepLimit.load(std::memory_order_acquire)) {
        sweepLargeSpansStep(std::numeric_limits<size_t>::max());
    }
}

size_t
GCHeap::sweepIncrementalStep(size_t workLimit) {
    size_t remaining = workLimit;
    size_t inspected = 0;

    while (remaining != 0) {
        size_t storeIndex = sweepStoreIndex.load(std::memory_order_relaxed);
        if (storeIndex >= kSizeClassesCount) {
            break;
        }
        GCSpanStore* store = spanStores[storeIndex];
        size_t storeWork = store->sweepStep(remaining);
        inspected += storeWork;
        remaining = storeWork < remaining ? remaining - storeWork : 0;
        if (store->sweepComplete()) {
            size_t expected = storeIndex;
            sweepStoreIndex.compare_exchange_strong(
                expected,
                storeIndex + 1,
                std::memory_order_relaxed,
                std::memory_order_relaxed);
        } else if (storeWork == 0) {
            remaining = 0;
        }
    }

    size_t largeBudget = std::min(workLimit, kLazySweepLargeSpanBudget);
    size_t largePages = sweepLargeSpansStep(largeBudget);
    return inspected + largePages;
}

bool
GCHeap::incrementalSweepComplete() {
    while (true) {
        size_t storeIndex = sweepStoreIndex.load(std::memory_order_relaxed);
        if (storeIndex >= kSizeClassesCount) {
            break;
        }
        GCSpanStore* store = spanStores[storeIndex];
        if (!store->sweepComplete() && store->hasSweepDebt()) {
            return false;
        }
        size_t expected = storeIndex;
        sweepStoreIndex.compare_exchange_strong(
            expected,
            storeIndex + 1,
            std::memory_order_relaxed,
            std::memory_order_relaxed);
    }
    for (GCSpanStore* store : spanStores) {
        if (store->hasSweepDebt()) {
            return false;
        }
    }
    return !hasLargeSpanSweepDebt() &&
        largeSweepCursorGen.load(std::memory_order_acquire) == currentSweepGen() &&
        largeSweepCursor.load(std::memory_order_acquire) >=
            largeSweepLimit.load(std::memory_order_acquire);
}

void
GCHeap::releaseEmptySpansForScavenge() {
    for (GCSpanStore* store : spanStores) {
        store->releaseEmptySpansForScavenge();
    }
}

size_t
GCHeap::scavengeStep(
    size_t pageBudget,
    bool releaseArenas,
    bool respectRetentionTarget
) {
    if (!pageBudget) {
        return 0;
    }
    flushPageCaches();
    size_t released = 0;
    size_t remaining = pageBudget;
    size_t arenaCount = 0;
    size_t start = 0;
    {
        GCPageHeapLockGuard lock(pageHeapMutex);
        size_t committed = 0;
        size_t reclaimable = 0;
        for (GCArena* arena : arenas) {
            if (!arena) {
                continue;
            }
            committed += arena->committedPageCount;
            reclaimable += arena->dirtyPageCount();
        }
        updatePeakDemandLocked();
        size_t retention = respectRetentionTarget ? retentionTargetPagesLocked() : 0;
        size_t excess = committed > retention ? committed - retention : 0;
        size_t allowed = respectRetentionTarget ? std::min(reclaimable, excess) : reclaimable;
        remaining = std::min(remaining, allowed);
        remaining -= remaining % scavengeUnitPages();
        arenaCount = arenas.size();
        start = nextArenaSearch < arenaCount ? nextArenaSearch : 0;
    }
    for (size_t step = 0; step < arenaCount && remaining != 0; ++step) {
        size_t arenaReleased = 0;
        {
            GCPageHeapLockGuard lock(pageHeapMutex);
            if (arenas.empty()) {
                break;
            }
            size_t index = (start + step) % arenas.size();
            GCArena* arena = arenas[index];
            nextArenaSearch = index;
            arenaReleased = arena ? arena->scavengeFreePages(remaining) : 0;
        }
        released += arenaReleased;
        remaining = arenaReleased < remaining ? remaining - arenaReleased : 0;
    }
    if (releaseArenas) {
        releaseEmptyArenas(kScavengeEmptyArenaReleaseBudget);
    }
    return released;
}

size_t
GCHeap::scavengeDebtPageCount(bool respectRetentionTarget) {
    flushPageCaches();
    GCPageHeapLockGuard lock(pageHeapMutex);
    updatePeakDemandLocked();
    size_t committed = 0;
    size_t reclaimable = 0;
    for (GCArena* arena : arenas) {
        if (!arena) {
            continue;
        }
        committed += arena->committedPageCount;
        reclaimable += arena->dirtyPageCount();
    }
    if (!respectRetentionTarget) {
        return reclaimable;
    }
    size_t retention = retentionTargetPagesLocked();
    size_t excess = committed > retention ? committed - retention : 0;
    size_t debt = std::min(reclaimable, excess);
    return debt - debt % scavengeUnitPages();
}

GCPageStats
GCHeap::pageStats() {
    flushPageCaches();
    GCPageHeapLockGuard lock(pageHeapMutex);
    GCPageStats stats;
    for (GCArena* arena : arenas) {
        if (!arena) {
            continue;
        }
        stats.committedPages += arena->committedPageCount;
        stats.allocatedPages += arena->allocatedPageCount;
        stats.freeCommittedPages += arena->dirtyPageCount();
        size_t run = 0;
        for (size_t page = 0; page <= arena->pageCapacity; ++page) {
            if (page < arena->pageCapacity &&
                    arena->committedBitmap.get(page) &&
                    !arena->pageBitmap.get(page) &&
                    !arena->spanForPage(page)) {
                ++run;
                continue;
            }
            if (run) {
                ++stats.freeCommittedRuns;
                stats.largestFreeCommittedRun = std::max(stats.largestFreeCommittedRun, run);
                run = 0;
            }
        }
    }
    stats.peakDemandPages = std::max(
        peakDemandPagesEWMA.load(std::memory_order_acquire),
        demandHighWaterPages.load(std::memory_order_acquire));
    stats.retentionPages = retentionTargetPagesLocked();
    size_t excess = stats.committedPages > stats.retentionPages
        ? stats.committedPages - stats.retentionPages
        : 0;
    stats.debtPages = std::min(stats.freeCommittedPages, excess);
    stats.debtPages -= stats.debtPages % scavengeUnitPages();
    return stats;
}

size_t
GCHeap::releaseEmptyArenas(size_t budget) {
    flushPageCaches();
    size_t released = 0;
    GCPageHeapLockGuard lock(pageHeapMutex);
    size_t index = 0;
    while (index < arenas.size() && released < budget) {
        GCArena* arena = arenas[index];
        if (arena == reserveArena) {
            ++index;
            continue;
        }
        if (arena->canReleaseAfterCycle(
                brixGCRuntimeCurrentCycleId(),
                kScavengeArenaHoldDownCycles)) {
            if (!arena->unpublishAddressIndex()) {
                abortGC("GC empty arena address-index unpublication failed");
            }
            arenas[index] = arenas.back();
            arenas.pop_back();
            // The caller holds the sweep/scavenge handshake. Destruction occurs in the second
            // quiescent drain after the release-clear has made new lookups fail.
            retiredArenas.push_back(arena);
            ++released;
        } else {
            ++index;
        }
    }
    if (arenas.empty() || nextArenaSearch >= arenas.size()) {
        nextArenaSearch = 0;
    }
    return released;
}

size_t
GCHeap::committedPageCount() {
    flushPageCaches();
    GCPageHeapLockGuard lock(pageHeapMutex);
    size_t count = 0;
    for (GCArena* arena : arenas) {
        count += arena->committedPageCount;
    }
    return count;
}

size_t
GCHeap::decommittedPageCount() {
    flushPageCaches();
    GCPageHeapLockGuard lock(pageHeapMutex);
    size_t count = 0;
    for (GCArena* arena : arenas) {
        count += arena->decommittedPageCount;
    }
    return count;
}

size_t
GCHeap::dirtyPageCount() {
    flushPageCaches();
    GCPageHeapLockGuard lock(pageHeapMutex);
    size_t count = 0;
    for (GCArena* arena : arenas) {
        count += arena->dirtyPageCount();
    }
    return count;
}

size_t
GCHeap::freePageCount() {
    flushPageCaches();
    GCPageHeapLockGuard lock(pageHeapMutex);
    size_t count = 0;
    for (GCArena* arena : arenas) {
        count += arena->pageCapacity - arena->allocatedPageCount;
    }
    return count;
}

size_t
GCHeap::reservedArenaBytes() {
    GCPageHeapLockGuard lock(pageHeapMutex);
    size_t bytes = 0;
    for (GCArena* arena : arenas) {
        bytes += arena->reservationSize;
    }
    return bytes;
}

size_t
GCHeap::largeSpanFragmentationBytes() {
    GCStoreLockGuard lock(largeSpanMutex);
    size_t bytes = 0;
    void* large = largeSpans.head;
    while (large) {
        GCSpan* span = static_cast<GCSpan*>(large);
        size_t used = span->usedObjects() * span->sizeClass.size;
        size_t capacity = span->pageCount * kPageSize;
        if (capacity > used) {
            bytes += capacity - used;
        }
        large = span->listNext;
    }
    return bytes;
}

size_t
GCHeap::sizeClassFragmentationBytes(size_t index) {
    return index < kSizeClassesCount
        ? spanStores[index]->fragmentationBytes()
        : 0;
}

size_t
GCHeap::sizeClassOccupancyBucketCount(size_t index, size_t bucket) {
    return index < kSizeClassesCount
        ? spanStores[index]->occupancyBucketCount(bucket)
        : 0;
}

size_t
GCHeap::fragmentationBytes() {
    size_t bytes = largeSpanFragmentationBytes();
    for (size_t index = 0; index < kSizeClassesCount; ++index) {
        bytes += sizeClassFragmentationBytes(index);
    }
    return bytes;
}

size_t
GCHeap::sizeClassSweepDebt(size_t index) {
    if (index >= kSizeClassesCount) {
        return 0;
    }
    return spanStores[index]->sweepDebt();
}

size_t
GCHeap::largeSpanSweepDebt() {
    GCStoreLockGuard lock(largeSpanMutex);
    size_t debtPages = 0;
    for (GCSpan* span : largeSweepSpans) {
        if (span && span->isRetirementActive() && span->needsSweepNow()) {
            debtPages += span->pageCount;
        }
    }
    return debtPages;
}

bool
GCHeap::hasLargeSpanSweepDebt() {
    GCStoreLockGuard lock(largeSpanMutex);
    for (GCSpan* span : largeSweepSpans) {
        if (span && span->isRetirementActive() && span->needsSweepNow()) {
            return true;
        }
    }
    return false;
}

bool
GCHeap::hasSweepDebt() {
    size_t start = sweepStoreIndex.load(std::memory_order_relaxed);
    if (start >= kSizeClassesCount) {
        start = 0;
    }
    for (size_t offset = 0; offset < kSizeClassesCount; ++offset) {
        size_t index = start + offset;
        if (index >= kSizeClassesCount) {
            index -= kSizeClassesCount;
        }
        if (spanStores[index]->hasSweepDebt()) {
            return true;
        }
    }
    return hasLargeSpanSweepDebt();
}

} // namespace BxGC
