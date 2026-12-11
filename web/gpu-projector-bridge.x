/* gpu-projector-bridge.x -- browser host for the shared WebGPU projector

   JavaScript owns the frame loop. Each render call sets one request for
   the synchronous draw callback. An export can finish on a later frame.
*/
#include "render-bridge.x"
#include "gpu-projector.h"
#include "gpu-raw.h"

typedef enum DrawKind { DRAW_NONE, DRAW_PALETTE, DRAW_ZOOM, DRAW_FADE } DrawKind;

typedef struct WebProjection {
  GpuContext *gpu;
  MsetGpuProjector *projector;
  DrawKind kind;
  uint64_t key_revision;
  double now;
  bool drawn, unavailable, fade, capture, shown;
} WebProjection;

static WebProjection projection;

int mset_web_gpu_tick(int width, int height, double now) {
  if (projection.unavailable) return -1;
  if (!projection.gpu) projection.gpu = gpu_attach_canvas("#gpu-projection", _setup, _draw);
  if (!projection.gpu || !gpu_frame(projection.gpu, width, height, now) ||
      projection.unavailable) {
    _stop();
    return -1;
  }
  return projection.projector != NULL;
}

int mset_web_gpu_palette(int width, int height, unsigned revision, double now) {
  if (!projection.projector) return 0;
  projection.key_revision = ((uint64_t)revision << 32) | view_publication();
  return _render(DRAW_PALETTE, width, height, now);
}

int mset_web_gpu_zoom(int width, int height, double now, int fade, int capture) {
  if (!projection.projector) return 0;
  projection.fade = fade;
  projection.capture = capture;
  projection.now = now;
  return _render(DRAW_ZOOM, width, height, now);
}

int mset_web_gpu_fade(int width, int height, double now) {
  if (!projection.projector || !projection.shown) return 0;
  if (!mset_gpu_needs_tick(projection.projector, now)) return 1;
  projection.now = now;
  return _render(DRAW_FADE, width, height, now);
}

void mset_web_gpu_reset(int invalidate_samples) {
  projection.shown = false;
  if (projection.projector) {
    mset_gpu_reset_projection(projection.projector);
    if (invalidate_samples) mset_gpu_invalidate_sources(projection.projector);
  }
  if (invalidate_samples) view_gpu_invalidate_layers();
}

static void _setup(GpuContext *gpu) {
  projection.projector = mset_gpu_create(gpu_device(gpu), gpu_format(gpu));
  if (!projection.projector) projection.unavailable = true;
}

static void _stop(void) {
  mset_gpu_destroy(projection.projector);
  projection.projector = NULL;
  if (projection.gpu) gpu_destroy(projection.gpu);
  projection.gpu = NULL;
  projection.unavailable = true;
}

static bool _render(DrawKind kind, int width, int height, double now) {
  projection.drawn = false;
  projection.kind = kind;
  int ready = mset_web_gpu_tick(width, height, now);
  projection.kind = DRAW_NONE;
  return ready > 0 && projection.drawn;
}

static void _draw(GpuContext *gpu, GpuFrame frame) {
  MsetGpuProjector *p = projection.projector;
  if (projection.kind == DRAW_NONE || !p) return;
  WGPUCommandEncoder encoder = gpu_encoder(gpu);
  switch (projection.kind) {
  case DRAW_PALETTE:
    if (!_draw_palette(p, encoder, frame)) return;
    break;
  case DRAW_ZOOM:
    if (!_draw_zoom(p, encoder, frame)) return;
    break;
  case DRAW_FADE:
    if (!mset_gpu_tick(p, encoder, projection.now)) return;
    break;
  case DRAW_NONE:
    return;
  }
  mset_gpu_show(p, encoder, gpu_drawable(gpu));
  projection.drawn = projection.shown = true;
}

static bool _draw_palette(MsetGpuProjector *p, WGPUCommandEncoder encoder, GpuFrame frame) {
  const uint16_t *keys = view_color_keys();
  return keys && mset_gpu_palette(p, encoder, frame.width_px, frame.height_px,
    projection.key_revision, keys, view_color_table(), view_table_rows());
}

static bool _draw_zoom(MsetGpuProjector *p, WGPUCommandEncoder encoder, GpuFrame frame) {
  MsetGpuPlacement next;
  unsigned count;
  const MsetGpuLayer *layers = view_gpu_layers(count, next);
  if (!count) return false;
  const cui_color *prior = projection.shown ? NULL : view_pixels();
  return mset_gpu_project(p, encoder, frame.width_px, frame.height_px, layers, count,
    next, prior, projection.now, projection.fade, projection.capture, view_motion_opacity);
}

static unsigned char *snapshot_pixels;
static int snapshot_status;

int mset_web_gpu_snapshot(void) {
  snapshot_status = 0;
  return projection.projector && mset_gpu_snapshot(projection.projector,
    WGPUCallbackMode_AllowSpontaneous, _snapshot_ready, NULL);
}

int mset_web_gpu_snapshot_status(void) => snapshot_status;
const void *mset_web_gpu_snapshot_pixels(void) => snapshot_pixels;

void mset_web_gpu_snapshot_end(void) {
  free(snapshot_pixels);
  snapshot_pixels = NULL;
}

static void _snapshot_ready(void *context, const void *pixels, uint32_t w,
                            uint32_t h, uint32_t stride) {
  (void)context;
  snapshot_pixels = _mset_copy_snapshot(pixels, w, h, stride);
  snapshot_status = snapshot_pixels ? 1 : -1;
}
