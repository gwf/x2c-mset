#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { MSET_GPU_PHASE_FLOATS = 257 * 8 };

typedef struct MsetGpuLayer {
    const void *rgba;
    const float *coefficients;
    uint64_t identity;
    uint32_t width, height, level;
    uint32_t left, top, right, bottom;
    float x, y, scale;
    uint32_t phases;
    bool sparse;
} MsetGpuLayer;

typedef struct MsetGpuMotion {
    float x, y, scale, opacity;
} MsetGpuMotion;

typedef struct MsetGpuPlacement {
    float x, y, scale;
    bool exact;
} MsetGpuPlacement;
