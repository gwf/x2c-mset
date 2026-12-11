#include "gpu-present.h"
#include "host.h"
#include "cui-present.h"
#include "../gpu-projector.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct Capture {
    MsetGpuDisplay *display;
    void *window;
    bool post;
    char fragment[320];
} Capture;

struct MsetGpuDisplay {
    MsetGpuProjector *projector;
    Capture *capture;
    const cui_color *pixels, *palette;
    const uint16_t *keys;
    int width, height, rows;
    uint64_t key_revision;
    unsigned palette_revision, presented_palette;
    bool dirty, indexed, shown, reset, capture_zoom, projected, keep_projection;
    const MsetGpuLayer *layers;
    unsigned layer_count;
    MsetGpuPlacement position;
    double now;
    int (*opacity)(double);
};

static bool draw(void *user, GpuContext *gpu, GpuCui *cui, GpuFrame frame) {
    (void)cui;
    (void)frame;
    MsetGpuDisplay *display = user;
    if (!display->projector)
        display->projector = mset_gpu_create(gpu_device(gpu), gpu_format(gpu));
    MsetGpuProjector *p = display->projector;
    if (!p || !display->pixels) return false;

    WGPUCommandEncoder encoder = gpu_encoder(gpu);
    if (display->reset) {
        mset_gpu_invalidate_sources(p);
        display->reset = false;
        display->projected = false;
    }
    if (display->layer_count) {
        display->projected = mset_gpu_project(p, encoder, display->width, display->height,
            display->layers, display->layer_count, display->position, NULL,
            display->now, true, display->capture_zoom, display->opacity);
        if (display->projected) {
            display->shown = true;
            display->indexed = false;
            mset_gpu_show(p, encoder, gpu_drawable(gpu));
            display->layer_count = 0;
            return true;
        }
    }
    if (display->projected && display->keep_projection &&
        mset_gpu_tick(p, encoder, display->now)) {
        mset_gpu_show(p, encoder, gpu_drawable(gpu));
        return true;
    }
    if (display->projected) {
        display->projected = false;
        display->dirty = true;
    }
    if (display->keys) {
        if (display->dirty || !display->indexed ||
            display->presented_palette != display->palette_revision) {
            display->shown = mset_gpu_palette(p, encoder, display->width, display->height,
                display->key_revision, display->keys, display->palette, display->rows);
            display->indexed = display->shown;
            display->presented_palette = display->palette_revision;
        }
    }
    if (!display->keys || !display->indexed) {
        if (display->dirty || display->indexed || !display->shown)
            display->shown = mset_gpu_pixels(p, display->width, display->height, display->pixels);
        display->indexed = false;
    }
    display->dirty = false;
    if (display->shown) mset_gpu_show(p, encoder, gpu_drawable(gpu));
    return display->shown;
}

static void release_display(void *user) {
    MsetGpuDisplay *display = user;
    if (display->capture) display->capture->display = NULL;
    if (display->projector) mset_gpu_destroy(display->projector);
    free(display);
}

MsetGpuDisplay *mset_present_open(cui_app *app) {
    MsetGpuDisplay *display = calloc(1, sizeof *display);
    if (!display) return NULL;
    if (!gpu_cui_install(app, NULL, draw, release_display, display)) {
        free(display);
        return NULL;
    }
    return display;
}

void mset_present_image(MsetGpuDisplay *display, int width, int height, const cui_color *pixels,
                        bool changed, uint64_t key_revision, const uint16_t *keys,
                        const cui_color *palette, int rows, unsigned palette_revision) {
    display->layer_count = 0;
    display->keep_projection = false;
    display->dirty |= changed || width != display->width || height != display->height ||
                      key_revision != display->key_revision;
    display->width = width;
    display->height = height;
    display->pixels = pixels;
    display->key_revision = key_revision;
    display->keys = keys;
    display->palette = palette;
    display->rows = rows;
    display->palette_revision = palette_revision;
}

void mset_present_zoom(MsetGpuDisplay *display, const MsetGpuLayer *layers, unsigned count,
                       MsetGpuPlacement position, double now, bool capture,
                       int (*opacity)(double)) {
    display->layers = layers;
    display->layer_count = count;
    display->position = position;
    display->now = now;
    display->capture_zoom = capture;
    display->opacity = opacity;
}

void mset_present_tick(MsetGpuDisplay *display, double now) {
    display->keep_projection = true;
    display->now = now;
}

void mset_present_reset(MsetGpuDisplay *display) { display->reset = true; }

static void exported(void *user, const void *data, uint32_t w, uint32_t h, uint32_t stride) {
    Capture *capture = user;
    if (capture->display) {
        capture->display->capture = NULL;
        if (data) {
            size_t pitch = (size_t)w * sizeof(cui_color);
            cui_color *pixels = malloc(pitch * h);
            if (pixels) {
                for (uint32_t y = 0; y < h; y++)
                    memcpy((unsigned char *)pixels + (size_t)y * pitch,
                           (const unsigned char *)data + (size_t)y * stride, pitch);
                if (capture->post) mset_post(capture->window, capture->fragment, pixels, w, h);
                else mset_save_image(pixels, w, h);
                free(pixels);
            }
        }
    }
    free(capture);
}

bool mset_present_export(MsetGpuDisplay *display, void *window, bool post, const char *fragment) {
    if (display->capture) return true;
    if (!display->shown) return false;
    Capture *capture = calloc(1, sizeof *capture);
    if (!capture) return false;
    capture->display = display;
    capture->window = window;
    capture->post = post;
    if (fragment) snprintf(capture->fragment, sizeof capture->fragment, "%s", fragment);
    if (!mset_gpu_snapshot(display->projector, WGPUCallbackMode_AllowProcessEvents, exported, capture)) {
        free(capture);
        return false;
    }
    display->capture = capture;
    return true;
}

bool mset_present_pending(const MsetGpuDisplay *display) { return display->capture != NULL; }
