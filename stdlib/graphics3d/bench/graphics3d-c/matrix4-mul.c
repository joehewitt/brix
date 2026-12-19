/*
; benchmark.meta description: Computes 1M 4x4 matrix products for 48 passes using simd_mul.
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

static inline float entry_value(size_t seed) {
    return (float)((int64_t)(seed & 31) - 16) * 0.0625f;
}

static inline simd_float4x4 matrix_for_index(size_t index, size_t salt) {
    size_t base = index * salt + salt;
    simd_float4x4 m = {{
        simd_make_float4(entry_value(base + 0), entry_value(base + 1), entry_value(base + 2), entry_value(base + 3)),
        simd_make_float4(entry_value(base + 4), entry_value(base + 5), entry_value(base + 6), entry_value(base + 7)),
        simd_make_float4(entry_value(base + 8), entry_value(base + 9), entry_value(base + 10), entry_value(base + 11)),
        simd_make_float4(entry_value(base + 12), entry_value(base + 13), entry_value(base + 14), entry_value(base + 15))
    }};
    return m;
}

__attribute__((noinline))
static void matrix4_mul(const simd_float4x4 * restrict left, const simd_float4x4 * restrict right, simd_float4x4 * restrict out, size_t count) {
    for (size_t i = 0; i < count; i++) {
        out[i] = simd_mul(left[i], right[i]);
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 48;
    simd_float4x4 *left = (simd_float4x4 *)aligned_alloc(64, count * sizeof(simd_float4x4));
    simd_float4x4 *right = (simd_float4x4 *)aligned_alloc(64, count * sizeof(simd_float4x4));
    simd_float4x4 *out = (simd_float4x4 *)aligned_alloc(64, count * sizeof(simd_float4x4));
    if (!left || !right || !out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        left[i] = matrix_for_index(i, 1);
        right[i] = matrix_for_index(i, 7);
    }
    tile_fill(left, sizeof(simd_float4x4), tile, count);
    tile_fill(right, sizeof(simd_float4x4), tile, count);
    uint64_t checksum = 0;
    for (size_t pass = 0; pass < passes; pass++) {
        size_t slot = (pass * 997) % count;
        left[slot].columns[0].x += 0.0625f;
        matrix4_mul(left, right, out, count);
        simd_float4x4 m = out[slot];
        float diag = m.columns[0].x + m.columns[1].y + m.columns[2].z + m.columns[3].w;
        checksum += (uint64_t)((int64_t)(diag * 256.0f) + 8192);
    }
    for (size_t i = 0; i < count; i += 61) {
        simd_float4x4 m = out[i];
        float sum = m.columns[0].x + m.columns[0].y + m.columns[0].z + m.columns[0].w
                  + m.columns[1].x + m.columns[1].y + m.columns[1].z + m.columns[1].w
                  + m.columns[2].x + m.columns[2].y + m.columns[2].z + m.columns[2].w
                  + m.columns[3].x + m.columns[3].y + m.columns[3].z + m.columns[3].w;
        int64_t q = (int64_t)(sum * 256.0f) + 16384;
        checksum += (uint64_t)q * (uint64_t)((i & 7) + 1);
    }
    printf("bench-result graphics3d-c/matrix4-mul checksum=%llu\n", (unsigned long long)checksum);
    free(left);
    free(right);
    free(out);
    return 0;
}
