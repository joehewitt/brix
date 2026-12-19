/*
; benchmark.meta description: Computes the dot product of two 1M F32 arrays for 1536 passes using four-accumulator simd.h.
; benchmark.meta timing: recommended
; benchmark.meta profiles: timing
*/

#include <math.h>
#include <simd/simd.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
static float dot_product(const simd_float4 * restrict a, const simd_float4 * restrict b, size_t count4) {
    simd_float4 acc0 = 0.0f;
    simd_float4 acc1 = 0.0f;
    simd_float4 acc2 = 0.0f;
    simd_float4 acc3 = 0.0f;
    size_t i = 0;
    for (; i + 3 < count4; i += 4) {
        acc0 += a[i]     * b[i];
        acc1 += a[i + 1] * b[i + 1];
        acc2 += a[i + 2] * b[i + 2];
        acc3 += a[i + 3] * b[i + 3];
    }
    for (; i < count4; i++) {
        acc0 += a[i] * b[i];
    }
    return simd_reduce_add((acc0 + acc1) + (acc2 + acc3));
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 1536;
    float *a = (float *)aligned_alloc(64, count * sizeof(float));
    float *b = (float *)aligned_alloc(64, count * sizeof(float));
    if (!a || !b) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        a[i] = (float)((int64_t)(i & 63) - 31) * 0.015625f;
        b[i] = (float)((int64_t)((i * 5 + 3) & 63) - 31) * 0.015625f;
    }
    tile_fill(a, sizeof(float), tile, count);
    tile_fill(b, sizeof(float), tile, count);
    double total = 0.0;
    for (size_t pass = 0; pass < passes; pass++) {
        size_t slot = (pass * 997) % count;
        a[slot] += 0.0625f;
        total += (double)dot_product((const simd_float4 *)a, (const simd_float4 *)b, count / 4);
    }
    uint64_t checksum = (uint64_t)floor(fabs(total) * 100.0 + 0.5);
    printf("bench-result lanes-c/dot-product checksum=%llu\n", (unsigned long long)checksum);
    free(a);
    free(b);
    return 0;
}
