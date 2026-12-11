/* gpu-display.x -- present the native raster through the GPU package

   The CUI host invokes the draw callback after the viewport has staged its
   pixels, palette, and optional projection for the frame.
*/
#include "gpu-display-api.x"
#include "host.h"
#include "cui-present.h"
#include "../gpu-projector.h"
#include <stdio.h>
#include <stdlib.h>

typedef struct Capture {
  GpuDisplay display;
  void *window;
  bool post;
  char fragment[320];
} Capture;

struct GpuDisplay {
  MsetGpuProjector *projector;
  Capture *capture;
  RasterFrame image;
  ZoomFrame zoom;
  unsigned presented_palette;
  bool dirty, indexed, shown, reset, projected;
};

static bool _draw(void *user, GpuContext *gpu, GpuCui *cui, GpuFrame frame) {
  (void)cui;
  (void)frame;
  GpuDisplay d = user;
  if (!d.projector) d.projector = mset_gpu_create(gpu_device(gpu), gpu_format(gpu));
  if (!d.projector || !d.image.pixels) return false;

  WGPUCommandEncoder encoder = gpu_encoder(gpu);
  if (d.reset) {
    mset_gpu_invalidate_sources(d.projector);
    d.reset = d.projected = false;
  }
  if (_draw_zoom(d, encoder, d.zoom) || _draw_raster(d, encoder, d.image)) {
    mset_gpu_show(d.projector, encoder, gpu_drawable(gpu));
    return true;
  }
  return false;
}

static bool _draw_zoom(GpuDisplay d, WGPUCommandEncoder encoder, ZoomFrame &zoom) {
  if (zoom.count) {
    d.projected = mset_gpu_project(d.projector, encoder, d.image.width, d.image.height,
      zoom.layers, zoom.count, zoom.placement, NULL, zoom.now, true,
      zoom.capture, zoom.opacity);
    if (d.projected) {
      d.shown = true;
      d.indexed = false;
      zoom.count = 0;
      return true;
    }
  }
  if (d.projected && zoom.keep && mset_gpu_tick(d.projector, encoder, zoom.now))
    return true;
  if (d.projected) {
    d.projected = false;
    d.dirty = true;
  }
  return false;
}

static bool _draw_raster(GpuDisplay d, WGPUCommandEncoder encoder, const RasterFrame &image) {
  if (image.keys && (d.dirty || !d.indexed || d.presented_palette != image.palette_revision)) {
    d.shown = mset_gpu_palette(d.projector, encoder, image.width, image.height,
      image.key_revision, image.keys, image.palette, image.palette_rows);
    d.indexed = d.shown;
    d.presented_palette = image.palette_revision;
  }
  if (!image.keys || !d.indexed) {
    if (d.dirty || d.indexed || !d.shown)
      d.shown = mset_gpu_pixels(d.projector, image.width, image.height, image.pixels);
    d.indexed = false;
  }
  d.dirty = false;
  return d.shown;
}

static void _release_display(void *user) {
  GpuDisplay display = user;
  // A pending readback still owns the callback record after the window closes.
  if (display.capture) display.capture.display = NULL;
  mset_gpu_destroy(display.projector);
  free(display);
}

GpuDisplay GpuDisplay.open(cui_app *app) {
  GpuDisplay display = calloc(1, sizeof *display);
  if (!display) return NULL;
  if (!gpu_cui_install(app, NULL, _draw, _release_display, display)) {
    free(display);
    return NULL;
  }
  return display;
}

void GpuDisplay.stage(GpuDisplay d, const RasterFrame &image, bool changed) {
  d.zoom.count = 0;
  d.zoom.keep = false;
  d.dirty |= changed || image.width != d.image.width || image.height != d.image.height ||
             image.key_revision != d.image.key_revision;
  d.image = image;
}

void GpuDisplay.zoom(GpuDisplay d, const ZoomFrame &zoom) => d.zoom = zoom;

void GpuDisplay.tick(GpuDisplay d, double now) {
  d.zoom.keep = true;
  d.zoom.now = now;
}

void GpuDisplay.reset(GpuDisplay d) => d.reset = true;

static void _exported(void *user, const void *mapped, uint32_t w, uint32_t h, uint32_t stride) {
  Capture *capture = user;
  defer free(capture);
  if (!capture.display) return;
  capture.display.capture = NULL;
  if (!mapped) return;

  // Both desktop exporters consume the pixels before returning. Borrow
  // the mapped rows when they already have the layout the exporters need.
  const void *pixels = mapped;
  void *packed = NULL;
  if (stride != (size_t)w * sizeof(cui_color)) {
    packed = _mset_copy_snapshot(mapped, w, h, stride);
    if (!packed) return;
    pixels = packed;
  }
  defer if (packed) free(packed);
  if (capture.post) mset_post(capture.window, capture.fragment, pixels, w, h);
  else mset_save_image(pixels, w, h);
}

bool GpuDisplay.export_image(GpuDisplay display, void *window, bool post, const char *fragment) {
  if (display.capture) return true;
  if (!display.shown) return false;
  Capture *capture = calloc(1, sizeof *capture);
  if (!capture) return false;
  capture.display = display;
  capture.window = window;
  capture.post = post;
  if (fragment) snprintf(capture.fragment, sizeof capture.fragment, "%s", fragment);
  if (!mset_gpu_snapshot(display.projector, WGPUCallbackMode_AllowProcessEvents, _exported, capture)) {
    free(capture);
    return false;
  }
  display.capture = capture;
  return true;
}

bool GpuDisplay.export_pending(GpuDisplay display) => display.capture != NULL;
