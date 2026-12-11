#include "gpu-projector.h"
#include "gpu-raw.h"
#include <stdlib.h>
#include <string.h>

extern const uint16_t *view_color_keys(void);
extern const void *view_color_table(void);
extern int view_table_rows(void);
extern unsigned view_publication(void);
extern const void *view_pixels(void);
extern const MsetGpuLayer *view_gpu_layers(unsigned *count, MsetGpuPlacement *position);
extern void view_gpu_invalidate_layers(void);
extern int view_motion_opacity(double elapsed);

typedef enum DrawKind { DRAW_NONE, DRAW_PALETTE, DRAW_ZOOM, DRAW_FADE } DrawKind;

static GpuContext *gpu;
static MsetGpuProjector *projector;
static uint64_t key_revision;
static DrawKind kind;
static double now;
static bool drawn, unavailable, fading, new_pass, shown_gpu;

static void setup(GpuContext *app) {
    projector = mset_gpu_create(gpu_device(app), gpu_format(app));
    if (!projector) unavailable = true;
}

static bool palette(GpuFrame frame, WGPUCommandEncoder encoder) {
    const uint16_t *keys = view_color_keys();
    if (!keys || !mset_gpu_palette(projector, encoder, frame.width_px, frame.height_px,
                                  key_revision, keys, view_color_table(), view_table_rows()))
        return false;
    return true;
}

static bool zoom(GpuFrame frame, WGPUCommandEncoder encoder) {
    MsetGpuPlacement next;
    unsigned count;
    const MsetGpuLayer *layers = view_gpu_layers(&count, &next);
    if (!count) return false;
    const void *prior = shown_gpu ? NULL : view_pixels();
    return mset_gpu_project(projector, encoder, frame.width_px, frame.height_px, layers, count,
                            next, prior, now, fading, new_pass, view_motion_opacity);
}

static void draw(GpuContext *app, GpuFrame frame) {
    if (kind == DRAW_NONE || !projector) return;
    WGPUCommandEncoder encoder = gpu_encoder(app);
    switch (kind) {
        case DRAW_PALETTE: if (!palette(frame, encoder)) return; break;
        case DRAW_ZOOM: if (!zoom(frame, encoder)) return; break;
        case DRAW_FADE: if (!mset_gpu_tick(projector, encoder, now)) return; break;
        case DRAW_NONE: return;
    }
    mset_gpu_show(projector, encoder, gpu_drawable(app));
    drawn = true;
    shown_gpu = true;
}

static void stop(void) {
    if (projector) mset_gpu_destroy(projector);
    projector = NULL;
    if (gpu) gpu_destroy(gpu);
    gpu = NULL;
    unavailable = true;
}

int mset_web_gpu_tick(int width, int height, double now) {
    if (unavailable) return -1;
    if (!gpu) gpu = gpu_attach_canvas("#gpu-projection", setup, draw);
    if (!gpu || !gpu_frame(gpu, width, height, now) || unavailable) {
        stop();
        return -1;
    }
    return projector != NULL;
}

int mset_web_gpu_palette(int width, int height, unsigned revision, double now) {
    if (!projector) return 0;
    key_revision = ((uint64_t)revision << 32) | view_publication();
    drawn = false;
    kind = DRAW_PALETTE;
    int ready = mset_web_gpu_tick(width, height, now);
    kind = DRAW_NONE;
    return ready > 0 && drawn;
}

int mset_web_gpu_zoom(int width, int height, double time, int fade_enabled, int capture) {
    if (!projector) return 0;
    drawn = false;
    fading = fade_enabled;
    new_pass = capture;
    now = time;
    kind = DRAW_ZOOM;
    int ready = mset_web_gpu_tick(width, height, time);
    kind = DRAW_NONE;
    return ready > 0 && drawn;
}

int mset_web_gpu_fade(int width, int height, double time) {
    if (!projector || !shown_gpu) return 0;
    if (!mset_gpu_needs_tick(projector, time)) return 1;
    drawn = false;
    now = time;
    kind = DRAW_FADE;
    int ready = mset_web_gpu_tick(width, height, time);
    kind = DRAW_NONE;
    return ready > 0 && drawn;
}

void mset_web_gpu_reset(int invalidate_samples) {
    shown_gpu = false;
    if (projector) {
        mset_gpu_reset_projection(projector);
        if (invalidate_samples) mset_gpu_invalidate_sources(projector);
    }
    if (invalidate_samples) view_gpu_invalidate_layers();
}

static unsigned char *snapshot_pixels;
static int snapshot_status;

static void snapshot_ready(void *context, const void *pixels, uint32_t width,
                           uint32_t height, uint32_t stride) {
    (void)context;
    snapshot_status = -1;
    if (!pixels) return;
    size_t row = (size_t)width * 4;
    snapshot_pixels = malloc(row * height);
    if (!snapshot_pixels) return;
    const unsigned char *src = pixels;
    for (uint32_t y = 0; y < height; y++)
        memcpy(snapshot_pixels + y * row, src + y * stride, row);
    snapshot_status = 1;
}

int mset_web_gpu_snapshot(void) {
    snapshot_status = 0;
    return projector && mset_gpu_snapshot(projector, WGPUCallbackMode_AllowSpontaneous,
                                          snapshot_ready, NULL);
}

int mset_web_gpu_snapshot_status(void) { return snapshot_status; }
const void *mset_web_gpu_snapshot_pixels(void) { return snapshot_pixels; }
void mset_web_gpu_snapshot_end(void) {
    free(snapshot_pixels);
    snapshot_pixels = NULL;
}
