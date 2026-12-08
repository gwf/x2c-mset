// One camera and progressive raster for both hosts.
#include "mandelbrot.x"
#include "palettes.x"

#include <float.h>
#include <stdlib.h>

enum { PREVIEW_STEP = 16, PREVIEW_LIMIT = 2048, DETAIL_LIMIT = 65536, BATCH = 64, TILE_WIDTH = 64, TILE_HEIGHT = 16 };

typedef struct Camera {
  double left, top, scale, offset_x, offset_y;
  int width, height;
} Camera;

bool Camera.same_view(const Camera &c, const Camera &other) =>
  c.width == other.width && c.height == other.height &&
  c.left == other.left && c.top == other.top && c.scale == other.scale;

double home_scale(int width, int height) => fmax(4.0 / width, 3.0 / height);
static double _spacing(double extent) {
  return extent < DBL_MIN ? DBL_TRUE_MIN : ldexp(1, ilogb(extent) - 52);
}

Camera centered_camera(int w, int h, double real, double imaginary, double scale) {
  double home = home_scale(w, h);
  scale = fmax(_spacing(fmax(fabs(real), fabs(imaginary))), fmin(home, scale));
  for (;;) {
    double limit = _spacing(fmax(fabs(real) + w * .5 * scale, fabs(imaginary) + h * .5 * scale));
    if (scale >= limit) break;
    scale = limit;
  }
  double mx = w * .5 * (home - scale), my = h * .5 * (home - scale);
  real = fmax(-.5 - mx, fmin(-.5 + mx, real));
  imaginary = fmax(-my, fmin(my, imaginary));
  // Match Math.round, including negative half-integers and large integer indices.
  double x = real / scale - w * .5, y = -imaginary / scale - h * .5;
  double left = floor(x) + (x - floor(x) >= .5), top = floor(y) + (y - floor(y) >= .5);
  return (Camera){left,
                  top,
                  scale,
                  fmax(fabs(left), fabs(left + ceil(w / 32.) * 32)) >= 0x1p52 ? 0 : .5,
                  fmax(fabs(top), fabs(top + ceil(h / 32.) * 32)) >= 0x1p52 ? 0 : .5,
                  w,
                  h};
}

static void _color_samples(cui_color *pixels, const float *samples, int count,
                           const MapSettings &s, const ColorRamp &ramp) {
  colorize_cyclic(pixels, samples, count, ramp.colors, ramp.positions,
                  ramp.count, ((360 - s.rotation) % 360) / 360.f, .125 * s.cycles);
  if (s.saturation == 100 && s.brightness == 100) return;
  // The browser applies saturate() to 8-bit channels before its brightness table.
  // Keep luma in thousandths so half-channel values round consistently.
  int saturation = s.saturation;
  float brightness = s.brightness / 100.f;
  for (int i = 0; i < count; i++) {
    unsigned char *rgb = (unsigned char *)&pixels[i];
    int luma = 213 * rgb[0] + 715 * rgb[1] + 72 * rgb[2];
    for (int k = 0; k < 3; k++) {
      int mixed = luma * (100 - saturation) + 1000 * rgb[k] * saturation;
      int channel = (mixed + 50000) / 100000;
      channel = fmin(255, fmax(0, channel));
      rgb[k] = fminf(255, channel * brightness);
    }
  }
}

// Jobs contain values only. A worker never sees a pointer into the owner's raster.
typedef struct RenderJob {
  unsigned generation;
  bool margin;
  int x, y, step, limit, count;
  double left, top, scale;
  unsigned short indices[BATCH];
  float samples[BATCH];
  MandelbrotOrbit orbits[TILE_WIDTH / PREVIEW_STEP];
} RenderJob;

void RenderJob.run(RenderJob &j) {
  if (j.margin) {
    mandelbrot_strided_region(j.samples, j.left, j.top, j.scale, j.step, j.count, 1, j.limit);
  } else if (j.step == PREVIEW_STEP) {
    for (int i = 0; i < j.count; i++) {
      int col = j.indices[i] % TILE_WIDTH, row = j.indices[i] / TILE_WIDTH;
      mandelbrot_checkpoint_region(j.samples + i, j.orbits + i, NULL, 1, j.left + col,
                                   j.top + row, j.scale, 1, 1, 1, j.limit);
    }
  } else {
    mandelbrot_selected_region(j.samples, j.indices, j.count, j.left, j.top, j.scale, TILE_WIDTH, j.limit);
  }
}

static cui_color _blend(cui_color a, cui_color b, int t, int step) {
  int u = step - t;
  return (cui_color){(u * a.r + t * b.r + step / 2) / step,
                     (u * a.g + t * b.g + step / 2) / step,
                     (u * a.b + t * b.b + step / 2) / step, 255};
}

// After a view settles, sample a coarse rectangle twice its width and height.
// This backdrop supplies provisional colors as soon as navigation exposes an edge.
enum { MARGIN_STEP = 32 };
typedef struct Backdrop {
  Camera view;
  int cols, rows, cursor, received;
  unsigned generation;
  double left, top;
  float *samples;
  cui_color *colors;
} Backdrop;

void Backdrop.close(Backdrop &b) {
  free(b.samples);
  free(b.colors);
  b = (Backdrop){0};
}

bool Backdrop.next(Backdrop &b, const Camera &view, unsigned generation, RenderJob &job) {
  if (!b.view.same_view(view) || (generation != b.generation && b.received < b.cols * b.rows)) {
    b.close();
    b.view = view;
    b.generation = generation;
    b.cols = (2 * view.width + MARGIN_STEP - 1) / MARGIN_STEP + 1;
    b.rows = (2 * view.height + MARGIN_STEP - 1) / MARGIN_STEP + 1;
    b.left = view.left - view.width / 2; b.top = view.top - view.height / 2;
    size_t n = (size_t)b.cols * b.rows;
    b.samples = malloc(n * sizeof *b.samples);
    b.colors = calloc(n, sizeof *b.colors);
    if (!b.samples || !b.colors) return false;
    for (size_t i = 0; i < n; i++) b.samples[i] = NAN;
  }
  if (!b.samples || !b.colors || b.cursor == b.cols * b.rows) return false;
  int x = b.cursor % b.cols, y = b.cursor / b.cols;
  int count = b.cols - x < BATCH ? b.cols - x : BATCH;
  job = (RenderJob){.generation = generation, .margin = true, .x = x, .y = y,
                    .step = MARGIN_STEP, .limit = PREVIEW_LIMIT, .count = count,
                    .left = b.left + x * MARGIN_STEP + view.offset_x,
                    .top = b.top + y * MARGIN_STEP + view.offset_y, .scale = view.scale};
  b.cursor += count;
  return true;
}

void Backdrop.recolor(Backdrop &b, const MapSettings &s, const ColorRamp &ramp) {
  if (!b.samples || !b.colors) return;
  for (int i = 0; i < b.cols * b.rows; i++)
    if (!isnan(b.samples[i])) _color_samples(b.colors + i, b.samples + i, 1, s, ramp);
}

static bool _backdrop_pixel(const Backdrop &b, const Camera &view, int x, int y,
                            float *sample, cui_color *color) {
  if (!b.colors || !b.samples) return false;
  double ratio = view.scale / b.view.scale;
  double col = ((view.left + x + view.offset_x) * ratio - b.left) / MARGIN_STEP;
  double row = ((view.top + y + view.offset_y) * ratio - b.top) / MARGIN_STEP;
  if (!(col >= 0 && row >= 0 && col < b.cols - 1 && row < b.rows - 1)) return false;
  int i = (int)(row + .5) * b.cols + (int)(col + .5);
  if (isnan(b.samples[i])) return false;
  *sample = b.samples[i];
  *color = b.colors[i];
  int lo = (int)row * b.cols + (int)col, hi = lo + b.cols;
  if (isnan(b.samples[lo]) || isnan(b.samples[lo + 1]) ||
      isnan(b.samples[hi]) || isnan(b.samples[hi + 1])) return true;
  int fx = (int)((col - (int)col) * 256), fy = (int)((row - (int)row) * 256);
  *color = _blend(_blend(b.colors[lo], b.colors[lo + 1], fx, 256),
                  _blend(b.colors[hi], b.colors[hi + 1], fx, 256), fy, 256);
  return true;
}

typedef struct SavedView { Camera camera; float *samples; } SavedView;
typedef struct Tile { int x, y, contrast; } Tile;
typedef struct Raster {
  Camera camera;
  Backdrop backdrop;
  float *samples;
  unsigned char *exact;
  cui_color *pixels, *display;
  double last_frame, last_change;
  bool dirty, fading, visible;
  MandelbrotOrbit *coarse;
  Tile *tiles;
  SavedView history[3];
  int tile_count, tile, cursor, outstanding, step, limit;
  unsigned generation;
  size_t points;
} Raster;

void Raster.close(Raster &r) {
  r.backdrop.close();
  free(r.samples);
  free(r.exact);
  free(r.pixels);
  free(r.display);
  free(r.coarse);
  free(r.tiles);
  for (int i = 0; i < 3; i++) free(r.history[i].samples);
  r = (Raster){0};
}

void Raster.recolor(Raster &r, const MapSettings &s, const ColorRamp &ramp) {
  r.dirty = true;
  r.backdrop.recolor(s, ramp);
  if (r.samples) _color_samples(r.pixels, r.samples, r.camera.width * r.camera.height, s, ramp);
}

// Keep up to three completed sample planes, newest first. The active frame is separate.
static void _remember(Raster &r) {
  if (r.step || !r.samples) return;
  size_t budget = 64 * 1024 * 1024;
  int slot = 0;
  SavedView views[4] = {{r.camera, r.samples}, r.history[0], r.history[1], r.history[2]};
  r.samples = NULL;
  for (int i = 0; i < 4; i++) {
    size_t bytes = (size_t)views[i].camera.width * views[i].camera.height * sizeof(float);
    if (views[i].samples && slot < 3 && bytes <= budget) {
      r.history[slot++] = views[i];
      budget -= bytes;
    } else free(views[i].samples);
  }
  while (slot < 3) r.history[slot++] = (SavedView){0};
}

bool Raster.set_view(Raster &r, Camera view, const MapSettings &s, const ColorRamp &ramp) {
  Camera old = r.camera;
  if (old.same_view(view)) return true;
  int w = view.width, h = view.height;
  size_t count = (size_t)w * h;
  if (w < 1 || h < 1 || count > INT32_MAX / 4) return false;
  int cols = (w + PREVIEW_STEP - 1) / PREVIEW_STEP, rows = (h + PREVIEW_STEP - 1) / PREVIEW_STEP;
  int tw = (w + TILE_WIDTH - 1) / TILE_WIDTH, th = (h + TILE_HEIGHT - 1) / TILE_HEIGHT;
  Raster next = {.camera = view, .step = PREVIEW_STEP, .limit = PREVIEW_LIMIT,
                 .tile_count = tw * th, .generation = r.generation + 1};
  SavedView *hit = NULL;
  for (int i = 0; i < 3; i++)
    if (r.history[i].samples && r.history[i].camera.same_view(view)) hit = &r.history[i];
  next.pixels = malloc(count * sizeof *next.pixels);
  next.display = malloc(count * sizeof *next.display);
  if (!hit) next.samples = malloc(count * sizeof *next.samples);
  next.exact = calloc(count, 1);
  next.coarse = calloc((size_t)cols * rows, sizeof *next.coarse);
  next.tiles = calloc(next.tile_count, sizeof *next.tiles);
  if (!next.pixels || !next.display || (!hit && !next.samples) || !next.exact || !next.coarse || !next.tiles) {
    next.close();
    return false;
  }
  for (int i = 0; i < next.tile_count; i++)
    next.tiles[i] = (Tile){i % tw * TILE_WIDTH, i / tw * TILE_HEIGHT, 0};
  if (hit) {
    next.samples = hit->samples;
    *hit = (SavedView){0};
    memset(next.exact, 1, count);
    next.step = 0;
    next.recolor(s, ramp);
    memcpy(next.display, next.pixels, count * sizeof *next.display);
  }
  bool aligned = old.scale == view.scale && old.offset_x == view.offset_x && old.offset_y == view.offset_y;
  for (int y = 0; next.step && y < h; y++) {
    double sy = aligned ? view.top - old.top + y
                : old.scale ? ((view.top + y + view.offset_y) * view.scale) / old.scale - old.top : -1;
    for (int x = 0; x < w; x++) {
      size_t i = (size_t)y * w + x;
      double sx = aligned ? view.left - old.left + x
                  : old.scale ? ((view.left + x + view.offset_x) * view.scale) / old.scale - old.left : -1;
      if (sx >= 0 && sx < old.width && sy >= 0 && sy < old.height) {
        size_t j = (size_t)(int)sy * old.width + (int)sx;
        next.samples[i] = r.samples[j];
        next.pixels[i] = r.pixels[j];
        next.display[i] = r.display[j];
        next.exact[i] = aligned && r.exact[j];
      } else {
        if (!_backdrop_pixel(r.backdrop, view, x, y, next.samples + i, next.pixels + i)) {
          next.samples[i] = -1;
          next.pixels[i] = CUI_RGB(0);
        }
        next.display[i] = next.pixels[i];
      }
    }
  }
  next.visible = r.visible && next.step;
  next.last_frame = r.last_frame;
  next.dirty = true;
  next.backdrop = r.backdrop;
  r.backdrop = (Backdrop){0};
  _remember(r);
  memcpy(next.history, r.history, sizeof r.history);
  memset(r.history, 0, sizeof r.history);
  r.close();
  r = next;
  return true;
}

static int _compare_tiles(const void *first, const void *second) {
  const Tile *a = first, *b = second;
  return b->contrast - a->contrast;
}

static void _rank_tiles(Raster &r) {
  for (int i = 0; i < r.tile_count; i++) {
    Tile *t = r.tiles + i;
    for (int y = t->y; y < t->y + TILE_HEIGHT && y < r.camera.height; y += 2)
      for (int x = t->x + 2; x < t->x + TILE_WIDTH && x < r.camera.width; x += 2) {
        cui_color *p = r.pixels + (size_t)y * r.camera.width + x;
        int delta = abs(p->r - p[-2].r) + abs(p->g - p[-2].g) + abs(p->b - p[-2].b);
        if (delta > t->contrast) t->contrast = delta;
      }
  }
  qsort(r.tiles, r.tile_count, sizeof *r.tiles, _compare_tiles);
}

// Interpolate between grid colors once per completed coarse pass. Projected
// and interpolated pixels stay provisional. Only sampled centers become exact.
static void _smooth(Raster &r) {
  int w = r.camera.width, h = r.camera.height, step = r.step;
  for (int y = 0; y < h; y++) {
    int y0 = y - y % step, y1 = y0 + step < h ? y0 + step : y0;
    for (int x0 = 0; x0 < w; x0 += step) {
      int x1 = x0 + step < w ? x0 + step : x0;
      cui_color a = _blend(r.pixels[y0 * w + x0], r.pixels[y1 * w + x0], y - y0, step);
      cui_color b = _blend(r.pixels[y0 * w + x1], r.pixels[y1 * w + x1], y - y0, step);
      for (int dx = 0; dx < step && x0 + dx < w; dx++) {
        size_t i = (size_t)y * w + x0 + dx;
        if (!r.exact[i]) r.pixels[i] = _blend(a, b, dx, step);
      }
    }
  }
}

// The displayed colors can lag the newest samples. Reproject the display
// during navigation, but never read it when deciding which samples are exact.
bool Raster.present(Raster &r, double now, double duration) {
  if (!r.dirty && !r.fading) return false;
  if (r.dirty) r.last_change = now;
  size_t count = (size_t)r.camera.width * r.camera.height;
  // Publish the first useful pass immediately and restore a cache hit directly.
  bool first = !r.visible;
  r.fading = !first && duration > 0 && now - r.last_change < duration;
  if (r.fading) {
    double t = fmax(0, now - r.last_frame) / duration;
    int alpha = (int)round(256 * -expm1(-5 * t));
    for (size_t i = 0; i < count; i++) r.display[i] = _blend(r.display[i], r.pixels[i], alpha, 256);
  } else memcpy(r.display, r.pixels, count * sizeof *r.display);
  if (r.limit == DETAIL_LIMIT || !r.step) r.visible = true;
  r.last_frame = now;
  r.dirty = false;
  return true;
}

static void _advance(Raster &r) {
  if (r.tile < r.tile_count || r.outstanding) return;
  if (r.step > 1) { _smooth(r); r.dirty = true; }
  if (r.limit == PREVIEW_LIMIT) r.limit = DETAIL_LIMIT;
  else r.step /= 2;
  r.tile = r.cursor = 0;
  if (r.step == 1) _rank_tiles(r);
}

bool Raster.next(Raster &r, RenderJob &j) {
  while (r.step) {
    if (r.tile == r.tile_count) {
      if (r.outstanding) return false;
      _advance(r);
      continue;
    }
    Tile t = r.tiles[r.tile];
    j.margin = false;
    j.generation = r.generation;
    j.x = t.x; j.y = t.y; j.step = r.step; j.limit = r.limit; j.count = 0;
    j.left = r.camera.left + t.x + r.camera.offset_x;
    j.top = r.camera.top + t.y + r.camera.offset_y;
    j.scale = r.camera.scale;
    int columns = (TILE_WIDTH / r.step), rows = TILE_HEIGHT / r.step;
    while (r.cursor < rows * columns && j.count < BATCH) {
      int p = r.cursor++, dx = p % columns * r.step, dy = p / columns * r.step;
      int x = t.x + dx, y = t.y + dy;
      if (x >= r.camera.width || y >= r.camera.height || r.exact[(size_t)y * r.camera.width + x]) continue;
      if (r.step == PREVIEW_STEP) {
        int pitch = (r.camera.width + PREVIEW_STEP - 1) / PREVIEW_STEP;
        j.orbits[j.count] = r.coarse[y / PREVIEW_STEP * pitch + x / PREVIEW_STEP];
      }
      j.indices[j.count++] = dy * TILE_WIDTH + dx;
    }
    if (r.cursor == rows * columns) { r.tile++; r.cursor = 0; }
    if (j.count) { r.outstanding++; r.points += j.count; return true; }
  }
  return r.backdrop.next(r.camera, r.generation, j);
}

bool Raster.accept(Raster &r, const RenderJob &j, const MapSettings &s, const ColorRamp &ramp) {
  if (j.generation != r.generation) return false;
  if (j.margin) {
    int start = j.y * r.backdrop.cols + j.x;
    r.backdrop.received += j.count;
    memcpy(r.backdrop.samples + start, j.samples, j.count * sizeof(float));
    _color_samples(r.backdrop.colors + start, j.samples, j.count, s, ramp);
    return true;
  }
  r.dirty = true;
  cui_color colors[BATCH];
  _color_samples(colors, j.samples, j.count, s, ramp);
  for (int i = 0; i < j.count; i++) {
    int x = j.x + j.indices[i] % TILE_WIDTH, y = j.y + j.indices[i] / TILE_WIDTH;
    if (j.step == PREVIEW_STEP) {
      int pitch = (r.camera.width + PREVIEW_STEP - 1) / PREVIEW_STEP;
      r.coarse[y / PREVIEW_STEP * pitch + x / PREVIEW_STEP] = j.orbits[i];
      if (j.limit == PREVIEW_LIMIT && j.orbits[i].at > 0) continue;
    }
    for (int dy = 0; dy < j.step && y + dy < r.camera.height; dy++) {
      size_t row = (size_t)(y + dy) * r.camera.width + x;
      for (int dx = 0; dx < j.step && x + dx < r.camera.width; dx++) {
        if (r.exact[row + dx]) continue;
        r.samples[row + dx] = j.samples[i];
        r.pixels[row + dx] = colors[i];
      }
    }
    if (j.limit == DETAIL_LIMIT) r.exact[(size_t)y * r.camera.width + x] = 1;
  }
  r.outstanding--;
  _advance(r);
  return true;
}

void Raster.batch(Raster &r, const MapSettings &s, const ColorRamp &ramp) {
  RenderJob job;
  if (r.next(job)) { job.run(); r.accept(job, s, ramp); }
}

// Each host can send several small jobs together. Navigation cancels their
// effect through the generation on each job, even if the worker finishes later.
typedef struct RenderBatch { int count; RenderJob jobs[16]; } RenderBatch;

bool Raster.take(Raster &r, RenderBatch &b) {
  b.count = 0;
  while (b.count < 16 && r.next(b.jobs[b.count])) b.count++;
  return b.count > 0;
}

void RenderBatch.run(RenderBatch &b) {
  for (int i = 0; i < b.count; i++) b.jobs[i].run();
}

void Raster.receive(Raster &r, const RenderBatch &b, const MapSettings &s, const ColorRamp &ramp) {
  for (int i = 0; i < b.count; i++) r.accept(b.jobs[i], s, ramp);
}
