/*
; benchmark.meta description: Gathers 1M U8 LOD levels into per-level U32 visible row lists for 128 passes.
; benchmark.meta timing: recommended
; benchmark.meta profiles: timing
*/

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    size_t lod0;
    size_t lod1;
    size_t lod2;
} VisibleCounts;

static void tile_fill(void *buffer, size_t element_size, size_t tile, size_t total) {
    uint8_t *base = (uint8_t *)buffer;
    size_t filled = tile;
    while (filled < total) {
        size_t remaining = total - filled;
        size_t chunk = filled < remaining ? filled : remaining;
        memcpy(base + filled * element_size, base, chunk * element_size);
        filled += chunk;
    }
}

__attribute__((noinline))
static VisibleCounts gather_instances(
    const uint8_t * restrict levels,
    uint32_t * restrict lod0,
    uint32_t * restrict lod1,
    uint32_t * restrict lod2,
    size_t count
) {
    size_t c0 = 0;
    size_t c1 = 0;
    size_t c2 = 0;
    for (size_t i = 0; i < count; i++) {
        uint8_t lv = levels[i];
        if (lv <= 2) {
            if (lv == 0) {
                lod0[c0++] = (uint32_t)i;
            } else if (lv == 1) {
                lod1[c1++] = (uint32_t)i;
            } else {
                lod2[c2++] = (uint32_t)i;
            }
        }
    }
    return (VisibleCounts){c0, c1, c2};
}

static uint8_t level_for_index(size_t i) {
    size_t bucket = ((i * 7) + (i >> 4)) & 31;
    if (bucket < 16) return 255;
    if (bucket < 20) return 0;
    if (bucket < 25) return 1;
    return 2;
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 128;
    uint8_t *levels = (uint8_t *)aligned_alloc(64, count * sizeof(uint8_t));
    uint32_t *lod0 = (uint32_t *)aligned_alloc(64, count * sizeof(uint32_t));
    uint32_t *lod1 = (uint32_t *)aligned_alloc(64, count * sizeof(uint32_t));
    uint32_t *lod2 = (uint32_t *)aligned_alloc(64, count * sizeof(uint32_t));
    if (!levels || !lod0 || !lod1 || !lod2) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        levels[i] = level_for_index(i);
    }
    tile_fill(levels, sizeof(uint8_t), tile, count);

    uint64_t checksum = 0;
    VisibleCounts last_counts = {0, 0, 0};
    for (size_t pass = 0; pass < passes; pass++) {
        size_t slot = (pass * 997) % count;
        levels[slot] = (uint8_t)(pass & 3);
        VisibleCounts counts = gather_instances(levels, lod0, lod1, lod2, count);
        last_counts = counts;
        checksum += (uint64_t)counts.lod0;
        checksum += (uint64_t)counts.lod1 * 3ULL;
        checksum += (uint64_t)counts.lod2 * 7ULL;
        if (counts.lod0 > 0) checksum += (uint64_t)lod0[pass % counts.lod0];
        if (counts.lod1 > 0) checksum += (uint64_t)lod1[pass % counts.lod1];
        if (counts.lod2 > 0) checksum += (uint64_t)lod2[pass % counts.lod2];
    }
    for (size_t i = 0; i < last_counts.lod0; i += 61) {
        checksum += (uint64_t)lod0[i] * 3ULL;
    }
    for (size_t i = 0; i < last_counts.lod1; i += 61) {
        checksum += (uint64_t)lod1[i] * 5ULL;
    }
    for (size_t i = 0; i < last_counts.lod2; i += 61) {
        checksum += (uint64_t)lod2[i] * 11ULL;
    }
    printf("bench-result graphics3d-c/gather checksum=%llu\n", (unsigned long long)checksum);
    free(levels);
    free(lod0);
    free(lod1);
    free(lod2);
    return 0;
}
