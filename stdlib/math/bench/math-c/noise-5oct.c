/*
; benchmark.meta description: Evaluates five-octave 3D value noise at 256K points for 24 passes using simd.h.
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
#include <tgmath.h>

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

static inline simd_float4 hash3_4(simd_uint4 ix, simd_uint4 iy, simd_uint4 iz) {
    simd_uint4 h = ix * 374761393u + iy * 668265263u + iz * 2147483647u;
    h = (h ^ (h >> 13)) * 1274126177u;
    h = h ^ (h >> 16);
    return simd_float(h & 0x00ffffffu) * (1.0f / 16777216.0f);
}

static inline simd_float4 value_noise_3d_4(simd_float4 x, simd_float4 y, simd_float4 z) {
    simd_float4 flx = floor(x);
    simd_float4 fly = floor(y);
    simd_float4 flz = floor(z);
    simd_uint4 ix0 = simd_uint(simd_int(flx));
    simd_uint4 iy0 = simd_uint(simd_int(fly));
    simd_uint4 iz0 = simd_uint(simd_int(flz));
    simd_uint4 ix1 = ix0 + 1u;
    simd_uint4 iy1 = iy0 + 1u;
    simd_uint4 iz1 = iz0 + 1u;
    simd_float4 fx = x - flx;
    simd_float4 fy = y - fly;
    simd_float4 fz = z - flz;
    simd_float4 ux = fx * fx * fx * (fx * (fx * 6.0f - 15.0f) + 10.0f);
    simd_float4 uy = fy * fy * fy * (fy * (fy * 6.0f - 15.0f) + 10.0f);
    simd_float4 uz = fz * fz * fz * (fz * (fz * 6.0f - 15.0f) + 10.0f);
    simd_float4 c000 = hash3_4(ix0, iy0, iz0);
    simd_float4 c100 = hash3_4(ix1, iy0, iz0);
    simd_float4 c010 = hash3_4(ix0, iy1, iz0);
    simd_float4 c110 = hash3_4(ix1, iy1, iz0);
    simd_float4 c001 = hash3_4(ix0, iy0, iz1);
    simd_float4 c101 = hash3_4(ix1, iy0, iz1);
    simd_float4 c011 = hash3_4(ix0, iy1, iz1);
    simd_float4 c111 = hash3_4(ix1, iy1, iz1);
    simd_float4 x00 = c000 + (c100 - c000) * ux;
    simd_float4 x10 = c010 + (c110 - c010) * ux;
    simd_float4 x01 = c001 + (c101 - c001) * ux;
    simd_float4 x11 = c011 + (c111 - c011) * ux;
    simd_float4 y0 = x00 + (x10 - x00) * uy;
    simd_float4 y1 = x01 + (x11 - x01) * uy;
    return y0 + (y1 - y0) * uz;
}

__attribute__((noinline))
static void eval_noise_5oct(const Vec3 * restrict points, float * restrict out, size_t count, float offset) {
    simd_float4 voff = offset;
    for (size_t i = 0; i < count; i += 4) {
        simd_float4 px = simd_make_float4(points[i].x, points[i + 1].x, points[i + 2].x, points[i + 3].x) + voff;
        simd_float4 py = simd_make_float4(points[i].y, points[i + 1].y, points[i + 2].y, points[i + 3].y);
        simd_float4 pz = simd_make_float4(points[i].z, points[i + 1].z, points[i + 2].z, points[i + 3].z);
        simd_float4 sum = 0.0f;
        simd_float4 freq = 1.0f;
        simd_float4 amp = 0.5f;
        for (int oct = 0; oct < 5; oct++) {
            sum += amp * value_noise_3d_4(px * freq, py * freq, pz * freq);
            freq *= 2.0f;
            amp *= 0.5f;
        }
        *(simd_float4 *)(out + i) = sum;
    }
}

int main(void) {
    const size_t count = 256000;
    const size_t tile = 4096;
    const size_t passes = 24;
    Vec3 *points = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    float *out = (float *)aligned_alloc(64, count * sizeof(float));
    if (!points || !out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        points[i].x = (float)(i & 255) * 0.0625f + 1.0f;
        points[i].y = (float)((i >> 8) & 255) * 0.0625f + 2.0f;
        points[i].z = (float)(((i * 7 + 13) >> 4) & 255) * 0.0625f + 3.0f;
    }
    tile_fill(points, sizeof(Vec3), tile, count);
    double sample = 0.0;
    for (size_t pass = 0; pass < passes; pass++) {
        float offset = (float)pass * 0.25f;
        eval_noise_5oct(points, out, count, offset);
        sample += (double)out[(pass * 997) % count];
    }
    double total = sample;
    for (size_t i = 0; i < count; i += 61) {
        total += (double)out[i];
    }
    uint64_t checksum = (uint64_t)floor(total * 100.0 + 0.5);
    printf("bench-result math-c/noise-5oct checksum=%llu\n", (unsigned long long)checksum);
    free(points);
    free(out);
    return 0;
}
