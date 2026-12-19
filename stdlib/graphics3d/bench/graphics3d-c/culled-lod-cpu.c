/*
; benchmark.meta description: Frustum culls and gathers 3 LOD visible row lists for 1M instances across 128 orbiting cameras in C.
; benchmark.meta timing: recommended
; benchmark.meta profiles: timing
*/

#include <math.h>
#include <simd/simd.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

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

typedef struct {
    size_t lod0;
    size_t lod1;
    size_t lod2;
} VisibleCounts;

static Plane normalize_plane(float nx, float ny, float nz, float d) {
    float len = sqrtf(fmaf(nx, nx, fmaf(ny, ny, nz * nz)));
    if (len <= 0.0f) {
        return (Plane){nx, ny, nz, d};
    }
    float inv = 1.0f / len;
    return (Plane){nx * inv, ny * inv, nz * inv, d * inv};
}

static simd_float4x4 perspective_matrix(float fov_y, float aspect, float near_z, float far_z) {
    float ys = 1.0f / tanf(fov_y * 0.5f);
    float xs = ys / aspect;
    float zs = far_z / (near_z - far_z);
    simd_float4x4 m;
    m.columns[0] = simd_make_float4(xs, 0.0f, 0.0f, 0.0f);
    m.columns[1] = simd_make_float4(0.0f, ys, 0.0f, 0.0f);
    m.columns[2] = simd_make_float4(0.0f, 0.0f, zs, -1.0f);
    m.columns[3] = simd_make_float4(0.0f, 0.0f, zs * near_z, 0.0f);
    return m;
}

static simd_float4x4 look_at_matrix(simd_float3 eye, simd_float3 target) {
    simd_float3 up = simd_make_float3(0.0f, 0.0f, 1.0f);
    simd_float3 forward = simd_normalize(target - eye);
    simd_float3 right = simd_normalize(simd_cross(forward, up));
    simd_float3 cam_up = simd_cross(right, forward);
    simd_float3 back = -forward;
    simd_float4x4 m;
    m.columns[0] = simd_make_float4(right.x, cam_up.x, back.x, 0.0f);
    m.columns[1] = simd_make_float4(right.y, cam_up.y, back.y, 0.0f);
    m.columns[2] = simd_make_float4(right.z, cam_up.z, back.z, 0.0f);
    m.columns[3] = simd_make_float4(-simd_dot(right, eye), -simd_dot(cam_up, eye), -simd_dot(back, eye), 1.0f);
    return m;
}

static void extract_frustum(simd_float4x4 vp, Plane planes[6]) {
    simd_float4 c0 = vp.columns[0];
    simd_float4 c1 = vp.columns[1];
    simd_float4 c2 = vp.columns[2];
    simd_float4 c3 = vp.columns[3];
    planes[0] = normalize_plane(c0.w + c0.x, c1.w + c1.x, c2.w + c2.x, c3.w + c3.x);
    planes[1] = normalize_plane(c0.w - c0.x, c1.w - c1.x, c2.w - c2.x, c3.w - c3.x);
    planes[2] = normalize_plane(c0.w + c0.y, c1.w + c1.y, c2.w + c2.y, c3.w + c3.y);
    planes[3] = normalize_plane(c0.w - c0.y, c1.w - c1.y, c2.w - c2.y, c3.w - c3.y);
    planes[4] = normalize_plane(c0.z, c1.z, c2.z, c3.z);
    planes[5] = normalize_plane(c0.w - c0.z, c1.w - c1.z, c2.w - c2.z, c3.w - c3.z);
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
    float t0_sq = lod0_threshold * lod0_threshold;
    float t1_sq = lod1_threshold * lod1_threshold;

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

__attribute__((noinline))
static VisibleCounts gather_instances(
    const uint8_t * restrict levels,
    uint32_t * restrict lod0,
    uint32_t * restrict lod1,
    uint32_t * restrict lod2,
    size_t count
) {
    size_t c0 = 0;
    size_t c1 = 0;
    size_t c2 = 0;
    for (size_t i = 0; i < count; i++) {
        uint8_t lv = levels[i];
        if (lv <= 2) {
            if (lv == 0) {
                lod0[c0++] = (uint32_t)i;
            } else if (lv == 1) {
                lod1[c1++] = (uint32_t)i;
            } else {
                lod2[c2++] = (uint32_t)i;
            }
        }
    }
    return (VisibleCounts){c0, c1, c2};
}

int main(void) {
    const size_t cols = 1000;
    const size_t count = cols * cols;
    const size_t frames = 128;
    const size_t pos_bytes = ((count * sizeof(Vec3) + 63) / 64) * 64;
    const size_t scl_bytes = ((count * sizeof(float) + 63) / 64) * 64;
    const size_t lvl_bytes = ((count * sizeof(uint8_t) + 63) / 64) * 64;
    const size_t vis_bytes = ((count * sizeof(uint32_t) + 16383) / 16384) * 16384;
    Vec3 *positions = (Vec3 *)aligned_alloc(64, pos_bytes);
    float *scales = (float *)aligned_alloc(64, scl_bytes);
    uint8_t *levels = (uint8_t *)aligned_alloc(64, lvl_bytes);
    uint32_t *lod0 = (uint32_t *)aligned_alloc(16384, vis_bytes);
    uint32_t *lod1 = (uint32_t *)aligned_alloc(16384, vis_bytes);
    uint32_t *lod2 = (uint32_t *)aligned_alloc(16384, vis_bytes);
    if (!positions || !scales || !levels || !lod0 || !lod1 || !lod2) {
        return 1;
    }

    const float spacing = 0.65f;
    const float half = (float)(cols - 1) * spacing * 0.5f;
    for (size_t gy = 0; gy < cols; gy++) {
        float py = (float)gy * spacing - half;
        size_t row = gy * cols;
        size_t gy3 = gy * 3;
        for (size_t gx = 0; gx < cols; gx++) {
            size_t idx = row + gx;
            float px = (float)gx * spacing - half;
            float pz = (float)((gx + gy3) & 7) * 0.12f;
            positions[idx] = (Vec3){px, py, pz};
            scales[idx] = 0.75f + (float)(idx & 7) * 0.0625f;
        }
    }

    const float fov_y = 55.0f * (float)M_PI / 180.0f;
    const float proj_scale = 1.0f / tanf(fov_y * 0.5f);
    const simd_float4x4 proj = perspective_matrix(fov_y, 1.0f, 0.5f, 260.0f);
    const float bounding_radius = sqrtf(0.32f * 0.32f * 3.0f) * 1.001f;
    const double elev = 12.0 * M_PI / 180.0;
    const double cos_e = cos(elev);
    const double sin_e = sin(elev);

    uint64_t checksum = 0;
    for (size_t f = 0; f < frames; f++) {
        double az = 0.4363323129985824 + (double)f * 0.05;
        simd_float3 eye = simd_make_float3(
            (float)(22.0 * sin(az) * cos_e),
            (float)(-22.0 * cos(az) * cos_e),
            (float)(22.0 * sin_e)
        );
        simd_float4x4 vp = simd_mul(proj, look_at_matrix(eye, simd_make_float3(0.0f, 0.0f, 0.0f)));
        Plane planes[6];
        extract_frustum(vp, planes);
        Vec3 cam = {eye.x, eye.y, eye.z};
        classify_instances(positions, scales, levels, count, planes, bounding_radius, cam, proj_scale, 0.12f, 0.04f);
        VisibleCounts vc = gather_instances(levels, lod0, lod1, lod2, count);
        checksum += (uint64_t)vc.lod0 + (uint64_t)vc.lod1 * 3ULL + (uint64_t)vc.lod2 * 7ULL;
        if (vc.lod0 > 0) checksum += lod0[f % vc.lod0];
        if (vc.lod1 > 0) checksum += lod1[f % vc.lod1];
        if (vc.lod2 > 0) checksum += lod2[f % vc.lod2];
    }

    printf("bench-result graphics3d-c/culled-lod-cpu checksum=%llu\n", (unsigned long long)checksum);
    free(positions);
    free(scales);
    free(levels);
    free(lod0);
    free(lod1);
    free(lod2);
    return 0;
}
