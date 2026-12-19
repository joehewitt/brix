/*
; benchmark.meta description: Composes 1M Instance table rows with a parent transform for 64 passes using simd.h.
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
    float x;
    float y;
    float z;
    float w;
} Quat;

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

static Quat quat_normalized(Quat q) {
    float len = sqrtf(fmaf(q.x, q.x, fmaf(q.y, q.y, fmaf(q.z, q.z, q.w * q.w))));
    if (len <= 0.0f) {
        return (Quat){0.0f, 0.0f, 0.0f, 1.0f};
    }
    float inv = 1.0f / len;
    return (Quat){q.x * inv, q.y * inv, q.z * inv, q.w * inv};
}

__attribute__((noinline))
static void compose_instances(
    const Vec3 * restrict src_pos,
    const Quat * restrict src_rot,
    const float * restrict src_scale,
    const Vec3 * restrict src_tint,
    Vec3 * restrict dst_pos,
    Quat * restrict dst_rot,
    float * restrict dst_scale,
    Vec3 * restrict dst_tint,
    size_t count,
    Vec3 ppos,
    Quat prot,
    float pscale
) {
    Quat q = quat_normalized(prot);
    float qx = q.x, qy = q.y, qz = q.z, qw = q.w;
    float two_s = 2.0f * pscale;
    float xx = qx * qx, yy = qy * qy, zz = qz * qz;
    float xy = qx * qy, xz = qx * qz, yz = qy * qz;
    float wx = qw * qx, wy = qw * qy, wz = qw * qz;
    float r00 = (1.0f - 2.0f * (yy + zz)) * pscale;
    float r01 = (xy - wz) * two_s;
    float r02 = (xz + wy) * two_s;
    float r10 = (xy + wz) * two_s;
    float r11 = (1.0f - 2.0f * (xx + zz)) * pscale;
    float r12 = (yz - wx) * two_s;
    float r20 = (xz - wy) * two_s;
    float r21 = (yz + wx) * two_s;
    float r22 = (1.0f - 2.0f * (xx + yy)) * pscale;
    float tx = ppos.x, ty = ppos.y, tz = ppos.z;

    for (size_t i = 0; i < count; i++) {
        float px = src_pos[i].x, py = src_pos[i].y, pz = src_pos[i].z;
        dst_pos[i].x = fmaf(r00, px, fmaf(r01, py, fmaf(r02, pz, tx)));
        dst_pos[i].y = fmaf(r10, px, fmaf(r11, py, fmaf(r12, pz, ty)));
        dst_pos[i].z = fmaf(r20, px, fmaf(r21, py, fmaf(r22, pz, tz)));
        float cx = src_rot[i].x, cy = src_rot[i].y, cz = src_rot[i].z, cw = src_rot[i].w;
        dst_rot[i].x = fmaf(-qz, cy, fmaf(qy, cz, fmaf(qx, cw, qw * cx)));
        dst_rot[i].y = fmaf(-qx, cz, fmaf(qz, cx, fmaf(qy, cw, qw * cy)));
        dst_rot[i].z = fmaf(-qy, cx, fmaf(qx, cy, fmaf(qz, cw, qw * cz)));
        dst_rot[i].w = fmaf(-qz, cz, fmaf(-qy, cy, fmaf(-qx, cx, qw * cw)));
        dst_scale[i] = src_scale[i] * pscale;
        dst_tint[i] = src_tint[i];
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 64;
    Vec3 *src_pos = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    Quat *src_rot = (Quat *)aligned_alloc(64, count * sizeof(Quat));
    float *src_scale = (float *)aligned_alloc(64, count * sizeof(float));
    Vec3 *src_tint = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    Vec3 *dst_pos = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    Quat *dst_rot = (Quat *)aligned_alloc(64, count * sizeof(Quat));
    float *dst_scale = (float *)aligned_alloc(64, count * sizeof(float));
    Vec3 *dst_tint = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    if (!src_pos || !src_rot || !src_scale || !src_tint || !dst_pos || !dst_rot || !dst_scale || !dst_tint) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        src_pos[i] = (Vec3){
            (float)((int64_t)(i & 255) - 128) * 0.125f,
            (float)((int64_t)((i * 3 + 7) & 255) - 128) * 0.125f,
            (float)((int64_t)((i * 5 + 19) & 255) - 128) * 0.125f
        };
        Quat raw = {
            (float)((int64_t)((i * 7 + 11) & 63) - 32) * 0.03125f,
            (float)((int64_t)((i * 11 + 5) & 63) - 32) * 0.03125f,
            (float)((int64_t)((i * 13 + 17) & 63) - 32) * 0.03125f,
            1.0f
        };
        src_rot[i] = quat_normalized(raw);
        src_scale[i] = (float)((i & 15) + 1) * 0.25f;
        src_tint[i] = (Vec3){
            (float)((i & 15) + 1) * 0.0625f,
            (float)(((i + 5) & 15) + 1) * 0.0625f,
            (float)(((i + 11) & 15) + 1) * 0.0625f
        };
    }
    tile_fill(src_pos, sizeof(Vec3), tile, count);
    tile_fill(src_rot, sizeof(Quat), tile, count);
    tile_fill(src_scale, sizeof(float), tile, count);
    tile_fill(src_tint, sizeof(Vec3), tile, count);

    uint64_t checksum = 0;
    for (size_t pass = 0; pass < passes; pass++) {
        float f = (float)pass;
        Vec3 ppos = {1.5f + f * 0.0625f, -2.25f - f * 0.03125f, 0.75f + f * 0.0625f};
        Quat raw_q = {0.125f + (float)(pass & 7) * 0.0625f, -0.25f, 0.375f, 0.875f};
        Quat prot = quat_normalized(raw_q);
        float pscale = 1.0f + (float)(pass & 7) * 0.125f;
        compose_instances(src_pos, src_rot, src_scale, src_tint, dst_pos, dst_rot, dst_scale, dst_tint, count, ppos, prot, pscale);
        size_t idx = (pass * 997) % count;
        Vec3 p = dst_pos[idx];
        Quat r = dst_rot[idx];
        float s = dst_scale[idx];
        Vec3 c = dst_tint[idx];
        float acc = p.x + p.y + p.z + r.x + r.y + r.z + r.w + s + c.x + c.y + c.z;
        checksum += (uint64_t)((int64_t)(acc * 64.0f) + 65536);
    }
    for (size_t i = 0; i < count; i += 61) {
        Vec3 p = dst_pos[i];
        Quat r = dst_rot[i];
        float s = dst_scale[i];
        Vec3 c = dst_tint[i];
        int64_t q = (int64_t)(p.x * 64.0f) + (int64_t)(p.y * 64.0f) + (int64_t)(p.z * 64.0f)
                  + (int64_t)(r.x * 64.0f) + (int64_t)(r.y * 64.0f) + (int64_t)(r.z * 64.0f) + (int64_t)(r.w * 64.0f)
                  + (int64_t)(s * 64.0f)
                  + (int64_t)(c.x * 64.0f) + (int64_t)(c.y * 64.0f) + (int64_t)(c.z * 64.0f)
                  + 65536;
        checksum += (uint64_t)q * (uint64_t)((i & 7) + 1);
    }
    printf("bench-result graphics3d-c/compose checksum=%llu\n", (unsigned long long)checksum);
    free(src_pos);
    free(src_rot);
    free(src_scale);
    free(src_tint);
    free(dst_pos);
    free(dst_rot);
    free(dst_scale);
    free(dst_tint);
    return 0;
}
