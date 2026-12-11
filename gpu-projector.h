#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "gpu-projector-layout.h"
#include <webgpu/webgpu.h>

typedef struct MsetGpuProjector MsetGpuProjector;

/* The target format is the host's drawable format. The projector borrows
 * the device and owns the retained fractal textures. */
MsetGpuProjector *mset_gpu_create(WGPUDevice device, WGPUTextureFormat target);
void mset_gpu_destroy(MsetGpuProjector *projector);

/* A revision identifies a settled key plane. Brightness and saturation
 * changes reuse the key texture and upload only the RGBA palette table. */
bool mset_gpu_palette(MsetGpuProjector *projector, WGPUCommandEncoder encoder,
                      int width, int height, uint64_t revision, const uint16_t *keys,
                      const void *palette, int rows);

/* Upload an existing software frame. It also supplies the first motion fade
 * when the next frame uses retained GPU samples. */
bool mset_gpu_pixels(MsetGpuProjector *projector, int width, int height, const void *rgba);

/* Start a projected camera change using the shared motion opacity function.
 * Supply previous CPU RGBA only when crossing from software presentation. */
bool mset_gpu_project(MsetGpuProjector *projector, WGPUCommandEncoder encoder,
                       uint32_t width, uint32_t height, const MsetGpuLayer *layers,
                       uint32_t count, MsetGpuPlacement placement, const void *previous_cpu_rgba,
                       double now, bool fade, bool capture, int (*opacity)(double));
bool mset_gpu_needs_tick(MsetGpuProjector *projector, double now);
bool mset_gpu_tick(MsetGpuProjector *projector, WGPUCommandEncoder encoder, double now);
void mset_gpu_reset_projection(MsetGpuProjector *projector);
void mset_gpu_invalidate_sources(MsetGpuProjector *projector);

/* Display the last recorded fractal. The host composites its UI after this
 * pass. Export can instead copy from the borrowed RGBA8 texture. */
void mset_gpu_show(MsetGpuProjector *projector, WGPUCommandEncoder encoder,
                   WGPUTextureView target);

/* A snapshot callback borrows the mapped bytes for its duration. NULL pixels
 * signals a failed copy. This operation is for explicit image export. */
typedef void (*MsetGpuRead)(void *context, const void *pixels, uint32_t width,
                            uint32_t height, uint32_t stride);
bool mset_gpu_snapshot(MsetGpuProjector *projector, WGPUCallbackMode mode,
                        MsetGpuRead read, void *context);

void *_mset_copy_snapshot(const unsigned char *pixels, uint32_t w, uint32_t h, uint32_t stride);
