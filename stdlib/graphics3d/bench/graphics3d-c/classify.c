/*
; benchmark.meta description: Frustum culls and assigns LOD levels for 1M Instance rows across 128 passes using simd.h.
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
    float nx;
    float ny;
    float nz;
    float d;
} Plane;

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
static void classify_instances(
    const Vec3 * restrict positions,
    const float * restrict scales,
    uint8_t * restrict out,
    size_t count,
    const Plane planes[6],
    float bounding_radius,
    Vec3 cam,
    float proj_scale,
    float lod0_threshold,
    float lod1_threshold
) {
    float nx0 = planes[0].nx, ny0 = planes[0].ny, nz0 = planes[0].nz, d0 = planes[0].d;
    float nx1 = planes[1].nx, ny1 = planes[1].ny, nz1 = planes[1].nz, d1 = planes[1].d;
    float nx2 = planes[2].nx, ny2 = planes[2].ny, nz2 = planes[2].nz, d2 = planes[2].d;
    float nx3 = planes[3].nx, ny3 = planes[3].ny, nz3 = planes[3].nz, d3 = planes[3].d;
    float nx4 = planes[4].nx, ny4 = planes[4].ny, nz4 = planes[4].nz, d4 = planes[4].d;
    float nx5 = planes[5].nx, ny5 = planes[5].ny, nz5 = planes[5].nz, d5 = planes[5].d;
    float cx = cam.x, cy = cam.y, cz = cam.z;
    float rad = bounding_radius > 0.0f ? bounding_radius : 0.0f;
    float ps = proj_scale > 0.0f ? proj_scale : 0.0f;
    float t0 = lod0_threshold > 0.0f ? lod0_threshold : 0.0f;
    float t1 = lod1_threshold > 0.0f ? lod1_threshold : 0.0f;
    float t0_sq = t0 * t0;
    float t1_sq = t1 * t1;

    for (size_t i = 0; i < count; i++) {
        float px = positions[i].x;
        float py = positions[i].y;
        float pz = positions[i].z;
        float r = rad * scales[i];
        int visible = (r > 0.0f)
                    & (fmaf(nx0, px, fmaf(ny0, py, fmaf(nz0, pz, d0))) + r >= 0.0f)
                    & (fmaf(nx1, px, fmaf(ny1, py, fmaf(nz1, pz, d1))) + r >= 0.0f)
                    & (fmaf(nx2, px, fmaf(ny2, py, fmaf(nz2, pz, d2))) + r >= 0.0f)
                    & (fmaf(nx3, px, fmaf(ny3, py, fmaf(nz3, pz, d3))) + r >= 0.0f)
                    & (fmaf(nx4, px, fmaf(ny4, py, fmaf(nz4, pz, d4))) + r >= 0.0f)
                    & (fmaf(nx5, px, fmaf(ny5, py, fmaf(nz5, pz, d5))) + r >= 0.0f);
        float dx = px - cx;
        float dy = py - cy;
        float dz = pz - cz;
        float dist2 = fmaf(dx, dx, fmaf(dy, dy, dz * dz));
        float pr = r * ps;
        float pr2 = pr * pr;
        uint8_t lod = (pr2 >= t0_sq * dist2) ? 0 : ((pr2 >= t1_sq * dist2) ? 1 : 2);
        out[i] = visible ? lod : 255;
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 128;
    Vec3 *positions = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    float *scales = (float *)aligned_alloc(64, count * sizeof(float));
    uint8_t *out = (uint8_t *)aligned_alloc(64, count * sizeof(uint8_t));
    if (!positions || !scales || !out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        positions[i] = (Vec3){
            (float)((int64_t)(i & 255) - 128) * 0.5f,
            (float)((int64_t)((i * 3 + 17) & 255) - 128) * 0.5f,
            (float)((int64_t)((i * 7 + 31) & 255) - 64) * 0.5f
        };
        scales[i] = ((i & 31) == 0) ? 0.0f : (float)((i & 15) + 1) * 0.25f;
    }
    tile_fill(positions, sizeof(Vec3), tile, count);
    tile_fill(scales, sizeof(float), tile, count);

    Plane planes[6] = {
        { 0.875f,  0.0f,   0.25f, 24.0f},
        {-0.875f,  0.0f,   0.25f, 24.0f},
        { 0.0f,    0.875f, 0.25f, 20.0f},
        { 0.0f,   -0.875f, 0.25f, 20.0f},
        { 0.0f,    0.0f,   1.0f,  16.0f},
        { 0.0f,    0.0f,  -1.0f,  64.0f}
    };
    uint64_t checksum = 0;
    for (size_t pass = 0; pass < passes; pass++) {
        planes[0].d = 24.0f + (float)pass * 0.125f;
        Vec3 cam = {(float)(pass & 7) * 0.25f, -4.0f, -18.0f};
        classify_instances(positions, scales, out, count, planes, 1.0f, cam, 1.5f, 0.12f, 0.04f);
        checksum += (uint64_t)out[(pass * 997) % count];
    }
    for (size_t i = 0; i < count; i += 61) {
        checksum += (uint64_t)out[i] * (uint64_t)((i & 255) + 1);
    }
    printf("bench-result graphics3d-c/classify checksum=%llu\n", (unsigned long long)checksum);
    free(positions);
    free(scales);
    free(out);
    return 0;
}
