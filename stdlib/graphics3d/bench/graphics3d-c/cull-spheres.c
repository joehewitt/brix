/*
; benchmark.meta description: Culls 1M spheres against six frustum planes for 64 passes using simd.h.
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
static void cull_spheres(const simd_float4 * restrict spheres, uint8_t * restrict out, size_t count, const Plane planes[6]) {
    simd_float4 nx0 = planes[0].nx, ny0 = planes[0].ny, nz0 = planes[0].nz, d0 = planes[0].d;
    simd_float4 nx1 = planes[1].nx, ny1 = planes[1].ny, nz1 = planes[1].nz, d1 = planes[1].d;
    simd_float4 nx2 = planes[2].nx, ny2 = planes[2].ny, nz2 = planes[2].nz, d2 = planes[2].d;
    simd_float4 nx3 = planes[3].nx, ny3 = planes[3].ny, nz3 = planes[3].nz, d3 = planes[3].d;
    simd_float4 nx4 = planes[4].nx, ny4 = planes[4].ny, nz4 = planes[4].nz, d4 = planes[4].d;
    simd_float4 nx5 = planes[5].nx, ny5 = planes[5].ny, nz5 = planes[5].nz, d5 = planes[5].d;
    size_t i = 0;
    for (; i + 3 < count; i += 4) {
        simd_float4x4 m = simd_transpose((simd_float4x4){{spheres[i], spheres[i + 1], spheres[i + 2], spheres[i + 3]}});
        simd_float4 cx = m.columns[0];
        simd_float4 cy = m.columns[1];
        simd_float4 cz = m.columns[2];
        simd_float4 r = m.columns[3];
        simd_int4 vis = (nx0 * cx + ny0 * cy + nz0 * cz + d0 + r >= 0.0f)
                      & (nx1 * cx + ny1 * cy + nz1 * cz + d1 + r >= 0.0f)
                      & (nx2 * cx + ny2 * cy + nz2 * cz + d2 + r >= 0.0f)
                      & (nx3 * cx + ny3 * cy + nz3 * cz + d3 + r >= 0.0f)
                      & (nx4 * cx + ny4 * cy + nz4 * cz + d4 + r >= 0.0f)
                      & (nx5 * cx + ny5 * cy + nz5 * cz + d5 + r >= 0.0f);
        out[i]     = (uint8_t)(vis[0] & 1);
        out[i + 1] = (uint8_t)(vis[1] & 1);
        out[i + 2] = (uint8_t)(vis[2] & 1);
        out[i + 3] = (uint8_t)(vis[3] & 1);
    }
    for (; i < count; i++) {
        float cx = spheres[i].x, cy = spheres[i].y, cz = spheres[i].z, r = spheres[i].w;
        int v = (planes[0].nx * cx + planes[0].ny * cy + planes[0].nz * cz + planes[0].d + r >= 0.0f)
              & (planes[1].nx * cx + planes[1].ny * cy + planes[1].nz * cz + planes[1].d + r >= 0.0f)
              & (planes[2].nx * cx + planes[2].ny * cy + planes[2].nz * cz + planes[2].d + r >= 0.0f)
              & (planes[3].nx * cx + planes[3].ny * cy + planes[3].nz * cz + planes[3].d + r >= 0.0f)
              & (planes[4].nx * cx + planes[4].ny * cy + planes[4].nz * cz + planes[4].d + r >= 0.0f)
              & (planes[5].nx * cx + planes[5].ny * cy + planes[5].nz * cz + planes[5].d + r >= 0.0f);
        out[i] = (uint8_t)v;
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 64;
    simd_float4 *spheres = (simd_float4 *)aligned_alloc(64, count * sizeof(simd_float4));
    uint8_t *out = (uint8_t *)aligned_alloc(64, count * sizeof(uint8_t));
    if (!spheres || !out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        float cx = (float)((int64_t)(i & 255) - 128) * 0.5f;
        float cy = (float)((int64_t)((i * 3 + 17) & 255) - 128) * 0.5f;
        float cz = (float)((int64_t)((i * 7 + 31) & 255) - 64) * 0.5f;
        float r = (float)((i & 15) + 1) * 0.25f;
        spheres[i] = simd_make_float4(cx, cy, cz, r);
    }
    tile_fill(spheres, sizeof(simd_float4), tile, count);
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
        cull_spheres(spheres, out, count, planes);
        checksum += (uint64_t)out[(pass * 997) % count];
    }
    for (size_t i = 0; i < count; i += 61) {
        checksum += (uint64_t)out[i] * (uint64_t)((i & 255) + 1);
    }
    printf("bench-result graphics3d-c/cull-spheres checksum=%llu\n", (unsigned long long)checksum);
    free(spheres);
    free(out);
    return 0;
}
