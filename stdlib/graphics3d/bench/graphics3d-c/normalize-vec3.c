/*
; benchmark.meta description: Normalizes 1M packed Vec3 values for 320 passes using simd.h.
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

static inline float nonzero_component(size_t raw) {
    int64_t shifted = (int64_t)(raw & 63) - 32;
    return (float)(shifted >= 0 ? shifted + 1 : shifted) * 0.25f;
}

__attribute__((noinline))
static void normalize_vec3(const Vec3 * restrict points, Vec3 * restrict out, size_t count) {
    for (size_t i = 0; i < count; i++) {
        float x = points[i].x;
        float y = points[i].y;
        float z = points[i].z;
        float inv = 1.0f / sqrtf(x * x + y * y + z * z);
        out[i].x = x * inv;
        out[i].y = y * inv;
        out[i].z = z * inv;
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 320;
    Vec3 *points = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    Vec3 *out = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    if (!points || !out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        points[i].x = nonzero_component(i);
        points[i].y = nonzero_component(i * 5 + 11);
        points[i].z = nonzero_component(i * 11 + 23);
    }
    tile_fill(points, sizeof(Vec3), tile, count);
    double sample = 0.0;
    for (size_t pass = 0; pass < passes; pass++) {
        size_t slot = (pass * 997) % count;
        points[slot].x += 0.25f;
        normalize_vec3(points, out, count);
        Vec3 q = out[slot];
        sample += (double)fabsf(q.x) + (double)fabsf(q.y) + (double)fabsf(q.z);
    }
    double total = sample;
    for (size_t i = 0; i < count; i += 61) {
        double mag = (double)fabsf(out[i].x) + (double)fabsf(out[i].y) + (double)fabsf(out[i].z);
        total += mag * (double)((i & 7) + 1);
    }
    uint64_t checksum = (uint64_t)floor(total * 1000.0 + 0.5);
    printf("bench-result graphics3d-c/normalize-vec3 checksum=%llu\n", (unsigned long long)checksum);
    free(points);
    free(out);
    return 0;
}
