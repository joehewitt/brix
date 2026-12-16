#include "BxGCHeap.h"
#include "BxGCLockOrder.h"

#include <cstdlib>
#include <new>

namespace BxGC {

namespace {

std::atomic<size_t> gNextStoreLane {0};
thread_local size_t tStoreLane = kInheritStoreLane;

void
publishPartialCount(GCSpanStoreLane& lane) {
    lane.partialCount.store(lane.partialSpans.length, std::memory_order_relaxed);
}

void
pushLocked(GCSpanStoreLane& lane, GCSpan* span) {
    if (span->isFull()) {
        lane.fullSpans.push(span);
    } else {
        lane.partialSpans.push(span);
        publishPartialCount(lane);
    }
}

} // namespace

size_t
currentStoreLane() {
    if (tStoreLane == kInheritStoreLane) {
        tStoreLane = gNextStoreLane.fetch_add(1, std::memory_order_relaxed) % kSpanStoreLaneCount;
    }
    return tStoreLane;
}

GCSpanStore::GCSpanStore(SizeClass sizeClass)
    : sizeClass(sizeClass) {
    for (std::atomic<GCSpanSweepChunk*>& chunk : sweepChunks) {
        chunk.store(nullptr, std::memory_order_relaxed);
    }
    void* memory = nullptr;
    if (posix_memalign(
            &memory,
            alignof(GCSpanStoreLane),
            sizeof(GCSpanStoreLane) * kSpanStoreLaneCount) != 0) {
        abortGC("GC span-store lane allocation failed");
    }
    lanes = static_cast<GCSpanStoreLane*>(memory);
    for (size_t index = 0; index < kSpanStoreLaneCount; ++index) {
        new (&lanes[index]) GCSpanStoreLane();
    }
}

GCSpan*
GCSpanStore::sweepSpanAt(size_t index) const {
    size_t chunkIndex = index >> kSweepRegistryChunkShift;
    if (chunkIndex >= kSweepRegistryMaxChunks) {
        return nullptr;
    }
    GCSpanSweepChunk* chunk = sweepChunks[chunkIndex].load(std::memory_order_acquire);
    if (!chunk) {
        return nullptr;
    }
    return chunk->entries[index & kSweepRegistryChunkMask].load(std::memory_order_acquire);
}

void
GCSpanStore::setSweepSpanLocked(size_t index, GCSpan* span) {
    size_t chunkIndex = index >> kSweepRegistryChunkShift;
    if (chunkIndex >= kSweepRegistryMaxChunks) {
        abortGC("GC sweep registry capacity exceeded");
    }
    GCSpanSweepChunk* chunk = sweepChunks[chunkIndex].load(std::memory_order_relaxed);
    if (!chunk) {
        chunk = new (std::nothrow) GCSpanSweepChunk();
        if (!chunk) {
            abortGC("GC sweep registry chunk allocation failed");
        }
        sweepChunks[chunkIndex].store(chunk, std::memory_order_release);
    }
    chunk->entries[index & kSweepRegistryChunkMask].store(span, std::memory_order_release);
}

void
GCSpanStore::registerSpan(GCSpan* span) {
    if (!span) {
        return;
    }
    if (span->sweepRegistryIndex != kInvalidSweepRegistryIndex) {
        size_t index = span->sweepRegistryIndex;
        if (index >= sweepSpanCount.load(std::memory_order_acquire) ||
                sweepSpanAt(index) != span) {
            abortGC("GC span sweep-registry ordinal mismatch");
        }
        return;
    }
    size_t index = sweepSpanCount.fetch_add(1, std::memory_order_acq_rel);
    size_t chunkIndex = index >> kSweepRegistryChunkShift;
    if (chunkIndex >= kSweepRegistryMaxChunks) {
        abortGC("GC sweep registry capacity exceeded");
    }
    GCSpanSweepChunk* chunk = sweepChunks[chunkIndex].load(std::memory_order_acquire);
    if (!chunk) {
        GCStoreLockGuard lock(registryMutex);
        chunk = sweepChunks[chunkIndex].load(std::memory_order_relaxed);
        if (!chunk) {
            chunk = new (std::nothrow) GCSpanSweepChunk();
            if (!chunk) {
                abortGC("GC sweep registry chunk allocation failed");
            }
            sweepChunks[chunkIndex].store(chunk, std::memory_order_release);
        }
    }
    span->sweepRegistryIndex = index;
    chunk->entries[index & kSweepRegistryChunkMask].store(span, std::memory_order_release);
}

GCSpanStoreLane&
GCSpanStore::lockSpanLane(GCSpan* span, size_t targetLane, GCStoreLockPair& locks) {
    while (true) {
        size_t index = span->storeLane.load(std::memory_order_acquire);
        if (targetLane == kInheritStoreLane || targetLane == index) {
            locks.lock(lanes[index].mutex);
        } else {
            locks.lock(
                lanes[std::min(index, targetLane)].mutex,
                lanes[std::max(index, targetLane)].mutex);
        }
        if (span->storeLane.load(std::memory_order_relaxed) == index) {
            return lanes[index];
        }
        locks.unlock();
    }
}

GCSpan*
GCSpanStore::selectPartialLocked(GCSpanStoreLane& lane, bool packingOnly) {
    GCSpan* highest = nullptr;
    GCSpan* lowest = nullptr;
    void* cursor = lane.partialSpans.head;
    size_t inspected = 0;
    while (cursor && inspected < kPartialSpanScanBudget) {
        GCSpan* span = static_cast<GCSpan*>(cursor);
        cursor = span->listNext;
        ++inspected;
        if (!span->canAllocateNow()) {
            lane.partialSpans.remove(span);
            lane.partialSpans.push(span);
            continue;
        }
        if (!span->isRetirementActive() || span->isFull()) {
            continue;
        }
        size_t spanUsed = span->usedObjects();
        if (!lowest || spanUsed < lowest->usedObjects()) {
            lowest = span;
        }
        bool packed = span->objectsCapacity != 0 &&
            spanUsed * 100 >=
                span->objectsCapacity * kSpanPackingOccupancyPercent;
        if (packed && (!highest || spanUsed > highest->usedObjects())) {
            highest = span;
        }
    }
    return highest ? highest : (packingOnly ? nullptr : lowest);
}

void
GCSpanStore::rehomeSweptSpan(GCSpan* span, size_t targetLane) {
    if (!span) {
        return;
    }
    bool empty = span->isEmpty();
    bool full = !empty && span->isFull();
    size_t effectiveTarget = (empty || full) ? kInheritStoreLane : targetLane;
    if (!empty && effectiveTarget == kInheritStoreLane) {
        size_t index = span->storeLane.load(std::memory_order_acquire);
        void* expectedOwner = full
            ? static_cast<void*>(&lanes[index].fullSpans)
            : static_cast<void*>(&lanes[index].partialSpans);
        if (span->listOwner.load(std::memory_order_acquire) == expectedOwner) {
            return;
        }
    }
    GCStoreLockPair locks;
    GCSpanStoreLane& lane = lockSpanLane(span, effectiveTarget, locks);
    if (!span->isRetirementActive()) {
        return;
    }
    lane.partialSpans.remove(span);
    lane.fullSpans.remove(span);
    publishPartialCount(lane);
    if (span->isEmpty()) {
        heap().freeSpan(span);
        return;
    }
    if (effectiveTarget == kInheritStoreLane || span->isFull()) {
        pushLocked(lane, span);
        return;
    }
    span->storeLane.store(effectiveTarget, std::memory_order_release);
    pushLocked(lanes[effectiveTarget], span);
}

bool
GCSpanStore::sweepOneClaimable(size_t laneIndex) {
    if (publicCollectorPhase() != kPhaseSweep) {
        return false;
    }
    // Allocation participates in the same monotonic traversal as background and explicit
    // sweep work. Restarting at registry index zero on every refill makes a tombstone-heavy
    // workload quadratic even though each span itself is claimed only once.
    return sweepClaimable(1, laneIndex) != 0;
}

template<typename Allocate>
bool
GCSpanStore::allocateFromLane(
    GCSpanStoreLane& lane,
    bool packingOnly,
    Allocate allocateFromSpan
) {
    GCStoreLockGuard lock(lane.mutex);
    GCSpan* span = selectPartialLocked(lane, packingOnly);
    if (!span) {
        return false;
    }
    allocateFromSpan(span);
    if (span->isFull()) {
        lane.partialSpans.remove(span);
        lane.fullSpans.push(span);
        publishPartialCount(lane);
    }
    return true;
}

template<typename Allocate>
bool
GCSpanStore::stealPartial(size_t laneIndex, Allocate allocateFromSpan) {
    for (size_t offset = 1; offset < kSpanStoreLaneCount; ++offset) {
        size_t victimIndex = (laneIndex + offset) % kSpanStoreLaneCount;
        GCSpanStoreLane& victim = lanes[victimIndex];
        if (victim.partialCount.load(std::memory_order_relaxed) < kStealablePartialSpanCount) {
            continue;
        }
        GCStoreLockPair locks;
        if (!locks.tryLock(
                lanes[std::min(laneIndex, victimIndex)].mutex,
                lanes[std::max(laneIndex, victimIndex)].mutex)) {
            continue;
        }
        if (victim.partialSpans.length < kStealablePartialSpanCount) {
            continue;
        }
        GCSpan* span = selectPartialLocked(victim, false);
        if (!span) {
            continue;
        }
        victim.partialSpans.remove(span);
        publishPartialCount(victim);
        span->storeLane.store(laneIndex, std::memory_order_release);
        allocateFromSpan(span);
        pushLocked(lanes[laneIndex], span);
        return true;
    }
    return false;
}

template<typename Allocate>
bool
GCSpanStore::allocate(Allocate allocateFromSpan) {
    size_t laneIndex = currentStoreLane();
    GCSpanStoreLane& lane = lanes[laneIndex];
    bool canSweep = publicCollectorPhase() == kPhaseSweep && !sweepComplete();
    if (!canSweep) {
        if (allocateFromLane(lane, false, allocateFromSpan)) {
            return true;
        }
        if (stealPartial(laneIndex, allocateFromSpan)) {
            return true;
        }
    } else {
        if (allocateFromLane(lane, true, allocateFromSpan)) {
            return true;
        }
        bool swept = sweepOneClaimable(laneIndex);
        if (allocateFromLane(lane, false, allocateFromSpan)) {
            return true;
        }
        if (!swept && stealPartial(laneIndex, allocateFromSpan)) {
            return true;
        }
    }

    GCSpan* span = heap().createSpan(sizeClass, laneIndex);
    if (!span) {
        return false;
    }
    span->storeLane.store(laneIndex, std::memory_order_relaxed);
    allocateFromSpan(span);
    GCStoreLockGuard lock(lane.mutex);
    pushLocked(lane, span);
    return true;
}

char*
GCSpanStore::allocObject(size_t objectSize, void* descriptor, bool allocateBlack) {
    char* pointer = nullptr;
    bool allocated = allocate([&](GCSpan* span) {
        pointer = span->allocNext(objectSize, descriptor, allocateBlack);
        if (!pointer) {
            abortGC("GC span-store object allocation failed");
        }
    });
    return allocated ? pointer : nullptr;
}

size_t
GCSpanStore::allocBatch(
    size_t objectSize,
    void* descriptor,
    size_t preferredCount,
    char*& pointer,
    bool allocateBlack
) {
    size_t count = 0;
    bool allocated = allocate([&](GCSpan* span) {
        count = span->allocBatch(
            objectSize, descriptor, preferredCount, pointer, allocateBlack);
        if (!count || !pointer) {
            abortGC("GC span-store batch allocation failed");
        }
    });
    if (!allocated) {
        pointer = nullptr;
        return 0;
    }
    return count;
}

bool
GCSpanStore::releaseBatch(char* cursor, char* limit, size_t slotSize) {
    GCSpan* span = GCHeap::pointerToSpan(cursor);
    if (!span || span->sizeClass.index != sizeClass.index) {
        return false;
    }
    GCStoreLockPair locks;
    GCSpanStoreLane& lane = lockSpanLane(span, kInheritStoreLane, locks);
    size_t released = span->releaseBatch(cursor, limit, slotSize);
    if (!released) {
        return false;
    }
    if (!span->isFull() && lane.fullSpans.contains(span)) {
        lane.fullSpans.remove(span);
        lane.partialSpans.push(span);
        publishPartialCount(lane);
    }
    brixGCRuntimeRecordBatchRelease(released, slotSize);
    brixGCRuntimeRecordSweep(released, released * slotSize);
    return true;
}

bool
GCSpanStore::discardBatch(
    char* cursor,
    char* limit,
    size_t slotSize,
    size_t generation
) {
    if (!cursor || !limit || !slotSize || limit <= cursor) {
        return false;
    }
    size_t byteCount = static_cast<size_t>(limit - cursor);
    if (byteCount % slotSize != 0) {
        return false;
    }

    GCSpan* span = GCHeap::pointerToSpan(cursor);
    if (span && span->sizeClass.index == sizeClass.index) {
        GCStoreLockPair locks;
        GCSpanStoreLane& lane = lockSpanLane(span, kInheritStoreLane, locks);
        if (span->sweepGeneration() == generation) {
            size_t released = span->discardBatch(cursor, limit, slotSize);
            if (released) {
                if (!span->isFull() && lane.fullSpans.contains(span)) {
                    lane.fullSpans.remove(span);
                    lane.partialSpans.push(span);
                    publishPartialCount(lane);
                }
                brixGCRuntimeRecordSweep(released, released * slotSize);
            }
        }
    }
    brixGCRuntimeRecordBatchDiscard(byteCount / slotSize, slotSize);
    return true;
}

void
GCSpanStore::sweep() {
    resetSweepCursor();
    while (!sweepComplete()) {
        sweepStep(std::numeric_limits<size_t>::max());
    }
}

void
GCSpanStore::resetSweepCursor() {
    size_t limit = sweepSpanCount.load(std::memory_order_acquire);
    sweepCursor.store(0, std::memory_order_relaxed);
    sweepLimit.store(limit, std::memory_order_relaxed);
    sweepCursorGen.store(
        static_cast<uint32_t>(brixGCPublicSweepGeneration()),
        std::memory_order_release);
}

size_t
GCSpanStore::sweepStep(size_t budget) {
    return sweepClaimable(budget, kInheritStoreLane);
}

size_t
GCSpanStore::sweepClaimable(size_t budget, size_t targetLane) {
    if (!budget) {
        return 0;
    }
    uint32_t publicGen = static_cast<uint32_t>(brixGCPublicSweepGeneration());
    if (sweepCursorGen.load(std::memory_order_acquire) != publicGen) {
        resetSweepCursor();
    }

    activeSweepers.fetch_add(1, std::memory_order_acq_rel);
    size_t sweptPages = 0;
    size_t limit = sweepLimit.load(std::memory_order_acquire);
    if (budget > 1 && targetLane == kInheritStoreLane) {
        static constexpr size_t kSweepClaimBatch = 8;
        GCSpan* pendingSpans[kSweepClaimBatch];
        size_t pendingLanes[kSweepClaimBatch];
        while (sweptPages < budget) {
            if (sweepCursor.load(std::memory_order_acquire) >= limit) {
                break;
            }
            size_t start = sweepCursor.fetch_add(kSweepClaimBatch, std::memory_order_acq_rel);
            if (start >= limit) {
                break;
            }
            size_t end = std::min(start + kSweepClaimBatch, limit);
            size_t pendingCount = 0;
            for (size_t index = start; index < end; ++index) {
                GCSpan* span = sweepSpanAt(index);
                if (!span || !span->tryClaimSweep()) {
                    continue;
                }
                size_t pages = span->pageCount;
                span->sweepClaimed();
                sweptPages += pages;
                bool empty = span->isEmpty();
                bool full = !empty && span->isFull();
                size_t laneIdx = span->storeLane.load(std::memory_order_acquire);
                if (!empty) {
                    void* expectedOwner = full
                        ? static_cast<void*>(&lanes[laneIdx].fullSpans)
                        : static_cast<void*>(&lanes[laneIdx].partialSpans);
                    if (span->listOwner.load(std::memory_order_acquire) == expectedOwner) {
                        continue;
                    }
                }
                pendingSpans[pendingCount] = span;
                pendingLanes[pendingCount] = laneIdx;
                ++pendingCount;
            }
            size_t pos = 0;
            while (pos < pendingCount) {
                size_t laneIdx = pendingLanes[pos];
                size_t runEnd = pos + 1;
                while (runEnd < pendingCount && pendingLanes[runEnd] == laneIdx) {
                    ++runEnd;
                }
                GCSpan* movedSpans[kSweepClaimBatch];
                size_t movedCount = 0;
                {
                    GCStoreLockGuard lock(lanes[laneIdx].mutex);
                    GCSpanStoreLane& lane = lanes[laneIdx];
                    for (size_t k = pos; k < runEnd; ++k) {
                        GCSpan* span = pendingSpans[k];
                        if (span->storeLane.load(std::memory_order_relaxed) != laneIdx) {
                            movedSpans[movedCount++] = span;
                            continue;
                        }
                        if (!span->isRetirementActive()) {
                            continue;
                        }
                        lane.partialSpans.remove(span);
                        lane.fullSpans.remove(span);
                        if (span->isEmpty()) {
                            heap().freeSpan(span);
                        } else {
                            pushLocked(lane, span);
                        }
                    }
                    publishPartialCount(lane);
                }
                for (size_t k = 0; k < movedCount; ++k) {
                    rehomeSweptSpan(movedSpans[k], kInheritStoreLane);
                }
                pos = runEnd;
            }
        }
    } else {
        while (sweptPages < budget) {
            if (sweepCursor.load(std::memory_order_acquire) >= limit) {
                break;
            }
            size_t index = sweepCursor.fetch_add(1, std::memory_order_acq_rel);
            if (index >= limit) {
                break;
            }
            GCSpan* span = sweepSpanAt(index);
            if (!span || !span->tryClaimSweep()) {
                continue;
            }
            size_t pages = span->pageCount;
            span->sweepClaimed();
            rehomeSweptSpan(span, targetLane);
            sweptPages += pages;
        }
    }
    activeSweepers.fetch_sub(1, std::memory_order_release);
    return sweptPages;
}

bool
GCSpanStore::sweepComplete() {
    uint32_t publicGen = static_cast<uint32_t>(brixGCPublicSweepGeneration());
    return sweepCursorGen.load(std::memory_order_acquire) == publicGen &&
        sweepCursor.load(std::memory_order_acquire) >=
            sweepLimit.load(std::memory_order_acquire);
}

size_t
GCSpanStore::sweepDebt() {
    GCStoreLockGuard lock(registryMutex);
    size_t count = sweepSpanCount.load(std::memory_order_acquire);
    size_t debtPages = 0;
    for (size_t index = 0; index < count; ++index) {
        GCSpan* span = sweepSpanAt(index);
        if (span && span->isRetirementActive() && span->needsSweepNow()) {
            debtPages += span->pageCount;
        }
    }
    return debtPages;
}

bool
GCSpanStore::hasSweepDebt() {
    if (sweepComplete() && activeSweepers.load(std::memory_order_acquire) == 0) {
        return false;
    }
    GCStoreLockGuard lock(registryMutex);
    size_t count = sweepSpanCount.load(std::memory_order_acquire);
    size_t start = sweepCursor.load(std::memory_order_acquire);
    if (start >= count) {
        start = 0;
    }
    for (size_t offset = 0; offset < count; ++offset) {
        size_t index = start + offset;
        if (index >= count) {
            index -= count;
        }
        GCSpan* span = sweepSpanAt(index);
        if (span && span->isRetirementActive() && span->needsSweepNow()) {
            return true;
        }
    }
    return false;
}

void
GCSpanStore::releaseEmptySpansForScavenge() {
    for (size_t index = 0; index < kSpanStoreLaneCount; ++index) {
        GCSpanStoreLane& lane = lanes[index];
        GCStoreLockGuard lock(lane.mutex);
        void* partial = lane.partialSpans.head;
        while (partial) {
            GCSpan* span = static_cast<GCSpan*>(partial);
            partial = span->listNext;
            if (span->isEmpty() &&
                    span->sweepState.load(std::memory_order_acquire) == kSpanSweepAvailable) {
                lane.partialSpans.remove(span);
                heap().freeSpan(span);
            }
        }
        publishPartialCount(lane);
    }
}

void
GCSpanStore::retireSpan(GCSpan* span) {
    GCStoreLockGuard lock(registryMutex);
    size_t count = sweepSpanCount.load(std::memory_order_acquire);
    size_t index = span ? span->sweepRegistryIndex : kInvalidSweepRegistryIndex;
    if (index == kInvalidSweepRegistryIndex ||
            index >= count || sweepSpanAt(index) != span) {
        abortGC("GC retiring span missing from sweep registry");
    }
    size_t lastIndex = count - 1;
    if (index != lastIndex) {
        GCSpan* moved = sweepSpanAt(lastIndex);
        if (!moved) {
            abortGC("GC sweep registry compaction selected a tombstone");
        }
        setSweepSpanLocked(index, moved);
        moved->sweepRegistryIndex = index;
    }
    setSweepSpanLocked(lastIndex, nullptr);
    span->sweepRegistryIndex = kInvalidSweepRegistryIndex;
    size_t compactedSize = count - 1;
    sweepSpanCount.store(compactedSize, std::memory_order_release);
    sweepLimit.store(
        std::min(sweepLimit.load(std::memory_order_relaxed), compactedSize),
        std::memory_order_relaxed);
    sweepCursor.store(
        std::min(sweepCursor.load(std::memory_order_relaxed), compactedSize),
        std::memory_order_relaxed);
}

size_t
GCSpanStore::fragmentationBytes() {
    size_t bytes = 0;
    for (size_t index = 0; index < kSpanStoreLaneCount; ++index) {
        GCSpanStoreLane& lane = lanes[index];
        GCStoreLockGuard lock(lane.mutex);
        void* cursor = lane.partialSpans.head;
        while (cursor) {
            GCSpan* span = static_cast<GCSpan*>(cursor);
            cursor = span->listNext;
            if (!span->isRetirementActive()) {
                continue;
            }
            size_t used = span->usedObjects() * span->sizeClass.size;
            size_t capacity = span->objectsCapacity * span->sizeClass.size;
            if (capacity > used) {
                bytes += capacity - used;
            }
        }
    }
    return bytes;
}

size_t
GCSpanStore::occupancyBucketCount(size_t bucket) {
    if (bucket >= kSpanOccupancyBucketCount) {
        return 0;
    }
    size_t count = 0;
    auto countList = [&](GCSpanList& list) {
        void* cursor = list.head;
        while (cursor) {
            GCSpan* span = static_cast<GCSpan*>(cursor);
            cursor = span->listNext;
            if (!span->isRetirementActive() || !span->objectsCapacity) {
                continue;
            }
            size_t occupancy = std::min<size_t>(
                100,
                span->usedObjects() * 100 / span->objectsCapacity);
            size_t spanBucket = std::min<size_t>(
                kSpanOccupancyBucketCount - 1,
                occupancy / 10);
            if (spanBucket == bucket) {
                ++count;
            }
        }
    };
    for (size_t index = 0; index < kSpanStoreLaneCount; ++index) {
        GCSpanStoreLane& lane = lanes[index];
        GCStoreLockGuard lock(lane.mutex);
        countList(lane.partialSpans);
        countList(lane.fullSpans);
    }
    return count;
}

bool
GCSpanStore::verifyLifecycle() {
    auto laneOwnsList = [](const GCSpanList& list, size_t laneIndex) {
        if (!list.verifyLinks()) {
            return false;
        }
        for (void* cursor = list.head; cursor;
                cursor = static_cast<GCSpan*>(cursor)->listNext) {
            GCSpan* span = static_cast<GCSpan*>(cursor);
            if (span->storeLane.load(std::memory_order_relaxed) != laneIndex) {
                return false;
            }
        }
        return true;
    };
    for (size_t index = 0; index < kSpanStoreLaneCount; ++index) {
        GCSpanStoreLane& lane = lanes[index];
        GCStoreLockGuard lock(lane.mutex);
        if (!laneOwnsList(lane.partialSpans, index) || !laneOwnsList(lane.fullSpans, index) ||
                lane.partialCount.load(std::memory_order_relaxed) != lane.partialSpans.length) {
            return false;
        }
    }
    GCStoreLockGuard lock(registryMutex);
    size_t count = sweepSpanCount.load(std::memory_order_acquire);
    for (size_t index = 0; index < count; ++index) {
        GCSpan* span = sweepSpanAt(index);
        if (!span || span->sizeClass.index != sizeClass.index ||
                span->sweepRegistryIndex != index) {
            return false;
        }
    }
    return true;
}

} // namespace BxGC
