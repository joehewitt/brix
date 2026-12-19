/*
; benchmark.meta description: Converts 1M F64 Point3 world positions to camera-relative F32 Vec3 values for 128 passes using simd.h.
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
    double x;
    double y;
    double z;
} Point3;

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
static void point3_camera_relative(const Point3 * restrict points, Vec3 * restrict out, size_t count, Point3 camera) {
    double cx = camera.x;
    double cy = camera.y;
    double cz = camera.z;
    for (size_t i = 0; i < count; i++) {
        out[i].x = (float)(points[i].x - cx);
        out[i].y = (float)(points[i].y - cy);
        out[i].z = (float)(points[i].z - cz);
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 128;
    Point3 *points = (Point3 *)aligned_alloc(64, count * sizeof(Point3));
    Vec3 *out = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    if (!points || !out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        points[i].x = 1000000.0 + (double)((int64_t)(i & 511) - 256) * 0.0625;
        points[i].y = -500000.0 + (double)((int64_t)((i * 3 + 11) & 511) - 256) * 0.0625;
        points[i].z = 250000.0 + (double)((int64_t)((i * 7 + 29) & 511) - 256) * 0.0625;
    }
    tile_fill(points, sizeof(Point3), tile, count);
    uint64_t checksum = 0;
    for (size_t pass = 0; pass < passes; pass++) {
        Point3 camera = {
            1000000.0 + (double)pass * 0.25,
            -500000.0 - (double)pass * 0.125,
            250000.0 + (double)pass * 0.0625
        };
        point3_camera_relative(points, out, count, camera);
        Vec3 v = out[(pass * 997) % count];
        checksum += (uint64_t)((int64_t)((v.x + v.y + v.z) * 16.0f) + 4096);
    }
    for (size_t i = 0; i < count; i += 61) {
        int64_t q = (int64_t)(out[i].x * 16.0f) + (int64_t)(out[i].y * 16.0f) + (int64_t)(out[i].z * 16.0f) + 4096;
        checksum += (uint64_t)q * (uint64_t)((i & 7) + 1);
    }
    printf("bench-result graphics3d-c/point3-camera-relative checksum=%llu\n", (unsigned long long)checksum);
    free(points);
    free(out);
    return 0;
}
