/*
; benchmark.meta description: Computes axis-aligned min and max bounds of 1M packed Vec3 values for 400 passes using simd.h.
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

typedef struct {
    float x;
    float y;
    float z;
} Vec3;

typedef struct {
    Vec3 min;
    Vec3 max;
} Bounds3;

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
static Bounds3 bounds_vec3(const Vec3 * restrict points, size_t count) {
    const simd_float4 *p = (const simd_float4 *)points;
    size_t chunks = count / 4;
    simd_float4 min0 = p[0];
    simd_float4 min1 = p[1];
    simd_float4 min2 = p[2];
    simd_float4 max0 = min0;
    simd_float4 max1 = min1;
    simd_float4 max2 = min2;
    for (size_t c = 1; c < chunks; c++) {
        simd_float4 a = p[c * 3];
        simd_float4 b = p[c * 3 + 1];
        simd_float4 d = p[c * 3 + 2];
        min0 = simd_min(min0, a);
        max0 = simd_max(max0, a);
        min1 = simd_min(min1, b);
        max1 = simd_max(max1, b);
        min2 = simd_min(min2, d);
        max2 = simd_max(max2, d);
    }
    float minx = fminf(fminf(min0[0], min0[3]), fminf(min1[2], min2[1]));
    float miny = fminf(fminf(min0[1], min1[0]), fminf(min1[3], min2[2]));
    float minz = fminf(fminf(min0[2], min1[1]), fminf(min2[0], min2[3]));
    float maxx = fmaxf(fmaxf(max0[0], max0[3]), fmaxf(max1[2], max2[1]));
    float maxy = fmaxf(fmaxf(max0[1], max1[0]), fmaxf(max1[3], max2[2]));
    float maxz = fmaxf(fmaxf(max0[2], max1[1]), fmaxf(max2[0], max2[3]));
    for (size_t i = chunks * 4; i < count; i++) {
        minx = fminf(minx, points[i].x);
        miny = fminf(miny, points[i].y);
        minz = fminf(minz, points[i].z);
        maxx = fmaxf(maxx, points[i].x);
        maxy = fmaxf(maxy, points[i].y);
        maxz = fmaxf(maxz, points[i].z);
    }
    Bounds3 box = {{minx, miny, minz}, {maxx, maxy, maxz}};
    return box;
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 400;
    Vec3 *points = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    if (!points) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        points[i].x = (float)((int64_t)((i * 13 + 7) % 10007) - 5003) * 0.0625f;
        points[i].y = (float)((int64_t)((i * 29 + 11) % 10009) - 5004) * 0.0625f;
        points[i].z = (float)((int64_t)((i * 43 + 17) % 10037) - 5018) * 0.0625f;
    }
    tile_fill(points, sizeof(Vec3), tile, count);
    uint64_t checksum = 0;
    for (size_t pass = 0; pass < passes; pass++) {
        size_t slot = (pass * 997) % count;
        points[slot].x = -320.0f - (float)pass * 0.25f;
        points[slot].y = 320.0f + (float)pass * 0.25f;
        points[slot].z = -320.0f - (float)pass * 0.125f;
        Bounds3 box = bounds_vec3(points, count);
        float span = (box.max.x - box.min.x) + (box.max.y - box.min.y) + (box.max.z - box.min.z);
        checksum += (uint64_t)(int64_t)(span * 16.0f);
    }
    printf("bench-result graphics3d-c/bounds-vec3 checksum=%llu\n", (unsigned long long)checksum);
    free(points);
    return 0;
}
