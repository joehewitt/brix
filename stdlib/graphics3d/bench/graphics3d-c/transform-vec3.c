/*
; benchmark.meta description: Transforms 1M packed 12-byte Vec3 values by a 4x4 matrix for 256 passes using simd.h.
; benchmark.meta timing: recommended
; benchmark.meta profiles: timing
*/

#include <simd/simd.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    float x;
    float y;
    float z;
} Vec3;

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
static void transform_vec3(const Vec3 * restrict points, Vec3 * restrict out, size_t count, simd_float4x4 m) {
    float m00 = m.columns[0].x, m01 = m.columns[0].y, m02 = m.columns[0].z;
    float m10 = m.columns[1].x, m11 = m.columns[1].y, m12 = m.columns[1].z;
    float m20 = m.columns[2].x, m21 = m.columns[2].y, m22 = m.columns[2].z;
    float m30 = m.columns[3].x, m31 = m.columns[3].y, m32 = m.columns[3].z;
    for (size_t i = 0; i < count; i++) {
        float x = points[i].x;
        float y = points[i].y;
        float z = points[i].z;
        out[i].x = m00 * x + m10 * y + m20 * z + m30;
        out[i].y = m01 * x + m11 * y + m21 * z + m31;
        out[i].z = m02 * x + m12 * y + m22 * z + m32;
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 256;
    Vec3 *points = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    Vec3 *out = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    if (!points || !out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        points[i].x = (float)((int64_t)(i & 255) - 128) * 0.125f;
        points[i].y = (float)((int64_t)((i * 3 + 7) & 255) - 128) * 0.125f;
        points[i].z = (float)((int64_t)((i * 5 + 19) & 255) - 128) * 0.125f;
    }
    tile_fill(points, sizeof(Vec3), tile, count);
    uint64_t checksum = 0;
    for (size_t pass = 0; pass < passes; pass++) {
        simd_float4x4 m = {{
            simd_make_float4(0.875f, 0.25f, -0.375f, 0.0f),
            simd_make_float4(-0.25f, 0.9375f, 0.125f, 0.0f),
            simd_make_float4(0.375f, -0.125f, 0.875f, 0.0f),
            simd_make_float4(1.5f + (float)pass * 0.0625f, -2.25f + (float)pass * 0.03125f, 0.75f - (float)pass * 0.0625f, 1.0f)
        }};
        transform_vec3(points, out, count, m);
        Vec3 p = out[(pass * 997) % count];
        checksum += (uint64_t)((int64_t)((p.x + p.y + p.z) * 256.0f) + 65536);
    }
    for (size_t i = 0; i < count; i += 61) {
        int64_t q = (int64_t)(out[i].x * 256.0f) + (int64_t)(out[i].y * 256.0f) + (int64_t)(out[i].z * 256.0f) + 65536;
        checksum += (uint64_t)q * (uint64_t)((i & 7) + 1);
    }
    printf("bench-result graphics3d-c/transform-vec3 checksum=%llu\n", (unsigned long long)checksum);
    free(points);
    free(out);
    return 0;
}
