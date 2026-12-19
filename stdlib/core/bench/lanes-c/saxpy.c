/*
; benchmark.meta description: Computes y += a * x over 1M F32 values for 2560 passes using simd.h.
; benchmark.meta timing: recommended
; benchmark.meta profiles: timing
*/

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
static void saxpy(const simd_float4 * restrict x, simd_float4 * restrict y, size_t count4, float scale) {
    simd_float4 va = scale;
    size_t i = 0;
    for (; i + 3 < count4; i += 4) {
        y[i]     += va * x[i];
        y[i + 1] += va * x[i + 1];
        y[i + 2] += va * x[i + 2];
        y[i + 3] += va * x[i + 3];
    }
    for (; i < count4; i++) {
        y[i] += va * x[i];
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 2560;
    float *x = (float *)aligned_alloc(64, count * sizeof(float));
    float *y = (float *)aligned_alloc(64, count * sizeof(float));
    if (!x || !y) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        x[i] = (float)((int64_t)(i & 255) - 128) * 0.125f;
        y[i] = (float)((int64_t)((i * 7 + 13) & 255) - 128) * 0.0625f;
    }
    tile_fill(x, sizeof(float), tile, count);
    tile_fill(y, sizeof(float), tile, count);
    for (size_t pass = 0; pass < passes; pass++) {
        float scale = (pass % 2 == 0) ? 0.375f : -0.3125f;
        saxpy((const simd_float4 *)x, (simd_float4 *)y, count / 4, scale);
    }
    uint64_t checksum = 0;
    for (size_t i = 0; i < count; i += 61) {
        int64_t scaled = (int64_t)(y[i] * 128.0f) + 262144;
        checksum += (uint64_t)scaled * (uint64_t)((i & 15) + 1);
    }
    printf("bench-result lanes-c/saxpy checksum=%llu\n", (unsigned long long)checksum);
    free(x);
    free(y);
    return 0;
}
