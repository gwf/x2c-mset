#include "gpu-projector.h"
#include "gpu-raw.h"
#include <stdlib.h>
#include <string.h>

extern const uint16_t *view_color_keys(void);
extern const void *view_color_table(void);
extern int view_table_rows(void);
extern unsigned view_publication(void);
static GpuContext *gpu;
static MsetGpuProjector *projector;
static uint64_t key_revision;
static bool render_palette, drawn, unavailable;

static void setup(GpuContext *app) {
    projector = mset_gpu_create(gpu_device(app), gpu_format(app));
    if (!projector) unavailable = true;
}

static void draw(GpuContext *app, GpuFrame frame) {
    if (!render_palette || !projector) return;
    const uint16_t *keys = view_color_keys();
    if (!keys) return;
    WGPUCommandEncoder encoder = gpu_encoder(app);
    drawn = mset_gpu_palette(projector, encoder, frame.width_px, frame.height_px,
                             key_revision, keys, view_color_table(), view_table_rows());
    if (drawn) mset_gpu_show(projector, encoder, gpu_drawable(app));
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
    render_palette = true;
    int ready = mset_web_gpu_tick(width, height, now);
    render_palette = false;
    return ready > 0 && drawn;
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
