/*
; benchmark.meta description: Computes sin and cos of 1M F32 values for 64 passes calling sinf and cosf per element.
; benchmark.meta timing: recommended
; benchmark.meta profiles: timing
*/

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
static void sin_cos_scalar(const float * restrict inputs, float * restrict sin_out, float * restrict cos_out, size_t count) {
    for (size_t i = 0; i < count; i++) {
        float value = inputs[i];
        sin_out[i] = sinf(value);
        cos_out[i] = cosf(value);
    }
}

int main(void) {
    const size_t count = 1000000;
    const size_t tile = 4096;
    const size_t passes = 64;
    float *inputs = (float *)aligned_alloc(64, count * sizeof(float));
    float *sin_out = (float *)aligned_alloc(64, count * sizeof(float));
    float *cos_out = (float *)aligned_alloc(64, count * sizeof(float));
    if (!inputs || !sin_out || !cos_out) {
        return 1;
    }
    for (size_t i = 0; i < tile; i++) {
        inputs[i] = (float)((int64_t)(i & 4095) - 2048) * 0.003125f;
    }
    tile_fill(inputs, sizeof(float), tile, count);
    double sample = 0.0;
    for (size_t pass = 0; pass < passes; pass++) {
        size_t slot = (pass * 997) % count;
        inputs[slot] += 0.003125f;
        sin_cos_scalar(inputs, sin_out, cos_out, count);
        sample += (double)sin_out[slot] + (double)cos_out[slot];
    }
    double total = sample;
    for (size_t i = 0; i < count; i += 61) {
        total += (double)sin_out[i] + (double)cos_out[i];
    }
    uint64_t checksum = (uint64_t)floor(fabs(total) * 10.0 + 0.5);
    printf("bench-result math-c/sin-cos-scalar checksum=%llu\n", (unsigned long long)checksum);
    free(inputs);
    free(sin_out);
    free(cos_out);
    return 0;
}
