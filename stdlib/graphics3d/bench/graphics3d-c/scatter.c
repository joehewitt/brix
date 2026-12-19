/*
; benchmark.meta description: Scatters 500K instances onto a 161x161 rolling terrain for 16 passes using simd.h.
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
    float x;
    float y;
    float z;
    float w;
} Quat;

typedef struct {
    size_t columns;
    size_t rows;
    float cell_size;
    float inv_cell_size;
    float origin_x;
    float origin_y;
    float *heights;
} Terrain;

static inline uint32_t mix_u32(uint32_t x) {
    uint32_t h0 = (x ^ (x >> 16)) * 0x7feb352du;
    uint32_t h1 = (h0 ^ (h0 >> 15)) * 0x846ca68bu;
    return h1 ^ (h1 >> 16);
}

static inline simd_uint4 mix_u32_4(simd_uint4 x) {
    simd_uint4 h0 = (x ^ (x >> 16)) * 0x7feb352du;
    simd_uint4 h1 = (h0 ^ (h0 >> 15)) * 0x846ca68bu;
    return h1 ^ (h1 >> 16);
}

static inline uint32_t seed_fold(uint64_t seed) {
    uint32_t lo = (uint32_t)(seed & 0xffffffffu);
    uint32_t hi = (uint32_t)(seed >> 32);
    return mix_u32(lo ^ mix_u32(hi + 0x9e3779b9u));
}

static inline float hash2_f32(uint32_t ix, uint32_t iy, uint32_t seed32) {
    uint32_t h = mix_u32(ix * 374761393u + iy * 668265263u + seed32);
    return (float)(h & 0x00ffffffu) * 0.000000059604644775390625f;
}

static inline float value_noise_2d(float x, float y, uint32_t seed32) {
    float flx = floorf(x);
    float fly = floorf(y);
    uint32_t ix0 = (uint32_t)(int32_t)flx;
    uint32_t iy0 = (uint32_t)(int32_t)fly;
    uint32_t ix1 = ix0 + 1u;
    uint32_t iy1 = iy0 + 1u;
    float fx = x - flx;
    float fy = y - fly;
    float ux = fx * fx * fx * fmaf(fx, fmaf(fx, 6.0f, -15.0f), 10.0f);
    float uy = fy * fy * fy * fmaf(fy, fmaf(fy, 6.0f, -15.0f), 10.0f);
    float c00 = hash2_f32(ix0, iy0, seed32);
    float c10 = hash2_f32(ix1, iy0, seed32);
    float c01 = hash2_f32(ix0, iy1, seed32);
    float c11 = hash2_f32(ix1, iy1, seed32);
    float x0 = fmaf(c10 - c00, ux, c00);
    float x1 = fmaf(c11 - c01, ux, c01);
    return fmaf(x1 - x0, uy, x0);
}

static Terrain build_noise_terrain(
    size_t cols,
    size_t rws,
    float cell_size,
    float amplitude,
    float frequency,
    size_t octaves,
    uint64_t seed
) {
    float ox = (float)(cols - 1) * cell_size * -0.5f;
    float oy = (float)(rws - 1) * cell_size * -0.5f;
    size_t height_bytes = ((cols * rws * sizeof(float)) + 63u) & ~(size_t)63u;
    float *heights = (float *)aligned_alloc(64, height_bytes);
    uint32_t seed32 = seed_fold(seed);
    float amp_total = 0.0f;
    float a = 1.0f;
    for (size_t oct = 0; oct < octaves; oct++) {
        amp_total += a;
        a *= 0.5f;
    }
    float scale_amp = (amplitude * 2.0f) / amp_total;
    for (size_t r = 0; r < rws; r++) {
        float wy = fmaf((float)r, cell_size, oy);
        for (size_t c = 0; c < cols; c++) {
            float wx = fmaf((float)c, cell_size, ox);
            float sum = 0.0f;
            float freq = frequency;
            float amp = 1.0f;
            for (size_t oct = 0; oct < octaves; oct++) {
                uint32_t oct_seed = seed32 + (uint32_t)oct * 0x9e3779b9u;
                float n = value_noise_2d(wx * freq, wy * freq, oct_seed);
                sum += (n - 0.5f) * amp;
                freq *= 2.0f;
                amp *= 0.5f;
            }
            heights[r * cols + c] = sum * scale_amp;
        }
    }
    return (Terrain){cols, rws, cell_size, 1.0f / cell_size, ox, oy, heights};
}

static inline simd_float4 fma4(simd_float4 a, simd_float4 b, simd_float4 c) {
    return (simd_float4){
        fmaf(a.x, b.x, c.x),
        fmaf(a.y, b.y, c.y),
        fmaf(a.z, b.z, c.z),
        fmaf(a.w, b.w, c.w)
    };
}

static inline void sincos_half_range_4(simd_float4 x, simd_float4 *out_s, simd_float4 *out_c) {
    simd_float4 k = simd_make_float4(
        rintf(x.x * 0.6366197466850281f),
        rintf(x.y * 0.6366197466850281f),
        rintf(x.z * 0.6366197466850281f),
        rintf(x.w * 0.6366197466850281f)
    );
    simd_int4 q = simd_int(k);
    simd_float4 nk = -k;
    simd_float4 r1 = fma4(nk, (simd_float4)1.5707963705062866f, x);
    simd_float4 r2s = fma4(nk, (simd_float4)-4.371138828673793e-08f, r1);
    simd_float4 r = fma4(nk, (simd_float4)-1.7151245100058819e-15f, r2s);
    simd_float4 r2 = r * r;
    simd_float4 r4 = r2 * r2;
    simd_float4 sp0 = fma4((simd_float4)0.008333329111337662f, r2, (simd_float4)-0.1666666716337204f);
    simd_float4 sp1 = fma4((simd_float4)2.7181215500604594e-06f, r2, (simd_float4)-0.00019839312881231308f);
    simd_float4 sp = fma4(sp1, r4, sp0);
    simd_float4 s = fma4(sp, r2 * r, r);
    simd_float4 cp = fma4(fma4((simd_float4)2.44331567955669e-05f, r2, (simd_float4)-0.0013887316454201937f), r2, (simd_float4)0.04166664555668831f);
    simd_float4 h = (simd_float4)-0.5f * r;
    simd_float4 w = fma4(h, r, (simd_float4)1.0f);
    simd_float4 werr = fma4(h, r, (simd_float4)1.0f - w);
    simd_float4 c = w + fma4(cp, r4, werr);
    simd_int4 odd = (q & 1) != 0;
    simd_int4 sneg = (q & 2) != 0;
    simd_int4 cneg = ((q + 1) & 2) != 0;
    simd_float4 sch = simd_select(s, c, odd);
    simd_float4 sval = simd_select(sch, -sch, sneg);
    simd_float4 cch = simd_select(c, s, odd);
    simd_float4 cval = simd_select(cch, -cch, cneg);
    *out_s = sval;
    *out_c = cval;
}

static inline void sincos_scalar(float x, float *out_s, float *out_c) {
    float k = rintf(x * 0.6366197466850281f);
    int32_t q = (int32_t)k;
    float nk = -k;
    float r1 = fmaf(nk, 1.5707963705062866f, x);
    float r2s = fmaf(nk, -4.371138828673793e-08f, r1);
    float r = fmaf(nk, -1.7151245100058819e-15f, r2s);
    float r2 = r * r;
    float r4 = r2 * r2;
    float sp0 = fmaf(0.008333329111337662f, r2, -0.1666666716337204f);
    float sp1 = fmaf(2.7181215500604594e-06f, r2, -0.00019839312881231308f);
    float sp = fmaf(sp1, r4, sp0);
    float s = fmaf(sp, r2 * r, r);
    float cp = fmaf(fmaf(2.44331567955669e-05f, r2, -0.0013887316454201937f), r2, 0.04166664555668831f);
    float h = -0.5f * r;
    float w = fmaf(h, r, 1.0f);
    float werr = fmaf(h, r, 1.0f - w);
    float c = w + fmaf(cp, r4, werr);
    float sch = (q & 1) ? c : s;
    float sval = (q & 2) ? -sch : sch;
    float cch = (q & 1) ? s : c;
    float cval = ((q + 1) & 2) ? -cch : cch;
    *out_s = sval;
    *out_c = cval;
}

__attribute__((noinline))
static size_t scatter_into(
    const Terrain *terrain,
    Vec3 * restrict dst_pos,
    Quat * restrict dst_rot,
    float * restrict dst_scale,
    Vec3 * restrict dst_tint,
    size_t count,
    uint64_t seed,
    float min_scale,
    float max_scale,
    float jitter,
    double max_slope_rad,
    Vec3 base_tint,
    float margin
) {
    if (count == 0) {
        return 0;
    }
    const size_t cols = terrain->columns;
    const size_t rws = terrain->rows;
    const float cs = terrain->cell_size;
    const float inv_cs = terrain->inv_cell_size;
    const float ox = terrain->origin_x;
    const float oy = terrain->origin_y;
    const float * restrict heights = terrain->heights;
    const float w = (float)(cols - 1) * cs;
    const float d = (float)(rws - 1) * cs;
    const float mx = fminf(fmaxf(margin, 0.0f), w * 0.499f);
    const float my = fminf(fmaxf(margin, 0.0f), d * 0.499f);
    const float area_x0 = ox + mx;
    const float area_y0 = oy + my;
    const float area_w = fmaxf(w - mx * 2.0f, 0.0f);
    const float area_d = fmaxf(d - my * 2.0f, 0.0f);
    const double aspect = area_d > 1e-6f ? (double)area_w / (double)area_d : 1.0;
    size_t raw_rows = (size_t)llround(sqrt((double)count / aspect));
    size_t grid_rows = raw_rows < 1 ? 1 : (raw_rows > count ? count : raw_rows);
    size_t base_cols = count / grid_rows;
    size_t rem = count % grid_rows;
    const float step_y = area_d / (float)grid_rows;
    const float jit = fminf(fmaxf(jitter, 0.0f), 1.0f);
    const float jitter_y = jit * step_y;
    const float pad_y = (0.5f - 0.5f * jit) * step_y;
    const float min_sc = fmaxf(min_scale, 1e-4f);
    const float max_sc = fmaxf(max_scale, min_sc);
    const float scale_span = max_sc - min_sc;
    const uint32_t seed32 = seed_fold(seed);
    const float inv_65536 = 0.0000152587890625f;
    const float half_yaw_step = 0.000047936899621426287f;
    const float half_pi = 1.5707963267948966f;
    const float t_slope = (float)tan(max_slope_rad);
    const float max_slope_tan_sq = t_slope * t_slope;
    const float max_col_f = (float)(cols - 1);
    const float max_row_f = (float)(rws - 1);
    const float max_cell_col_f = (float)(cols - 2);
    const float max_cell_row_f = (float)(rws - 2);
    const int32_t cols_i = (int32_t)cols;

    size_t kept = 0;
    size_t out_offset = 0;
    const simd_uint4 lane_inc = {0u, 1u, 2u, 3u};
    const simd_float4 flane_inc = {0.0f, 1.0f, 2.0f, 3.0f};

    for (size_t row = 0; row < grid_rows; row++) {
        size_t row_cols = row < rem ? base_cols + 1 : base_cols;
        float step_x = area_w / (float)row_cols;
        float jitter_x = jit * step_x;
        float row_base_x = area_x0 + (0.5f - 0.5f * jit) * step_x;
        float row_base_y = fmaf((float)row, step_y, area_y0 + pad_y);
        uint32_t row_seed = (uint32_t)row * 668265263u + seed32;

        size_t col = 0;
        for (; col + 4 <= row_cols; col += 4) {
            simd_uint4 vcol = (simd_uint4)(uint32_t)col + lane_inc;
            simd_uint4 key = vcol * 374761393u + (simd_uint4)row_seed;
            simd_uint4 h0 = mix_u32_4(key);
            simd_uint4 h1 = mix_u32_4(key ^ 0x9e3779b9u);
            simd_float4 ux = simd_float(h0 & 0xffffu) * inv_65536;
            simd_float4 uy = simd_float(h0 >> 16) * inv_65536;
            simd_float4 col_f = (simd_float4)(float)col + flane_inc;
            simd_float4 px = fma4(col_f, (simd_float4)step_x, fma4(ux, (simd_float4)jitter_x, (simd_float4)row_base_x));
            simd_float4 py = fma4(uy, (simd_float4)jitter_y, (simd_float4)row_base_y);

            simd_float4 gx = (px - ox) * inv_cs;
            simd_float4 gy = (py - oy) * inv_cs;
            simd_float4 cx = simd_min(simd_max(gx, (simd_float4)0.0f), (simd_float4)max_col_f);
            simd_float4 cy = simd_min(simd_max(gy, (simd_float4)0.0f), (simd_float4)max_row_f);
            simd_float4 fx0 = simd_min(
                simd_make_float4(floorf(cx.x), floorf(cx.y), floorf(cx.z), floorf(cx.w)),
                (simd_float4)max_cell_col_f
            );
            simd_float4 fy0 = simd_min(
                simd_make_float4(floorf(cy.x), floorf(cy.y), floorf(cy.z), floorf(cy.w)),
                (simd_float4)max_cell_row_f
            );
            simd_float4 tx = cx - fx0;
            simd_float4 ty = cy - fy0;
            simd_int4 c0 = simd_int(fx0);
            simd_int4 r0 = simd_int(fy0);
            simd_int4 idx00 = r0 * cols_i + c0;
            simd_int4 idx01 = idx00 + cols_i;

            simd_float4 h00 = simd_make_float4(heights[idx00.x], heights[idx00.y], heights[idx00.z], heights[idx00.w]);
            simd_float4 h10 = simd_make_float4(heights[idx00.x + 1], heights[idx00.y + 1], heights[idx00.z + 1], heights[idx00.w + 1]);
            simd_float4 h01 = simd_make_float4(heights[idx01.x], heights[idx01.y], heights[idx01.z], heights[idx01.w]);
            simd_float4 h11 = simd_make_float4(heights[idx01.x + 1], heights[idx01.y + 1], heights[idx01.z + 1], heights[idx01.w + 1]);

            simd_float4 dx0 = h10 - h00;
            simd_float4 dx1 = h11 - h01;
            simd_float4 hz0 = fma4(dx0, tx, h00);
            simd_float4 hz1 = fma4(dx1, tx, h01);
            simd_float4 dh = hz1 - hz0;
            simd_float4 pz = fma4(dh, ty, hz0);
            simd_float4 dhx = fma4(dx1 - dx0, ty, dx0) * inv_cs;
            simd_float4 dhy = dh * inv_cs;
            simd_float4 slope_sq = fma4(dhx, dhx, dhy * dhy);

            simd_float4 half_yaw = simd_float(h1 & 0xffffu) * half_yaw_step - half_pi;
            simd_float4 sy, cy_r;
            sincos_half_range_4(half_yaw, &sy, &cy_r);

            simd_float4 us = simd_float(h1 >> 16) * inv_65536;
            simd_float4 sc = fma4(us, (simd_float4)scale_span, (simd_float4)min_sc);
            simd_int4 ok = slope_sq <= max_slope_tan_sq;
            simd_float4 final_sc = simd_select((simd_float4)0.0f, sc, ok);

            size_t base = out_offset + col;
            dst_pos[base + 0] = (Vec3){px.x, py.x, pz.x};
            dst_pos[base + 1] = (Vec3){px.y, py.y, pz.y};
            dst_pos[base + 2] = (Vec3){px.z, py.z, pz.z};
            dst_pos[base + 3] = (Vec3){px.w, py.w, pz.w};
            dst_rot[base + 0] = (Quat){0.0f, 0.0f, sy.x, cy_r.x};
            dst_rot[base + 1] = (Quat){0.0f, 0.0f, sy.y, cy_r.y};
            dst_rot[base + 2] = (Quat){0.0f, 0.0f, sy.z, cy_r.z};
            dst_rot[base + 3] = (Quat){0.0f, 0.0f, sy.w, cy_r.w};
            dst_scale[base + 0] = final_sc.x;
            dst_scale[base + 1] = final_sc.y;
            dst_scale[base + 2] = final_sc.z;
            dst_scale[base + 3] = final_sc.w;
            dst_tint[base + 0] = base_tint;
            dst_tint[base + 1] = base_tint;
            dst_tint[base + 2] = base_tint;
            dst_tint[base + 3] = base_tint;

            kept += (size_t)((ok.x != 0) + (ok.y != 0) + (ok.z != 0) + (ok.w != 0));
        }

        for (; col < row_cols; col++) {
            uint32_t key = (uint32_t)col * 374761393u + row_seed;
            uint32_t h0 = mix_u32(key);
            uint32_t h1 = mix_u32(key ^ 0x9e3779b9u);
            float ux = (float)(h0 & 0xffffu) * inv_65536;
            float uy = (float)(h0 >> 16) * inv_65536;
            float px = fmaf((float)col, step_x, fmaf(ux, jitter_x, row_base_x));
            float py = fmaf(uy, jitter_y, row_base_y);
            float gx = (px - ox) * inv_cs;
            float gy = (py - oy) * inv_cs;
            float cx = fminf(fmaxf(gx, 0.0f), max_col_f);
            float cy = fminf(fmaxf(gy, 0.0f), max_row_f);
            float fx0 = fminf(floorf(cx), max_cell_col_f);
            float fy0 = fminf(floorf(cy), max_cell_row_f);
            float tx = cx - fx0;
            float ty = cy - fy0;
            int32_t c0 = (int32_t)fx0;
            int32_t r0 = (int32_t)fy0;
            int32_t idx00 = r0 * cols_i + c0;
            int32_t idx01 = idx00 + cols_i;
            float h00 = heights[idx00];
            float h10 = heights[idx00 + 1];
            float h01 = heights[idx01];
            float h11 = heights[idx01 + 1];
            float dx0 = h10 - h00;
            float dx1 = h11 - h01;
            float hz0 = fmaf(dx0, tx, h00);
            float hz1 = fmaf(dx1, tx, h01);
            float dh = hz1 - hz0;
            float pz = fmaf(dh, ty, hz0);
            float dhx = fmaf(dx1 - dx0, ty, dx0) * inv_cs;
            float dhy = dh * inv_cs;
            float slope_sq = fmaf(dhx, dhx, dhy * dhy);
            float half_yaw = (float)(h1 & 0xffffu) * half_yaw_step - half_pi;
            float sy, cy_r;
            sincos_scalar(half_yaw, &sy, &cy_r);
            float us = (float)(h1 >> 16) * inv_65536;
            float sc = fmaf(us, scale_span, min_sc);
            int ok = slope_sq <= max_slope_tan_sq;
            size_t idx = out_offset + col;
            dst_pos[idx] = (Vec3){px, py, pz};
            dst_rot[idx] = (Quat){0.0f, 0.0f, sy, cy_r};
            dst_scale[idx] = ok ? sc : 0.0f;
            dst_tint[idx] = base_tint;
            kept += (size_t)ok;
        }
        out_offset += row_cols;
    }
    return kept;
}

int main(void) {
    const size_t count = 500000;
    const size_t passes = 16;
    Terrain terrain = build_noise_terrain(161, 161, 0.25f, 2.5f, 0.12f, 4, 7ULL);
    Vec3 *dst_pos = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    Quat *dst_rot = (Quat *)aligned_alloc(64, count * sizeof(Quat));
    float *dst_scale = (float *)aligned_alloc(64, count * sizeof(float));
    Vec3 *dst_tint = (Vec3 *)aligned_alloc(64, count * sizeof(Vec3));
    if (!terrain.heights || !dst_pos || !dst_rot || !dst_scale || !dst_tint) {
        return 1;
    }

    const Vec3 white = {1.0f, 1.0f, 1.0f};
    const double max_slope_rad = 35.0 * 0.017453292519943295;
    uint64_t checksum = 0;
    for (size_t pass = 0; pass < passes; pass++) {
        size_t kept = scatter_into(
            &terrain,
            dst_pos,
            dst_rot,
            dst_scale,
            dst_tint,
            count,
            (uint64_t)(pass + 1),
            0.7f,
            1.4f,
            0.8f,
            max_slope_rad,
            white,
            0.5f
        );
        checksum += (uint64_t)kept;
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

    printf("bench-result graphics3d-c/scatter checksum=%llu\n", (unsigned long long)checksum);
    free(terrain.heights);
    free(dst_pos);
    free(dst_rot);
    free(dst_scale);
    free(dst_tint);
    return 0;
}
