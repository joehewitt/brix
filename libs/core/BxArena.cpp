#include "BxCore/BxCore.h"
#include "BxCore/BxPanic.h"

#include <algorithm>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <mutex>
#include <new>

namespace {

static const size_t kDefaultArenaBlockBytes = 4096;
static const size_t kDefaultArenaAlignment = 16;
static const size_t kMaximumArenaAlignment = 1u << 20;
static const size_t kCallocArenaBlockThreshold = 128u * 1024u;
static const size_t kMaximumArenaGrowthBlockBytes = 256u * 1024u;
static const size_t kMaxRetainedBytesOnReset = 4u * 1024u * 1024u;
static const size_t kArenaSlotsPerPage = 64;
static_assert(sizeof(size_t) >= 8, "Arena marks require a 64-bit size_t");
static const size_t kArenaMarkOffsetBits = 48;
static const size_t kArenaMarkOffsetMask = (size_t(1) << kArenaMarkOffsetBits) - 1;

struct ArenaBlock {
    char* payload;
    size_t capacity;
    size_t allocLimit;
    size_t used;
    size_t dirtyEnd;
    size_t maximumAlignment;
    ArenaBlock* next;
    ArenaBlock* activePrev;
    ArenaBlock* dedicatedNext;
    ArenaBlock* allocatedNext;
    void* storage;
    bool dedicated;
};

struct ArenaTracedReservation {
    char* pointer;
    size_t byteSize;
    void* descriptor;
    size_t endOffset;
};

struct alignas(128) ArenaSlot {
    std::atomic<size_t> incarnation;
    size_t generation;
    std::atomic<bool> live;
    ArenaBlock* activeLast;
    std::atomic<size_t> activeBytes;
    size_t peakActiveBytes;
    ArenaBlock* activeFirst;
    ArenaBlock* retainedFirst;
    std::atomic<ArenaBlock*> allocatedFirst;
    ArenaBlock* dedicatedFirst;
    ArenaSlot* nextFree;
    size_t activeBlockCount;
    size_t retainedBlockCount;
    size_t reservedBytes;
    size_t retainedBytes;
    size_t nextBlockCapacity;
    size_t initialCapacity;
    size_t systemBlockAllocationCount;
    size_t resetCount;
    size_t rewindCount;
    bool hasMark;
    std::mutex tracedMutex;
    ArenaTracedReservation* traced;
    size_t tracedCount;
    size_t tracedCapacity;
    std::atomic<uint32_t> externalPinCount;
    ArenaBlock* deferredFreeFirst;
    bool pendingRelease;
    std::atomic<uint64_t> storageEpoch;
};

static_assert(offsetof(ArenaSlot, incarnation) == BrixArenaIncarnationOffset, "Arena incarnation ABI");
static_assert(offsetof(ArenaSlot, generation) == BrixArenaGenerationOffset, "Arena generation ABI");
static_assert(offsetof(ArenaSlot, live) == BrixArenaLiveOffset, "Arena live ABI");
static_assert(sizeof(std::atomic<bool>) == 1, "Arena live flag is one byte");

struct ArenaSlotPage {
    ArenaSlotPage* next;
    ArenaSlot slots[kArenaSlotsPerPage];
};

static std::atomic<size_t> gArenaSystemBlockAllocationCount {0};
static std::atomic<size_t> gArenaSystemBlockFreeCount {0};
static std::atomic<size_t> gArenaMeasuredActiveBytes {0};
static std::atomic<size_t> gArenaReservedBytes {0};
static std::atomic<size_t> gArenaRetainedBytes {0};
static std::atomic<size_t> gArenaPeakActiveBytes {0};
static std::atomic<size_t> gArenaMarkCount {0};
static std::atomic<size_t> gArenaRewindCount {0};
static std::atomic<size_t> gArenaResetCount {0};
static std::atomic<size_t> gArenaManagedAllocationCount {0};
static std::atomic<size_t> gArenaSlotCount {0};
static std::atomic<size_t> gArenaLiveSlotCount {0};
static std::atomic<uint64_t> gArenaStorageEpoch {1};
static std::mutex gArenaSlotMutex;
static ArenaSlotPage* gArenaSlotPages = nullptr;
static ArenaSlot* gArenaFreeSlots = nullptr;

static uint64_t
nextArenaStorageEpoch() {
    return gArenaStorageEpoch.fetch_add(1, std::memory_order_relaxed);
}

static bool
isPowerOfTwo(size_t value) {
    return value && (value & (value - 1)) == 0;
}

static bool
checkedAdd(size_t left, size_t right, size_t* result) {
    if (left > std::numeric_limits<size_t>::max() - right) {
        return false;
    }
    *result = left + right;
    return true;
}

static size_t
alignOffset(uintptr_t address, size_t alignment) {
    const size_t mask = alignment - 1;
    return static_cast<size_t>((alignment - (address & mask)) & mask);
}

static size_t
arenaMarkEpoch(const ArenaSlot* arena, size_t incarnation) {
    const uintptr_t address = reinterpret_cast<uintptr_t>(arena);
    size_t epoch = ((address >> 4) ^ incarnation ^ arena->generation) & 0xffff;
    return epoch ? epoch : 1;
}

static void
updatePeak(std::atomic<size_t>& peak, size_t value) {
    size_t previous = peak.load(std::memory_order_relaxed);
    while (previous < value &&
           !peak.compare_exchange_weak(previous, value, std::memory_order_relaxed)) {
    }
}

static size_t
activeBytesOf(const ArenaSlot* arena) {
    return arena->activeBytes.load(std::memory_order_relaxed);
}

static void
setActiveBytes(ArenaSlot* arena, size_t value) {
    arena->activeBytes.store(value, std::memory_order_relaxed);
}

static bool
measuresPeak() {
    return __builtin_expect(brixBenchMetricsEnabledFlag != 0, 0);
}

static void
measureRemoved(size_t removedBytes) {
    if (measuresPeak()) {
        gArenaMeasuredActiveBytes.fetch_sub(removedBytes, std::memory_order_relaxed);
    }
}

static ArenaBlock*
newArenaBlock(size_t capacity, size_t alignment, bool dedicated) {
    const size_t padding = alignment > alignof(std::max_align_t) ? alignment - 1 : 0;
    size_t storageSize = 0;
    if (!checkedAdd(capacity, padding, &storageSize)) {
        return nullptr;
    }
    const bool zeroedByAllocator = capacity >= kCallocArenaBlockThreshold;
    void* storage = zeroedByAllocator
        ? std::calloc(1, storageSize ? storageSize : 1)
        : std::malloc(storageSize ? storageSize : 1);
    if (!storage) {
        return nullptr;
    }
    const uintptr_t base = reinterpret_cast<uintptr_t>(storage);
    size_t adjustment = alignOffset(base, alignment);
    if (adjustment > padding) {
        std::free(storage);
        if (!checkedAdd(capacity, alignment - 1, &storageSize)) {
            return nullptr;
        }
        storage = zeroedByAllocator
            ? std::calloc(1, storageSize ? storageSize : 1)
            : std::malloc(storageSize ? storageSize : 1);
        if (!storage) {
            return nullptr;
        }
        adjustment = alignOffset(reinterpret_cast<uintptr_t>(storage), alignment);
    }
    ArenaBlock* block = new (std::nothrow) ArenaBlock();
    if (!block) {
        std::free(storage);
        return nullptr;
    }
    block->next = nullptr;
    block->activePrev = nullptr;
    block->dedicatedNext = nullptr;
    block->allocatedNext = nullptr;
    block->storage = storage;
    block->payload = static_cast<char*>(storage) + adjustment;
    block->capacity = capacity;
    block->allocLimit = capacity;
    block->used = 0;
    block->dirtyEnd = zeroedByAllocator ? 0 : capacity;
    block->maximumAlignment = alignment;
    block->dedicated = dedicated;
    return block;
}

static void
freeArenaBlock(ArenaBlock* block) {
    if (!block) {
        return;
    }
    std::free(block->storage);
    delete block;
    gArenaSystemBlockFreeCount.fetch_add(1, std::memory_order_relaxed);
}

static void
registerBlock(ArenaSlot* arena, ArenaBlock* block) {
    block->allocatedNext = arena->allocatedFirst.load(std::memory_order_relaxed);
    arena->allocatedFirst.store(block, std::memory_order_release);
}

static void
appendActive(ArenaSlot* arena, ArenaBlock* block) {
    if (block->dedicated && !arena->hasMark) {
        if (block->capacity > kMaximumArenaGrowthBlockBytes) {
            block->dedicatedNext = arena->dedicatedFirst;
            arena->dedicatedFirst = block;
        }
        ArenaBlock* tail = arena->activeLast;
        if (tail && !tail->dedicated && tail->used < tail->allocLimit) {
            ArenaBlock* beforeTail = tail->activePrev;
            block->activePrev = beforeTail;
            block->next = tail;
            tail->activePrev = block;
            if (beforeTail) {
                beforeTail->next = block;
            } else {
                arena->activeFirst = block;
            }
            ++arena->activeBlockCount;
            return;
        }
    }
    block->next = nullptr;
    block->activePrev = arena->activeLast;
    if (arena->activeLast) {
        arena->activeLast->next = block;
    } else {
        arena->activeFirst = block;
    }
    arena->activeLast = block;
    ++arena->activeBlockCount;
}

static void
appendRetained(ArenaSlot* arena, ArenaBlock* block) {
    block->used = 0;
    block->allocLimit = block->capacity;
    block->activePrev = nullptr;
    block->dedicatedNext = nullptr;
    block->next = arena->retainedFirst;
    arena->retainedFirst = block;
    ++arena->retainedBlockCount;
    arena->retainedBytes += block->capacity;
    gArenaRetainedBytes.fetch_add(block->capacity, std::memory_order_relaxed);
}

static ArenaBlock*
takeRetained(ArenaSlot* arena, size_t capacity, size_t alignment) {
    ArenaBlock** link = &arena->retainedFirst;
    while (*link) {
        ArenaBlock* block = *link;
        if (block->capacity >= capacity && block->maximumAlignment >= alignment) {
            *link = block->next;
            block->next = nullptr;
            block->dedicated = false;
            --arena->retainedBlockCount;
            arena->retainedBytes -= block->capacity;
            gArenaRetainedBytes.fetch_sub(block->capacity, std::memory_order_relaxed);
            return block;
        }
        link = &block->next;
    }
    return nullptr;
}

static ArenaBlock*
acquireBlock(ArenaSlot* arena, size_t byteCount, size_t alignment) {
    const bool dedicated = byteCount > arena->nextBlockCapacity || alignment > kDefaultArenaAlignment;
    size_t capacity = dedicated ? byteCount : std::max(arena->nextBlockCapacity, byteCount);
    // A retained block only needs to fit the pending reservation.  Requiring it to
    // match the allocator's next growth target defeats reset/rewind reuse whenever
    // that target has grown beyond the retained block's capacity.
    ArenaBlock* block = takeRetained(arena, byteCount, alignment);
    if (!block) {
        block = newArenaBlock(capacity, std::max(alignment, kDefaultArenaAlignment), dedicated);
        if (!block) {
            return nullptr;
        }
        registerBlock(arena, block);
        ++arena->systemBlockAllocationCount;
        arena->reservedBytes += block->capacity;
        gArenaSystemBlockAllocationCount.fetch_add(1, std::memory_order_relaxed);
        gArenaReservedBytes.fetch_add(block->capacity, std::memory_order_relaxed);
        if (!dedicated) {
            size_t grown = arena->nextBlockCapacity <= kMaximumArenaGrowthBlockBytes / 2
                ? arena->nextBlockCapacity * 2
                : kMaximumArenaGrowthBlockBytes;
            if (grown < capacity) {
                grown = capacity;
            }
            if (grown > kMaximumArenaGrowthBlockBytes) {
                grown = kMaximumArenaGrowthBlockBytes;
            }
            arena->nextBlockCapacity = grown;
        }
    }
    appendActive(arena, block);
    return block;
}

static __attribute__((noinline)) void
zeroLarge(char* result, size_t zeroBytes) {
    std::memset(result, 0, zeroBytes);
}

static inline void
zeroSmall(char* result, size_t zeroBytes) {
    if (zeroBytes >= 32) {
        std::memset(result, 0, 32);
        std::memset(result + zeroBytes - 32, 0, 32);
        return;
    }
    if (zeroBytes >= 16) {
        std::memset(result, 0, 16);
        std::memset(result + zeroBytes - 16, 0, 16);
        return;
    }
    if (zeroBytes >= 8) {
        std::memset(result, 0, 8);
        std::memset(result + zeroBytes - 8, 0, 8);
        return;
    }
    if (zeroBytes >= 4) {
        std::memset(result, 0, 4);
        std::memset(result + zeroBytes - 4, 0, 4);
        return;
    }
    result[0] = 0;
    result[zeroBytes >> 1] = 0;
    result[zeroBytes - 1] = 0;
}

static __attribute__((noinline, cold)) char*
recordBenchPeakAndZero(char* result, size_t growth, size_t zeroBytes) {
    updatePeak(
        gArenaPeakActiveBytes,
        gArenaMeasuredActiveBytes.fetch_add(growth, std::memory_order_relaxed) + growth);
    if (zeroBytes) {
        std::memset(result, 0, zeroBytes);
    }
    return result;
}

static __attribute__((noinline, cold)) char*
reserveSlow(
    ArenaSlot* arena,
    size_t byteCount,
    size_t alignment,
    bool zeroInitialize) {
    ArenaBlock* block = acquireBlock(arena, byteCount, alignment);
    if (!block) {
        return nullptr;
    }
    const size_t used = block->used;
    const size_t capacity = block->allocLimit;
    const uintptr_t cursor = reinterpret_cast<uintptr_t>(block->payload + used);
    const size_t padding = alignOffset(cursor, alignment);
    if (padding > capacity - used || byteCount > capacity - used - padding) {
        return nullptr;
    }
    const size_t startOffset = used + padding;
    const size_t end = startOffset + byteCount;
    char* result = block->payload + startOffset;
    const size_t growth = end - used;
    block->used = end;
    const size_t active = activeBytesOf(arena) + growth;
    setActiveBytes(arena, active);
    if (active > arena->peakActiveBytes) {
        arena->peakActiveBytes = active;
    }
    const size_t dirtyEnd = block->dirtyEnd;
    if (end > dirtyEnd) {
        block->dirtyEnd = end;
    }
    const size_t zeroBytes =
        zeroInitialize && startOffset < dirtyEnd
            ? (end < dirtyEnd ? end : dirtyEnd) - startOffset
            : 0;
    if (__builtin_expect(measuresPeak(), 0)) {
        return recordBenchPeakAndZero(result, growth, zeroBytes);
    }
    if (zeroBytes) {
        return static_cast<char*>(std::memset(result, 0, zeroBytes));
    }
    return result;
}

static void
retainActiveSuffix(ArenaSlot* arena, ArenaBlock* first) {
    ArenaBlock* block = first;
    while (block) {
        ArenaBlock* next = block->next;
        appendRetained(arena, block);
        block = next;
    }
}

static ArenaBlock*
appendBlockList(ArenaBlock* head, ArenaBlock* tailList) {
    if (!head) {
        return tailList;
    }
    if (!tailList) {
        return head;
    }
    ArenaBlock* tail = head;
    while (tail->next) {
        tail = tail->next;
    }
    tail->next = tailList;
    return head;
}

static void
rebuildAllocatedListLocked(ArenaSlot* arena) {
    ArenaBlock* head = nullptr;
    for (ArenaBlock* block = arena->activeFirst; block; block = block->next) {
        block->allocatedNext = head;
        head = block;
    }
    for (ArenaBlock* block = arena->retainedFirst; block; block = block->next) {
        block->allocatedNext = head;
        head = block;
    }
    arena->allocatedFirst.store(head, std::memory_order_release);
}

static void
freeBlockList(ArenaBlock* block) {
    while (block) {
        ArenaBlock* next = block->next;
        freeArenaBlock(block);
        block = next;
    }
}

static bool
appendTraced(ArenaSlot* arena, char* pointer, size_t byteSize, void* descriptor) {
    std::lock_guard<std::mutex> lock(arena->tracedMutex);
    if (arena->tracedCount == arena->tracedCapacity) {
        const size_t capacity = arena->tracedCapacity ? arena->tracedCapacity * 2 : 64;
        if (capacity > std::numeric_limits<size_t>::max() / sizeof(ArenaTracedReservation)) {
            return false;
        }
        void* grown = std::realloc(arena->traced, capacity * sizeof(ArenaTracedReservation));
        if (!grown) {
            return false;
        }
        arena->traced = static_cast<ArenaTracedReservation*>(grown);
        arena->tracedCapacity = capacity;
    }
    arena->traced[arena->tracedCount++] = {pointer, byteSize, descriptor, activeBytesOf(arena)};
    return true;
}

static void
dropTracedAfter(ArenaSlot* arena, size_t activeBytes) {
    std::lock_guard<std::mutex> lock(arena->tracedMutex);
    while (arena->tracedCount && arena->traced[arena->tracedCount - 1].endOffset > activeBytes) {
        --arena->tracedCount;
    }
}

static void
freeTraced(ArenaSlot* arena) {
    std::lock_guard<std::mutex> lock(arena->tracedMutex);
    std::free(arena->traced);
    arena->traced = nullptr;
    arena->tracedCount = 0;
    arena->tracedCapacity = 0;
}

static ArenaSlot*
slot(void* opaque, size_t incarnation) {
    ArenaSlot* candidate = static_cast<ArenaSlot*>(opaque);
    return candidate && candidate->live.load(std::memory_order_acquire) &&
                   candidate->incarnation.load(std::memory_order_relaxed) == incarnation
               ? candidate
               : nullptr;
}

static ArenaSlot*
takeArenaSlot() {
    std::lock_guard<std::mutex> lock(gArenaSlotMutex);
    if (!gArenaFreeSlots) {
        ArenaSlotPage* page = new (std::nothrow) ArenaSlotPage();
        if (!page) {
            return nullptr;
        }
        page->next = gArenaSlotPages;
        gArenaSlotPages = page;
        for (ArenaSlot& fresh : page->slots) {
            fresh.incarnation.store(1, std::memory_order_relaxed);
            fresh.generation = 0;
            fresh.live.store(false, std::memory_order_relaxed);
            fresh.allocatedFirst.store(nullptr, std::memory_order_relaxed);
            fresh.traced = nullptr;
            fresh.tracedCount = 0;
            fresh.tracedCapacity = 0;
            fresh.externalPinCount.store(0, std::memory_order_relaxed);
            fresh.deferredFreeFirst = nullptr;
            fresh.pendingRelease = false;
            fresh.storageEpoch.store(0, std::memory_order_relaxed);
            fresh.nextFree = gArenaFreeSlots;
            gArenaFreeSlots = &fresh;
        }
        gArenaSlotCount.fetch_add(kArenaSlotsPerPage, std::memory_order_relaxed);
    }
    ArenaSlot* result = gArenaFreeSlots;
    gArenaFreeSlots = result->nextFree;
    result->nextFree = nullptr;
    return result;
}

static void
initializeArenaSlot(ArenaSlot* arena) {
    arena->activeFirst = nullptr;
    arena->activeLast = nullptr;
    arena->retainedFirst = nullptr;
    arena->dedicatedFirst = nullptr;
    arena->hasMark = false;
    ++arena->generation;
    arena->activeBlockCount = 0;
    arena->retainedBlockCount = 0;
    setActiveBytes(arena, 0);
    arena->reservedBytes = 0;
    arena->retainedBytes = 0;
    arena->peakActiveBytes = 0;
    arena->nextBlockCapacity = kDefaultArenaBlockBytes;
    arena->initialCapacity = 0;
    arena->systemBlockAllocationCount = 0;
    arena->resetCount = 0;
    arena->rewindCount = 0;
    arena->externalPinCount.store(0, std::memory_order_relaxed);
    arena->deferredFreeFirst = nullptr;
    arena->pendingRelease = false;
    arena->storageEpoch.store(nextArenaStorageEpoch(), std::memory_order_release);
}

static void
finishRecycleSlotLocked(ArenaSlot* arena) {
    const size_t incarnation = arena->incarnation.load(std::memory_order_relaxed);
    if (incarnation == std::numeric_limits<size_t>::max()) {
        return;
    }
    arena->incarnation.store(incarnation + 1, std::memory_order_relaxed);
    arena->nextFree = gArenaFreeSlots;
    gArenaFreeSlots = arena;
}

} // namespace

extern "C" BRIX_WITHOUT_GC void*
brixArenaCreate(size_t initialCapacity) {
    ArenaSlot* arena = takeArenaSlot();
    if (!arena) {
        return nullptr;
    }
    initializeArenaSlot(arena);
    arena->initialCapacity = initialCapacity;

    if (initialCapacity) {
        ArenaBlock* block = newArenaBlock(
            initialCapacity, kDefaultArenaAlignment, false);
        if (!block) {
            std::lock_guard<std::mutex> lock(gArenaSlotMutex);
            arena->nextFree = gArenaFreeSlots;
            gArenaFreeSlots = arena;
            return nullptr;
        }
        registerBlock(arena, block);
        ++arena->systemBlockAllocationCount;
        arena->reservedBytes = block->capacity;
        gArenaSystemBlockAllocationCount.fetch_add(1, std::memory_order_relaxed);
        gArenaReservedBytes.fetch_add(block->capacity, std::memory_order_relaxed);
        appendRetained(arena, block);
    }
    arena->live.store(true, std::memory_order_release);
    gArenaLiveSlotCount.fetch_add(1, std::memory_order_relaxed);
    return arena;
}

extern "C" BRIX_WITHOUT_GC size_t
brixArenaIncarnation(void* opaque) {
    ArenaSlot* arena = static_cast<ArenaSlot*>(opaque);
    return arena ? arena->incarnation.load(std::memory_order_acquire) : 0;
}

extern "C" BRIX_WITHOUT_GC char*
brixArenaReserve(
    void* opaque,
    size_t incarnation,
    size_t byteCount,
    size_t alignment,
    bool zeroInitialize) {
    ArenaSlot* arena = static_cast<ArenaSlot*>(opaque);
    const size_t mask = alignment - 1;
    if (__builtin_expect(
            !arena ||
                !arena->live.load(std::memory_order_acquire) ||
                arena->incarnation.load(std::memory_order_relaxed) != incarnation ||
                mask >= kMaximumArenaAlignment ||
                (alignment & mask) != 0,
            0)) {
        return nullptr;
    }
    if (__builtin_expect(!byteCount, 0)) {
        return static_cast<char*>(opaque);
    }

    ArenaBlock* block = arena->activeLast;
    if (__builtin_expect(!block, 0)) {
        return reserveSlow(arena, byteCount, alignment, zeroInitialize);
    }
    const size_t used = block->used;
    const size_t capacity = block->allocLimit;
    size_t startOffset;
    if (__builtin_expect(alignment <= kDefaultArenaAlignment, 1)) {
        startOffset = (used + mask) & ~mask;
    } else {
        const uintptr_t cursor = reinterpret_cast<uintptr_t>(block->payload + used);
        startOffset = used + alignOffset(cursor, alignment);
    }
    if (__builtin_expect(startOffset > capacity || byteCount > capacity - startOffset, 0)) {
        return reserveSlow(arena, byteCount, alignment, zeroInitialize);
    }
    const size_t end = startOffset + byteCount;
    char* result = block->payload + startOffset;
    const size_t growth = end - used;
    block->used = end;
    const size_t active = activeBytesOf(arena) + growth;
    setActiveBytes(arena, active);
    if (active > arena->peakActiveBytes) {
        arena->peakActiveBytes = active;
    }
    const size_t dirtyEnd = block->dirtyEnd;
    if (end > dirtyEnd) {
        block->dirtyEnd = end;
    }
    const size_t zeroBytes =
        zeroInitialize && startOffset < dirtyEnd
            ? (end < dirtyEnd ? end : dirtyEnd) - startOffset
            : 0;
    if (__builtin_expect(measuresPeak(), 0)) {
        return recordBenchPeakAndZero(result, growth, zeroBytes);
    }
    if (zeroBytes) {
        if (__builtin_expect(zeroBytes <= 64, 1)) {
            zeroSmall(result, zeroBytes);
        } else {
            zeroLarge(result, zeroBytes);
        }
    }
    return result;
}

extern "C" BRIX_WITHOUT_GC void
brixArenaAllocationFailed(void* opaque, size_t incarnation, size_t alignment) {
    const char* message = "Arena allocation failed";
    if (!slot(opaque, incarnation)) {
        message = "Arena allocation failed: the Arena is released";
    } else if (!isPowerOfTwo(alignment) || alignment > kMaximumArenaAlignment) {
        message = "Arena allocation failed: the alignment is invalid";
    }
    brixImmediateAbort(message, nullptr, 0, 0);
    std::abort();
}

extern "C" char*
brixArenaReserveDescribed(
    void* opaque,
    size_t incarnation,
    size_t byteCount,
    size_t alignment,
    bool zeroInitialize,
    void* descriptor) {
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena || !descriptor) {
        return nullptr;
    }
    char* result = brixArenaReserve(
        opaque,
        incarnation,
        byteCount,
        alignment,
        zeroInitialize);
    if (!result || !byteCount) {
        return result;
    }
    if (!appendTraced(arena, result, byteCount, descriptor)) {
        return nullptr;
    }
    gArenaManagedAllocationCount.fetch_add(1, std::memory_order_relaxed);
    return result;
}

extern "C" void
brixArenaVisitTracedReservations(
    void (*visitor)(void*, size_t, void*, void*),
    void* data) {
    if (!visitor) {
        return;
    }
    std::lock_guard<std::mutex> slots(gArenaSlotMutex);
    for (ArenaSlotPage* page = gArenaSlotPages; page; page = page->next) {
        for (ArenaSlot& arena : page->slots) {
            std::lock_guard<std::mutex> lock(arena.tracedMutex);
            for (size_t index = 0; index < arena.tracedCount; ++index) {
                const ArenaTracedReservation& reservation = arena.traced[index];
                visitor(reservation.pointer, reservation.byteSize, reservation.descriptor, data);
            }
        }
    }
}

extern "C" BRIX_WITHOUT_GC const BrixStringData*
brixArenaCopyString(void* opaque, size_t incarnation, const char* value) {
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena || !value) {
        return nullptr;
    }

    const char* source = value - sizeof(BrixStringHeader);
    const BrixStringHeader* sourceHeader =
        reinterpret_cast<const BrixStringHeader*>(source);
    size_t allocationSize = 0;
    if (!checkedAdd(sizeof(BrixStringHeader), sourceHeader->byteLength, &allocationSize) ||
        !checkedAdd(allocationSize, 1, &allocationSize)) {
        return nullptr;
    }

    char* copy = brixArenaReserve(
        opaque, incarnation, allocationSize, alignof(BrixStringHeader), false);
    if (!copy) {
        return nullptr;
    }
    std::memcpy(copy, source, allocationSize);
    return reinterpret_cast<const BrixStringData*>(copy + sizeof(BrixStringHeader));
}

extern "C" BRIX_WITHOUT_GC const BrixStringData*
brixArenaCopyCodepointSpan(
    void* opaque,
    size_t incarnation,
    const uint32_t* source,
    size_t sourceLength,
    size_t start,
    size_t end,
    bool stopAtNull) {
    if (!slot(opaque, incarnation) || (!source && sourceLength) || start > end || end > sourceLength ||
        end - start > UINT32_MAX) {
        return nullptr;
    }

    size_t byteLength = 0;
    bool isASCII = true;
    for (size_t index = start; index < end; ++index) {
        const uint32_t codepoint = source[index];
        if (!codepoint && stopAtNull) {
            end = index;
            break;
        }
        if (!codepoint || codepoint >= 0x110000 ||
            (codepoint >= 0xd800 && codepoint < 0xe000)) {
            return nullptr;
        }
        const size_t encodedLength =
            1 + (codepoint >= 0x80) + (codepoint >= 0x800) + (codepoint >= 0x10000);
        if (!checkedAdd(byteLength, encodedLength, &byteLength)) {
            return nullptr;
        }
        isASCII = isASCII && codepoint < 0x80;
    }

    size_t allocationSize = 0;
    if (!checkedAdd(sizeof(BrixStringHeader), byteLength, &allocationSize) ||
        !checkedAdd(allocationSize, 1, &allocationSize)) {
        return nullptr;
    }
    char* allocation = brixArenaReserve(
        opaque, incarnation, allocationSize, alignof(BrixStringHeader), false);
    if (!allocation) {
        return nullptr;
    }

    BrixStringHeader* header = reinterpret_cast<BrixStringHeader*>(allocation);
    header->byteLength = byteLength;
    header->characterLength = static_cast<uint32_t>(end - start);
    header->flags =
        (isASCII ? BRIX_STRING_FLAG_ASCII : 0) | BRIX_STRING_FLAG_VALID_UTF8;
    uint8_t* output = reinterpret_cast<uint8_t*>(allocation + sizeof(BrixStringHeader));
    size_t offset = 0;
    for (size_t index = start; index < end; ++index) {
        const uint32_t codepoint = source[index];
        if (codepoint < 0x80) {
            output[offset++] = static_cast<uint8_t>(codepoint);
        } else if (codepoint < 0x800) {
            output[offset++] = static_cast<uint8_t>(0xc0 | (codepoint >> 6));
            output[offset++] = static_cast<uint8_t>(0x80 | (codepoint & 0x3f));
        } else if (codepoint < 0x10000) {
            output[offset++] = static_cast<uint8_t>(0xe0 | (codepoint >> 12));
            output[offset++] = static_cast<uint8_t>(0x80 | ((codepoint >> 6) & 0x3f));
            output[offset++] = static_cast<uint8_t>(0x80 | (codepoint & 0x3f));
        } else {
            output[offset++] = static_cast<uint8_t>(0xf0 | (codepoint >> 18));
            output[offset++] = static_cast<uint8_t>(0x80 | ((codepoint >> 12) & 0x3f));
            output[offset++] = static_cast<uint8_t>(0x80 | ((codepoint >> 6) & 0x3f));
            output[offset++] = static_cast<uint8_t>(0x80 | (codepoint & 0x3f));
        }
    }
    output[offset] = 0;
    return reinterpret_cast<const BrixStringData*>(output);
}

extern "C" BRIX_WITHOUT_GC bool
brixArenaOwns(void* opaque, size_t incarnation, const void* value) {
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena || !value) {
        return false;
    }
    const uintptr_t address = reinterpret_cast<uintptr_t>(value);
    for (ArenaBlock* block = arena->activeFirst; block; block = block->next) {
        const uintptr_t begin = reinterpret_cast<uintptr_t>(block->payload);
        if (address >= begin && address - begin < block->used) {
            return true;
        }
    }
    return false;
}

extern "C" BRIX_WITHOUT_GC size_t
brixArenaMark(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena || activeBytesOf(arena) > kArenaMarkOffsetMask) {
        return 0;
    }
    arena->hasMark = true;
    arena->dedicatedFirst = nullptr;
    gArenaMarkCount.fetch_add(1, std::memory_order_relaxed);
    return (arenaMarkEpoch(arena, incarnation) << kArenaMarkOffsetBits) |
           activeBytesOf(arena);
}

extern "C" BRIX_WITHOUT_GC size_t
brixArenaRewind(
    void* opaque,
    size_t incarnation,
    size_t mark) {
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena) {
        return 1;
    }
    if (!mark || mark >> kArenaMarkOffsetBits != arenaMarkEpoch(arena, incarnation)) {
        return 2;
    }

    const size_t markActiveBytes = mark & kArenaMarkOffsetMask;
    const size_t activeBytes = activeBytesOf(arena);
    if (markActiveBytes > activeBytes) {
        return 3;
    }
    const bool pinned = __builtin_expect(
        arena->externalPinCount.load(std::memory_order_acquire) != 0, 0);

    ArenaBlock* selected = nullptr;
    size_t markBlockUsed = 0;
    size_t markActiveBlockCount = 0;
    if (markActiveBytes) {
        const size_t activeLastStart = activeBytes - arena->activeLast->used;
        if (markActiveBytes > activeLastStart) {
            selected = arena->activeLast;
            markActiveBlockCount = arena->activeBlockCount;
            markBlockUsed = markActiveBytes - activeLastStart;
        } else {
            ArenaBlock* current = arena->activeFirst;
            size_t priorBytes = 0;
            while (current) {
                ++markActiveBlockCount;
                const size_t nextBytes = priorBytes + current->used;
                if (markActiveBytes <= nextBytes) {
                    selected = current;
                    markBlockUsed = markActiveBytes - priorBytes;
                    break;
                }
                priorBytes = nextBytes;
                current = current->next;
            }
            if (!selected) {
                return 3;
            }
        }
    }

    ArenaBlock* suffix = nullptr;
    size_t previousSelectedUsed = 0;
    if (selected) {
        previousSelectedUsed = selected->used;
        brixArrayViewsInvalidate(selected->payload + markBlockUsed, selected->used - markBlockUsed);
        suffix = selected->next;
        selected->next = nullptr;
        selected->used = markBlockUsed;
        if (pinned && previousSelectedUsed > markBlockUsed && selected->allocLimit > markBlockUsed) {
            selected->allocLimit = markBlockUsed;
        }
        arena->activeLast = selected;
    } else {
        suffix = arena->activeFirst;
        arena->activeFirst = nullptr;
        arena->activeLast = nullptr;
    }
    for (ArenaBlock* block = suffix; block; block = block->next) {
        brixArrayViewsInvalidate(block->payload, block->used);
    }
    dropTracedAfter(arena, markActiveBytes);
    setActiveBytes(arena, markActiveBytes);
    arena->activeBlockCount = markActiveBlockCount;
    measureRemoved(activeBytes - markActiveBytes);
    if (!pinned) {
        retainActiveSuffix(arena, suffix);
    } else if (suffix) {
        size_t detachedBytes = 0;
        for (ArenaBlock* block = suffix; block; block = block->next) {
            block->activePrev = nullptr;
            block->dedicatedNext = nullptr;
            detachedBytes += block->capacity;
        }
        arena->reservedBytes =
            arena->reservedBytes >= detachedBytes ? arena->reservedBytes - detachedBytes : 0;
        gArenaReservedBytes.fetch_sub(detachedBytes, std::memory_order_relaxed);
        ArenaBlock* toFreeNow = nullptr;
        {
            std::lock_guard<std::mutex> lock(gArenaSlotMutex);
            rebuildAllocatedListLocked(arena);
            if (arena->externalPinCount.load(std::memory_order_acquire) != 0) {
                arena->deferredFreeFirst = appendBlockList(suffix, arena->deferredFreeFirst);
            } else {
                toFreeNow = suffix;
            }
        }
        freeBlockList(toFreeNow);
    }

    arena->storageEpoch.store(nextArenaStorageEpoch(), std::memory_order_release);
    ++arena->rewindCount;
    gArenaRewindCount.fetch_add(1, std::memory_order_relaxed);
    return 0;
}

extern "C" BRIX_WITHOUT_GC void
brixArenaReset(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena) {
        return;
    }
    const bool pinned = __builtin_expect(
        arena->externalPinCount.load(std::memory_order_acquire) != 0, 0);
    const size_t removedBytes = activeBytesOf(arena);
    dropTracedAfter(arena, 0);
    ArenaBlock* blocks = arena->activeFirst;
    arena->activeFirst = nullptr;
    arena->activeLast = nullptr;
    arena->dedicatedFirst = nullptr;
    arena->hasMark = false;
    arena->activeBlockCount = 0;
    setActiveBytes(arena, 0);
    measureRemoved(removedBytes);
    ArenaBlock* detachedActive = nullptr;
    if (!pinned) {
        retainActiveSuffix(arena, blocks);
    } else if (blocks) {
        size_t detachedBytes = 0;
        for (ArenaBlock* block = blocks; block; block = block->next) {
            block->activePrev = nullptr;
            block->dedicatedNext = nullptr;
            detachedBytes += block->capacity;
        }
        arena->reservedBytes =
            arena->reservedBytes >= detachedBytes ? arena->reservedBytes - detachedBytes : 0;
        gArenaReservedBytes.fetch_sub(detachedBytes, std::memory_order_relaxed);
        detachedActive = blocks;
    }
    const size_t retainedLimit = std::max(kMaxRetainedBytesOnReset, arena->initialCapacity);
    ArenaBlock* toFree = nullptr;
    if (arena->reservedBytes > retainedLimit) {
        ArenaBlock* keptHead = nullptr;
        ArenaBlock* keptTail = nullptr;
        size_t keptCount = 0;
        size_t keptBytes = 0;
        size_t freedBytes = 0;
        ArenaBlock* block = arena->retainedFirst;
        while (block) {
            ArenaBlock* next = block->next;
            const bool keepBlock =
                keptBytes + block->capacity <= retainedLimit &&
                (!block->dedicated || block->capacity <= arena->initialCapacity);
            if (keepBlock) {
                block->next = nullptr;
                if (keptTail) {
                    keptTail->next = block;
                } else {
                    keptHead = block;
                }
                keptTail = block;
                ++keptCount;
                keptBytes += block->capacity;
            } else {
                block->next = toFree;
                toFree = block;
                freedBytes += block->capacity;
            }
            block = next;
        }
        arena->retainedFirst = keptHead;
        arena->retainedBlockCount = keptCount;
        arena->retainedBytes = keptBytes;
        arena->reservedBytes = keptBytes;
        if (freedBytes) {
            gArenaRetainedBytes.fetch_sub(freedBytes, std::memory_order_relaxed);
            gArenaReservedBytes.fetch_sub(freedBytes, std::memory_order_relaxed);
        }
    }
    ArenaBlock* detached = appendBlockList(detachedActive, toFree);
    if (detached) {
        ArenaBlock* toFreeNow = nullptr;
        {
            std::lock_guard<std::mutex> lock(gArenaSlotMutex);
            rebuildAllocatedListLocked(arena);
            if (pinned && arena->externalPinCount.load(std::memory_order_acquire) != 0) {
                arena->deferredFreeFirst = appendBlockList(detached, arena->deferredFreeFirst);
            } else {
                toFreeNow = detached;
            }
        }
        freeBlockList(toFreeNow);
    }
    arena->storageEpoch.store(nextArenaStorageEpoch(), std::memory_order_release);
    ++arena->generation;
    ++arena->resetCount;
    gArenaResetCount.fetch_add(1, std::memory_order_relaxed);
}

extern "C" BRIX_WITHOUT_GC void
brixArenaRelease(void* opaque, size_t incarnation) {
    ArenaBlock* toFree = nullptr;
    {
        std::lock_guard<std::mutex> lock(gArenaSlotMutex);
        ArenaSlot* arena = slot(opaque, incarnation);
        if (!arena) {
            return;
        }
        freeTraced(arena);
        measureRemoved(activeBytesOf(arena));
        gArenaRetainedBytes.fetch_sub(arena->retainedBytes, std::memory_order_relaxed);
        gArenaReservedBytes.fetch_sub(arena->reservedBytes, std::memory_order_relaxed);
        ArenaBlock* active = arena->activeFirst;
        ArenaBlock* retained = arena->retainedFirst;
        arena->allocatedFirst.store(nullptr, std::memory_order_release);
        arena->activeFirst = nullptr;
        arena->activeLast = nullptr;
        arena->retainedFirst = nullptr;
        arena->dedicatedFirst = nullptr;
        arena->hasMark = false;
        arena->activeBlockCount = 0;
        arena->retainedBlockCount = 0;
        setActiveBytes(arena, 0);
        arena->reservedBytes = 0;
        arena->retainedBytes = 0;
        arena->live.store(false, std::memory_order_release);
        arena->storageEpoch.store(nextArenaStorageEpoch(), std::memory_order_release);
        ++arena->generation;
        gArenaLiveSlotCount.fetch_sub(1, std::memory_order_relaxed);
        ArenaBlock* blocks = appendBlockList(active, retained);
        if (arena->externalPinCount.load(std::memory_order_acquire) != 0) {
            arena->deferredFreeFirst = appendBlockList(blocks, arena->deferredFreeFirst);
            arena->pendingRelease = true;
        } else {
            toFree = appendBlockList(blocks, arena->deferredFreeFirst);
            arena->deferredFreeFirst = nullptr;
            arena->pendingRelease = false;
            finishRecycleSlotLocked(arena);
        }
    }
    freeBlockList(toFree);
}

extern "C" BRIX_WITHOUT_GC void
brixArenaReclaimDedicated(
    void* opaque,
    size_t incarnation,
    void* pointer,
    size_t byteSize) {
    if (!pointer || byteSize <= kMaximumArenaGrowthBlockBytes) {
        return;
    }
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena || arena->hasMark || !arena->dedicatedFirst || arena->tracedCount != 0) {
        return;
    }
    ArenaBlock** link = &arena->dedicatedFirst;
    ArenaBlock* target = nullptr;
    while (*link) {
        ArenaBlock* block = *link;
        if (block->payload == pointer && block->used == byteSize && block->capacity == byteSize) {
            *link = block->dedicatedNext;
            block->dedicatedNext = nullptr;
            target = block;
            break;
        }
        link = &block->dedicatedNext;
    }
    if (!target) {
        return;
    }
    arena->storageEpoch.store(nextArenaStorageEpoch(), std::memory_order_release);
    if (target->activePrev) {
        target->activePrev->next = target->next;
    } else {
        arena->activeFirst = target->next;
    }
    if (target->next) {
        target->next->activePrev = target->activePrev;
    } else {
        arena->activeLast = target->activePrev;
    }
    target->activePrev = nullptr;
    target->next = nullptr;
    --arena->activeBlockCount;
    const size_t removedUsed = target->used;
    const size_t removedCapacity = target->capacity;
    const size_t currentActive = activeBytesOf(arena);
    setActiveBytes(arena, currentActive >= removedUsed ? currentActive - removedUsed : 0);
    measureRemoved(removedUsed);
    arena->reservedBytes =
        arena->reservedBytes >= removedCapacity ? arena->reservedBytes - removedCapacity : 0;
    gArenaReservedBytes.fetch_sub(removedCapacity, std::memory_order_relaxed);
    ArenaBlock* toFreeNow = target;
    {
        std::lock_guard<std::mutex> lock(gArenaSlotMutex);
        ArenaBlock* head = arena->allocatedFirst.load(std::memory_order_relaxed);
        if (head == target) {
            arena->allocatedFirst.store(target->allocatedNext, std::memory_order_release);
        } else {
            ArenaBlock* prev = head;
            while (prev && prev->allocatedNext != target) {
                prev = prev->allocatedNext;
            }
            if (prev) {
                prev->allocatedNext = target->allocatedNext;
            }
        }
        if (__builtin_expect(arena->externalPinCount.load(std::memory_order_acquire) != 0, 0)) {
            target->next = arena->deferredFreeFirst;
            arena->deferredFreeFirst = target;
            toFreeNow = nullptr;
        }
    }
    freeArenaBlock(toFreeNow);
}

extern "C" BRIX_WITHOUT_GC size_t brixArenaGeneration(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->generation : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaState(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return !arena ? 2 : arena->resetCount ? 1 : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaActiveBlockCount(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->activeBlockCount : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaRetainedBlockCount(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->retainedBlockCount : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaActiveBytes(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? activeBytesOf(arena) : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaReservedBytes(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->reservedBytes : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaRetainedBytes(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->retainedBytes : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaPeakActiveBytes(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->peakActiveBytes : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaOwnerSystemBlockAllocationCount(
    void* opaque,
    size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->systemBlockAllocationCount : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaOwnerResetCount(
    void* opaque,
    size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->resetCount : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaOwnerRewindCount(
    void* opaque,
    size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->rewindCount : 0;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaSystemBlockAllocationCount(void) {
    return gArenaSystemBlockAllocationCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaSystemBlockFreeCount(void) {
    return gArenaSystemBlockFreeCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaRuntimeActiveBytes(void) {
    std::lock_guard<std::mutex> lock(gArenaSlotMutex);
    size_t total = 0;
    for (ArenaSlotPage* page = gArenaSlotPages; page; page = page->next) {
        for (const ArenaSlot& candidate : page->slots) {
            total += activeBytesOf(&candidate);
        }
    }
    return total;
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaRuntimeReservedBytes(void) {
    return gArenaReservedBytes.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaRuntimeRetainedBytes(void) {
    return gArenaRetainedBytes.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaRuntimePeakActiveBytes(void) {
    return gArenaPeakActiveBytes.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaMarkCount(void) {
    return gArenaMarkCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaRewindCount(void) {
    return gArenaRewindCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaResetCount(void) {
    return gArenaResetCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaSlotCount(void) {
    return gArenaSlotCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaLiveSlotCount(void) {
    return gArenaLiveSlotCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaManagedAllocationCount(void) {
    return gArenaManagedAllocationCount.load(std::memory_order_relaxed);
}
extern "C" BRIX_WITHOUT_GC size_t brixArenaZoneTransitionCount(void) {
    return 0;
}

extern "C" BRIX_WITHOUT_GC void*
brixArenaFindOwner(const void* data, size_t* incarnation, size_t* generation) {
    *incarnation = 0;
    *generation = 0;
    if (!gArenaLiveSlotCount.load(std::memory_order_relaxed)) {
        return nullptr;
    }
    const uintptr_t address = reinterpret_cast<uintptr_t>(data);
    std::lock_guard<std::mutex> lock(gArenaSlotMutex);
    for (ArenaSlotPage* page = gArenaSlotPages; page; page = page->next) {
        for (ArenaSlot& arena : page->slots) {
            if (!arena.live.load(std::memory_order_acquire)) {
                continue;
            }
            for (ArenaBlock* block = arena.allocatedFirst.load(std::memory_order_acquire); block;
                 block = block->allocatedNext) {
                const uintptr_t start = reinterpret_cast<uintptr_t>(block->payload);
                if (address >= start && address - start < block->capacity) {
                    *incarnation = arena.incarnation.load(std::memory_order_relaxed);
                    *generation = arena.generation;
                    return &arena;
                }
            }
        }
    }
    return nullptr;
}

extern "C" BRIX_WITHOUT_GC bool
brixArenaPin(void* opaque, size_t incarnation) {
    std::lock_guard<std::mutex> lock(gArenaSlotMutex);
    ArenaSlot* arena = slot(opaque, incarnation);
    if (!arena) {
        return false;
    }
    arena->externalPinCount.fetch_add(1, std::memory_order_acq_rel);
    return true;
}

extern "C" BRIX_WITHOUT_GC bool
brixArenaIsPinned(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena && arena->externalPinCount.load(std::memory_order_acquire) != 0;
}

extern "C" BRIX_WITHOUT_GC uint64_t
brixArenaStorageEpoch(void* opaque, size_t incarnation) {
    ArenaSlot* arena = slot(opaque, incarnation);
    return arena ? arena->storageEpoch.load(std::memory_order_acquire) : 0;
}

extern "C" BRIX_WITHOUT_GC uint64_t
brixArenaStorageEpochForAddress(const void* data) {
    if (!data || !gArenaLiveSlotCount.load(std::memory_order_relaxed)) {
        return 0;
    }
    const uintptr_t address = reinterpret_cast<uintptr_t>(data);
    std::lock_guard<std::mutex> lock(gArenaSlotMutex);
    for (ArenaSlotPage* page = gArenaSlotPages; page; page = page->next) {
        for (ArenaSlot& arena : page->slots) {
            if (!arena.live.load(std::memory_order_acquire)) {
                continue;
            }
            for (ArenaBlock* block = arena.allocatedFirst.load(std::memory_order_acquire); block;
                 block = block->allocatedNext) {
                const uintptr_t start = reinterpret_cast<uintptr_t>(block->payload);
                if (address >= start && address - start < block->capacity) {
                    return arena.storageEpoch.load(std::memory_order_acquire);
                }
            }
        }
    }
    return 0;
}

extern "C" BRIX_WITHOUT_GC void
brixArenaUnpin(void* opaque, size_t incarnation) {
    if (!opaque) {
        brixImmediateAbort("Arena unpin failed: null arena", nullptr, 0, 0);
        std::abort();
    }
    ArenaBlock* toFree = nullptr;
    const char* error = nullptr;
    {
        std::lock_guard<std::mutex> lock(gArenaSlotMutex);
        ArenaSlot* arena = static_cast<ArenaSlot*>(opaque);
        if (arena->incarnation.load(std::memory_order_relaxed) != incarnation) {
            error = "Arena unpin failed: incarnation mismatch";
        } else {
            const uint32_t current = arena->externalPinCount.load(std::memory_order_relaxed);
            if (current == 0) {
                error = "Arena unpin underflow";
            } else {
                arena->externalPinCount.store(current - 1, std::memory_order_release);
                if (current == 1) {
                    toFree = arena->deferredFreeFirst;
                    arena->deferredFreeFirst = nullptr;
                    if (arena->pendingRelease) {
                        arena->pendingRelease = false;
                        finishRecycleSlotLocked(arena);
                    }
                }
            }
        }
    }
    if (error) {
        brixImmediateAbort(error, nullptr, 0, 0);
        std::abort();
    }
    freeBlockList(toFree);
}
