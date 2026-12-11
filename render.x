// One camera and progressive raster for both hosts.
#include "mandelbrot.x"
#include "palettes.x"
#include "gpu-projector-layout.h"

#include <float.h>
#include <stdlib.h>

enum { PREVIEW_STEP = 16, PREVIEW_LIMIT = 2048, DETAIL_LIMIT = 65536, BATCH = 64, JOBS_PER_BATCH = 16, TILE_WIDTH = 64, TILE_HEIGHT = 16 };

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

static void _adjust_colors(cui_color *pixels, int count, const MapSettings &s) {
  if (s.saturation == 100 && s.brightness == 100) return;
  // Round and clamp saturation to 8-bit channels before applying brightness.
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

static void _color_samples(cui_color *pixels, const float *samples, int count,
                           const MapSettings &s, const ColorRamp &ramp, uint16_t *keys) {
  ramp.colorize(pixels, samples, count, s, keys);
  _adjust_colors(pixels, count, s);
}

static void _map_colors(cui_color *pixels, const uint16_t *keys, int count, const ColorRamp &ramp) {
  const cui_color *table = ramp.indexed.adjusted;
  for (int i = 0; i < count; i++) pixels[i] = table[keys[i]];
}

// Jobs contain values only. A worker never sees a pointer into the owner's raster.
enum { VIEW_JOB, MARGIN_JOB, SURROUND_JOB };
typedef struct RenderJob {
  unsigned generation;
  int kind;
  int x, y, step, limit, count;
  double left, top, scale;
  unsigned short indices[BATCH];
  float samples[BATCH];
  MandelbrotOrbit orbits[TILE_WIDTH / PREVIEW_STEP];
} RenderJob;

void RenderJob.run(RenderJob &j) {
  if (j.kind != VIEW_JOB) {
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

// A sampled image stays in its original coordinate system throughout a gesture.
typedef struct SampleImage {
  Camera camera;
  int step;
  float *samples;
  cui_color *colors, *mips;
  bool sparse;
  unsigned texture_id; // Assigned when this immutable grid is uploaded by a host.
  uint16_t *keys;
} SampleImage;

void SampleImage.close(SampleImage &image) {
  free(image.keys);
  free(image.samples);
  free(image.colors);
  free(image.mips);
  image = (SampleImage){0};
}

void SampleImage.recolor(SampleImage &image, const MapSettings &s, const ColorRamp &ramp, bool filter_only) {
  free(image.mips);
  image.mips = NULL;
  if (!image.samples) return;
  int cols = (image.camera.width + image.step - 1) / image.step;
  int rows = (image.camera.height + image.step - 1) / image.step;
  if (filter_only && image.keys) {
    _map_colors(image.colors, image.keys, cols * rows, ramp);
    return;
  }
  if (ramp.indexed && !image.keys) image.keys = calloc((size_t)cols * rows, sizeof *image.keys);
  image.sparse = false;
  for (int i = 0; i < cols * rows;) {
    int start = i;
    while (i < cols * rows && !isnan(image.samples[i])) i++;
    if (i > start) _color_samples(image.colors + start, image.samples + start, i - start, s, ramp, image.keys ? image.keys + start : NULL);
    if (i < cols * rows) {
      if (image.keys) image.keys[i] = 0;
      image.colors[i++] = (cui_color){0};
      image.sparse = true;
    }
  }
}
// Each backdrop sample stands in for a wide patch. Use nearby sampled
// colors to estimate that patch, including at the boundary of the grid.
static void _smooth_backdrop(SampleImage &image) {
  if (!image.colors) return;
  int cols = (image.camera.width + image.step - 1) / image.step;
  int rows = (image.camera.height + image.step - 1) / image.step;
  cui_color *lines = malloc((size_t)cols * rows * sizeof *lines);
  if (!lines) return;
  defer free(lines);
  for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++) {
    int i = y * cols + x;
    cui_color left = image.colors[i - (x > 0)], right = image.colors[i + (x + 1 < cols)];
    lines[i] = _blend(image.colors[i], _blend(left, right, 1, 2), 1, 2);
  }
  for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++) {
    int i = y * cols + x;
    cui_color top = lines[i - (y > 0 ? cols : 0)], bottom = lines[i + (y + 1 < rows ? cols : 0)];
    image.colors[i] = _blend(lines[i], _blend(top, bottom, 1, 2), 1, 2);
  }
}
// Sample the surroundings before a gesture exposes them. Adjacent cameras
// reuse this grid until they leave its bounds or need a finer scale.
bool SampleImage.cover(SampleImage &image, const Camera &c, const MapSettings &s, const ColorRamp &ramp) {
  if (image.samples) {
    Camera src = image.camera;
    double ratio = c.scale / src.scale;
    double x = fma(c.left, ratio, -src.left) + c.offset_x * ratio - src.offset_x;
    double y = fma(c.top, ratio, -src.top) + c.offset_y * ratio - src.offset_y;
    if (ratio >= .5 && x >= 0 && y >= 0 &&
        x + (c.width - 1) * ratio < src.width - 1 && y + (c.height - 1) * ratio < src.height - 1)
      return true;
  }
  Camera region = c;
  region.left -= c.width / 2;
  region.top -= c.height / 2;
  region.width = 2 * c.width;
  region.height = 2 * c.height;
  int step = 32, cols, rows;
  for (;;) {
    cols = (region.width + step - 1) / step;
    rows = (region.height + step - 1) / step;
    if ((size_t)cols * rows <= 2048) break;
    step *= 2;
  }
  SampleImage next = {.camera = region, .step = step};
  int count = cols * rows;
  next.samples = malloc(count * sizeof *next.samples);
  next.colors = malloc(count * sizeof *next.colors);
  if (!next.samples || !next.colors) { next.close(); return false; }
  // An unfinished orbit has no color yet. Preserve cheaply resolved samples
  // and bound the number of full-depth samples computed on the input thread.
  enum { DEEP_SAMPLES = 96 };
  MandelbrotOrbit *orbits = malloc(cols * sizeof *orbits);
  if (!orbits) { next.close(); return false; }
  defer free(orbits);
  int pending = 0;
  for (int y = 0; y < rows; y++) {
    memset(orbits, 0, cols * sizeof *orbits);
    float *line = next.samples + y * cols;
    mandelbrot_checkpoint_region(line, orbits, NULL, cols, region.left + c.offset_x,
                                 region.top + c.offset_y + y * (double)step, c.scale, step, cols, 1, PREVIEW_LIMIT);
    for (int x = 0; x < cols; x++) {
      if (orbits[x].at >= 0) { line[x] = NAN; pending++; }
    }
  }
  if (pending > DEEP_SAMPLES) {
    while ((size_t)cols * rows > DEEP_SAMPLES) {
      step *= 2;
      cols = (region.width + step - 1) / step;
      rows = (region.height + step - 1) / step;
    }
    next.step = step;
    mandelbrot_strided_region(next.samples, region.left + c.offset_x, region.top + c.offset_y,
                              c.scale, step, cols, rows, DETAIL_LIMIT);
  } else if (pending) {
    for (int y = 0; y < rows; y++) {
      float *line = next.samples + y * cols;
      for (int x = 0; x < cols;) {
        int start = x;
        while (x < cols && isnan(line[x])) x++;
        if (x > start)
          mandelbrot_strided_region(line + start, region.left + c.offset_x + start * (double)step,
                                    region.top + c.offset_y + y * (double)step, c.scale, step, x - start, 1, DETAIL_LIMIT);
        else x++;
      }
    }
  }
  next.recolor(s, ramp, false);
  _smooth_backdrop(next);
  image.close();
  image = next;
  return true;
}

static bool _take_row(SampleImage &image, int &cursor, unsigned generation, int kind, RenderJob &job) {
  if (!image.samples) return false;
  Camera c = image.camera;
  int step = image.step, cols = (c.width + step - 1) / step, rows = (c.height + step - 1) / step;
  if (cursor >= cols * rows) return false;
  int x = cursor % cols, y = cursor / cols;
  int n = cols - x < BATCH ? cols - x : BATCH;
  job = (RenderJob){.kind = kind, .generation = generation, .x = cursor,
                    .step = step, .limit = DETAIL_LIMIT, .count = n, .scale = c.scale,
                    .left = c.left + x * step + c.offset_x, .top = c.top + y * step + c.offset_y};
  cursor += n;
  return true;
}

typedef struct Bounds { int x, y, right, bottom; } Bounds;
typedef struct Tile { int x, y, contrast; } Tile;
enum { MAX_PREVIEWS = 16, MAX_LAYERS = 8 + MAX_PREVIEWS };
// Keep the prior camera's unblended display projected onto the current grid.
// It affects presentation only. Refinement and cache selection use r.pixels.
typedef struct MotionFade {
  cui_color *prior, *output;
  Bounds overlap;
  double started;
  int opacity;
  bool presented, active;
} MotionFade;

void MotionFade.close(MotionFade &m) {
  free(m.prior);
  free(m.output);
  m = (MotionFade){0};
}

typedef struct Raster {
  Camera camera;
  SampleImage surroundings, pending_surroundings;
  int surround_cursor, surround_received;
  unsigned surround_generation;
  bool motion_surroundings;
  SampleImage backdrop, margin, detail_margin, pending_margin;
  int margin_cursor, margin_received;
  MapSettings settings;
  ColorRamp ramp;
  MotionFade motion;
  float *samples;
  unsigned char *exact, *spacing;
  cui_color *pixels, *display;
  uint16_t *keys;
  double last_frame, last_change;
  bool dirty, fading, visible, projected, covered;
  MandelbrotOrbit *coarse;
  Tile *tiles;
  SampleImage history[3], previews[MAX_PREVIEWS + 1];
  int preview_count;
  double sample_sizes[256];
  int size_count;
  Bounds work;
  int tile_count, tile, cursor, outstanding, step, limit;
  unsigned generation, publication;
  unsigned texture_id; // Follows the completed pixel plane into and out of history.
  size_t points;
} Raster;

void Raster.close(Raster &r) {
  r.surroundings.close();
  r.pending_surroundings.close();
  r.backdrop.close();
  r.margin.close();
  r.detail_margin.close();
  r.pending_margin.close();
  r.motion.close();
  free(r.keys);
  free(r.samples);
  free(r.exact);
  free(r.spacing);
  free(r.pixels);
  free(r.display);
  free(r.coarse);
  free(r.tiles);
  for (int i = 0; i < 3; i++) r.history[i].close();
  for (int i = 0; i < r.preview_count; i++) r.previews[i].close();
  r = (Raster){0};
}

// Cache box-filtered colors for repeated reductions of a completed image.
static size_t _mip_count(int w, int h) {
  size_t count = 0;
  while (w > 1 || h > 1) {
    w = (w + 1) / 2; h = (h + 1) / 2;
    count += (size_t)w * h;
  }
  return count;
}

static bool _build_mips(SampleImage &image, int w, int h) {
  if (image.mips) return true;
  cui_color *out = malloc(_mip_count(w, h) * sizeof *out);
  if (!out) return false;
  image.mips = out;
  const cui_color *input = image.colors;
  while (w > 1 || h > 1) {
    int nw = (w + 1) / 2, nh = (h + 1) / 2;
    for (int y = 0; y < nh; y++) for (int x = 0; x < nw; x++) {
      int i = 2 * y * w + 2 * x, dx = 2 * x + 1 < w, dy = 2 * y + 1 < h ? w : 0;
      cui_color a = input[i], b = input[i + dx], c = input[i + dy], d = input[i + dy + dx];
      out[y * nw + x] = (cui_color){(a.r+b.r+c.r+d.r+2)/4, (a.g+b.g+c.g+d.g+2)/4,
                                     (a.b+b.b+c.b+d.b+2)/4, 255};
    }
    input = out;
    out += (size_t)nw * nh;
    w = nw; h = nh;
  }
  return true;
}

// A destination pixel can cover several samples when zooming out. Average
// the covered portion of each source cell to suppress flicker in fine bands.
typedef struct Footprint { int first, last; double start, end; } Footprint;

static Footprint _footprint(double center, double width, int count) {
  double start = fmax(0, center + .5 - width * .5);
  double end = fmin(count, center + .5 + width * .5);
  return (Footprint){(int)start, (int)ceil(end) - 1, start, end};
}

static cui_color _area_color(const cui_color *pixels, int pitch, Footprint x, Footprint y) {
  double red = 0, green = 0, blue = 0, alpha = 0;
  for (int row = y.first; row <= y.last; row++) {
    double height = fmin(row + 1, y.end) - fmax(row, y.start);
    for (int col = x.first; col <= x.last; col++) {
      cui_color p = pixels[(size_t)row * pitch + col];

      double area = height * (fmin(col + 1, x.end) - fmax(col, x.start));
      red += area * p.r; green += area * p.g; blue += area * p.b; alpha += area * p.a;
    }
  }
  double area = (x.end - x.start) * (y.end - y.start);
  if (area <= 0) return (cui_color){0};
  return (cui_color){red / area + .5, green / area + .5, blue / area + .5, alpha / area + .5};
}

// Up to three source cells contribute after selecting a reduced level.
typedef struct Taps { int a, b, c, wa, wc; } Taps;

static Taps _taps(double at, double width, int count, double smoothing) {
  at = fmax(0, fmin(count - 1, at));
  if (smoothing > 0) {
    // Crossfade linear interpolation with the average of two linear samples
    // half a cell to either side. Both kernels agree midway between centers.
    int center = (int)(at + .5);
    double t = at - center, side = smoothing * (.5 - fabs(t)) * .5;
    double wa = fmax(0, -t) + side;
    double wc = fmax(0,  t) + side;
    return (Taps){center - (center > 0), center, center + (center + 1 < count),
                  (int)(256 * wa + .5), (int)(256 * wc + .5)};
  }
  if (width <= 1) {
    int a = (int)at, c = a + (a + 1 < count);
    int wc = (int)((at - a) * 256 + .5);
    return (Taps){a, a, c, 256 - wc, wc};
  }
  Footprint f = _footprint(at, width, count);
  if (f.first == f.last) return (Taps){f.first, f.first, f.first, 256, 0};
  double unit = 256 / (f.end - f.start);
  int wa = (int)((f.first + 1 - f.start) * unit + .5);
  int wc = f.last == f.first + 1 ? 256 - wa : (int)((f.end - f.last) * unit + .5);
  return (Taps){f.first, f.first + 1, f.last, wa, wc};
}

static cui_color _weighted(cui_color a, cui_color b, cui_color c, int wa, int wc) {
  // Each 16-bit lane holds one channel times its weight. The weights
  // sum to 256, so rounding cannot carry into the neighboring lane.
  uint32_t x, y, z;
  memcpy(&x, &a, sizeof x); memcpy(&y, &b, sizeof y); memcpy(&z, &c, sizeof z);
  uint32_t mask = 0x00ff00ff, round = 0x00800080, wb = 256 - wa - wc;
  uint32_t lo = (x & mask) * wa + (y & mask) * wb + (z & mask) * wc + round;
  uint32_t hi = ((x >> 8) & mask) * wa + ((y >> 8) & mask) * wb + ((z >> 8) & mask) * wc + round;
  uint32_t packed = ((lo >> 8) & mask) | (hi & ~mask);
  cui_color result;
  memcpy(&result, &packed, sizeof result);
  return result;
}

// Missing samples are transparent black. Filtering their RGBA values
// already multiplies the interpolated color by its coverage.
static cui_color _over(cui_color base, cui_color color) {
  if (color.a == 255) return color;
  int rest = 255 - color.a;
  return (cui_color){color.r + (base.r * rest + 127) / 255,
                     color.g + (base.g * rest + 127) / 255,
                     color.b + (base.b * rest + 127) / 255, 255};
}

// Dense rows have opaque alpha. All four bytes can use the same blend;
// the weights sum to 256 and the rounded sum fits in sixteen bits.
static void _blend_span(cui_color *dest, const cui_color *a, const cui_color *b,
                        const cui_color *c, int count, int wa, int wc) {
  unsigned char *restrict output = (unsigned char *)dest;
  const unsigned char *first = (const unsigned char *)a, *mid = (const unsigned char *)b,
                      *last = (const unsigned char *)c;
  int wb = 256 - wa - wc;
  for (size_t i = 0; i < (size_t)count * sizeof *dest; i++) {
    uint16_t sum = first[i] * wa + mid[i] * wb + last[i] * wc + 128;
    output[i] = sum >> 8;
  }
}

// Windowed sinc reconstruction for a shrinking dense grid. Normalize each
// subpixel phase independently so a flat field stays exactly the same color.
typedef struct ReductionKernel { int16_t weight[6]; } ReductionKernel;
static double _sinc(double x) => fabs(x) < 1e-10 ? 1 : sin(x) / x;

static void _reduction_phases(ReductionKernel *table, double width, double smoothing) {
  // Ease into the filter near 1:1 and back to the existing filter at the mip boundary.
  double mix = fmin(1, (width - 1) / .10) * fmin(1, (2 - width) / .25);
  mix = mix * mix * (3 - 2 * mix);
  // Use 76.5% of destination Nyquist to suppress one-frame changes at reversals.
  for (int phase = 0; phase <= 128; phase++) {
    double t = phase / 128., kernel[6], sum = 0;
    for (int k = 0; k < 6; k++) {
      double d = 3.141592653589793 * (k - 2 - t);
      kernel[k] = _sinc(.765 * d / width) * _sinc(d / 3);
      sum += kernel[k];
    }
    Taps old = _taps(2 + t, width, 6, smoothing);
    int total = 0;
    for (int k = 0; k < 6; k++) {
      int weight = (k == old.a ? old.wa : 0) + (k == old.b ? 256 - old.wa - old.wc : 0) + (k == old.c ? old.wc : 0);
      table[phase].weight[k] = (int16_t)round(64 * mix * kernel[k] / sum + (1 - mix) * weight / 4);
      total += table[phase].weight[k];
    }
    table[phase].weight[t < .5 ? 2 : 3] += 64 - total;
  }
}

// Width is the source samples covered by one destination pixel at the chosen level.
// The phase count also identifies the coefficient table used by the GPU.
enum { AREA_FILTER = 0, SIX_TAP_PHASES = 128, INTERPOLATION_PHASES = 256 };
typedef struct Sampling {
  int level, phases;
  double width, smoothing;
} Sampling;

Sampling projection_sampling(double ratio, int step, int cols, int rows, bool sparse, bool mips, bool temporal) {
  double width = ratio / step;
  int level = 0;
  while (mips && step == 1 && width >= 2 && (cols > 1 || rows > 1)) {
    cols = (cols + 1) / 2;
    rows = (rows + 1) / 2;
    width *= .5;
    level++;
  }
  int phases = INTERPOLATION_PHASES;
  if (width > 2) phases = AREA_FILTER;
  else if (temporal && step == 1 && !sparse && level == 0 && width > 1 && width < 2)
    phases = SIX_TAP_PHASES;
  // Motion fading supplies some smoothing. Coarse grids interpolate linearly.
  double t = step == 1 ? fmin(1, fabs(1-width) / (temporal ? .25 : .20)) : 0;
  return (Sampling){level, phases, width, t*t*(3-2*t)};
}

// Two rows of RGBA coefficients for the two separable texture passes.
// Column 256 includes the last fraction before the next source pixel.
float *Sampling.coefficients(const Sampling &sampling) {
  static float weights[2][257][4];
  double width = sampling.width, smoothing = sampling.smoothing;
  bool six = sampling.phases == SIX_TAP_PHASES;
  ReductionKernel table[129];
  if (sampling.phases == AREA_FILTER) return &weights[0][0][0]; // The area shader integrates directly.
  if (six) _reduction_phases(table, width, smoothing);
  for (int p = 0; p <= 256; p++) {
    Taps t = _taps(2 + p / 256., width, 8, smoothing);
    for (int k = 0; k < 6; k++) {
      int w = (t.a == k ? t.wa : 0) + (t.b == k ? 256 - t.wa - t.wc : 0) + (t.c == k ? t.wc : 0);
      weights[k / 4][p][k % 4] = six ? table[(p+1) / 2].weight[k] / 64.f : w / 256.f;
    }
  }
  return &weights[0][0][0];
}

typedef struct ReductionColumn {
  int first;
  int16_t weights[3][8];
} ReductionColumn;

static unsigned char _reduce_byte(int16_t sum) {
  int value = (sum + 32) >> 6;
  return value < 0 ? 0 : value > 255 ? 255 : value;
}

static void _reduce_line(cui_color *output, const cui_color *padded, const ReductionColumn *columns, int w) {
  for (int x = 0; x < w; x++) {
    const unsigned char *p = (const unsigned char *)(padded + columns[x].first);
    const ReductionColumn *column = columns + x;
    // Each eight-byte load contains RGBA for two adjacent taps.
    int16_t partial[8];
    for (int lane = 0; lane < 8; lane++)
      partial[lane] = p[lane] * column.weights[0][lane] +
                      p[8 + lane] * column.weights[1][lane] +
                      p[16 + lane] * column.weights[2][lane];
    unsigned char *dest = (unsigned char *)(output + x);
    for (int c = 0; c < 4; c++) dest[c] = _reduce_byte(partial[c] + partial[c + 4]);
  }
}

static bool _reduce_rows(cui_color *pixels, unsigned char *spacing, int pitch, int quality,
                         const double *sizes, bool fresh, const cui_color *source, int cols, int rows,
                         int w, int h, double x0, double y0, double width, double smoothing) {
  ReductionKernel table[129];
  _reduction_phases(table, width, smoothing);
  ReductionColumn *columns = malloc((size_t)w * sizeof *columns);
  cui_color *padded = malloc(((size_t)cols + 5) * sizeof *padded);
  cui_color *buffer = malloc((size_t)7 * w * sizeof *buffer);
  if (!columns || !padded || !buffer) {
    free(columns);
    free(padded);
    free(buffer);
    return false;
  }
  for (int x = 0; x < w; x++) {
    double at = fmax(0, fmin(cols - 1, x0 + x * width));
    int from = (int)at;
    columns[x].first = from;
    ReductionKernel phase = table[(int)((at - from) * 128 + .5)];
    for (int k = 0; k < 3; k++) for (int lane = 0; lane < 8; lane++)
      columns[x].weights[k][lane] = phase.weight[2 * k + lane / 4];
  }
  // Each horizontal row is shared by up to six successive output rows.
  int saved[6] = {-1, -1, -1, -1, -1, -1};
  for (int y = 0; y < h; y++) {
    double at = fmax(0, fmin(rows - 1, y0 + y * width));
    int top = (int)at;
    const unsigned char *line[6];
    for (int k = 0; k < 6; k++) {
      int row = top + k - 2;
      if (row < 0) row = 0;
      if (row >= rows) row = rows - 1;
      int slot = row % 6;
      line[k] = (const unsigned char *)(buffer + slot * w);
      if (saved[slot] == row) continue;
      saved[slot] = row;
      const cui_color *src = source + (size_t)row * cols;
      memcpy(padded + 2, src, (size_t)cols * sizeof *src);
      padded[0] = padded[1] = padded[2];
      padded[cols + 2] = padded[cols + 3] = padded[cols + 4] = padded[cols + 1];
      _reduce_line(buffer + slot * w, padded, columns, w);
    }
    ReductionKernel t = table[(int)((at - top) * 128 + .5)];
    size_t start = (size_t)y * pitch;
    cui_color *out = fresh ? pixels + start : buffer + 6 * w;
    unsigned char *restrict dst = (unsigned char *)out;
    for (int j = 0; j < 4 * w; j++)
      dst[j] = _reduce_byte(line[0][j]*t.weight[0] + line[1][j]*t.weight[1] + line[2][j]*t.weight[2] +
                            line[3][j]*t.weight[3] + line[4][j]*t.weight[4] + line[5][j]*t.weight[5]);
    if (fresh) memset(spacing + start, quality, w);
    else for (int x = 0; x < w; x++) if (sizes[spacing[start + x]] >= sizes[quality]) {
      pixels[start + x] = out[x];
      spacing[start + x] = quality;
    }
  }
  free(buffer);
  free(padded);
  free(columns);
  return true;
}

static bool _resample_rows(cui_color *pixels, unsigned char *spacing, int pitch, int quality, const double *sizes, bool sparse, bool fresh,
                           const cui_color *source, int cols, int rows, int w, int h,
                           double x0, double y0, double width, double smoothing) {
  Taps *horizontal = malloc((size_t)w * sizeof *horizontal);
  cui_color *lines = malloc(3 * (size_t)w * sizeof *lines);
  if (!lines || !horizontal) {
    free(horizontal);
    free(lines);
    return false;
  }
  for (int x = 0; x < w; x++) horizontal[x] = _taps(x0 + x * width, width, cols, smoothing);
  int saved[3] = {-1, -1, -1};
  double size = sizes ? sizes[quality] : 0;
  for (int y = 0; y < h; y++) {
    size_t start = (size_t)y * pitch;
    unsigned char *quality_row = spacing && !fresh ? spacing + start : NULL;
    if (fresh) memset(spacing + start, quality, w);
    int left = 0;
    if (quality_row) while (left < w && sizes[quality_row[left]] < size) left++;
    if (left == w) continue;
    Taps t = _taps(y0 + y * width, width, rows, smoothing);
    for (int row = t.a; row <= t.c; row++) {
      int slot = row % 3;
      if (saved[slot] == row) continue;
      saved[slot] = row;
      const cui_color *src = source + (size_t)row * cols;
      cui_color *line = lines + slot * w;
      for (int x = 0; x < w; x++) {
        Taps u = horizontal[x];
        line[x] = _weighted(src[u.a], src[u.b], src[u.c], u.wa, u.wc);
      }
    }
    const cui_color *a = lines + t.a % 3 * w, *b = lines + t.b % 3 * w, *c = lines + t.c % 3 * w;
    // Blend continuous spans of opaque samples without branching on each
    // output pixel. Sparse previews must preserve the pixels below their holes.
    for (int x = left; x < w;) {
      int end = w;
      if (quality_row) {
        while (x < w && sizes[quality_row[x]] < size) x++;
        end = x;
        while (end < w && sizes[quality_row[end]] >= size) end++;
      }
      if (sparse) {
        for (; x < end; x++) {
          cui_color color = _weighted(a[x], b[x], c[x], t.wa, t.wc);
          if (color.a) {
            pixels[start + x] = _over(pixels[start + x], color);
            if (quality_row) quality_row[x] = quality;
          }
        }
      } else {
        if (quality_row) memset(quality_row + x, quality, end - x);
        _blend_span(pixels + start + x, a + x, b + x, c + x, end - x, t.wa, t.wc);
        x = end;
      }
    }
  }
  free(horizontal);
  free(lines);
  return true;
}

static bool _aligned(const Camera &a, const Camera &b) =>
  a.scale == b.scale && a.offset_x == b.offset_x && a.offset_y == b.offset_y;

// Zero is an exact destination sample. Other sources compete by the distance
// between their original samples, including small differences between zoom ticks.
double Camera.sample_spacing(const Camera &src, const Camera &view, int step) =>
  step == 1 && _aligned(view, src) ? 0 : step * src.scale;

static double _sample_size(const Camera &view, const SampleImage &image) =>
  image.camera.sample_spacing(view, image.step);

// Keep the per-pixel plane at one byte. During an aligned pan the only new
// spacings are powers of two on the same grid. A scale change starts a new table.
static int _size_tag(Raster &r, double size) {
  if (size == 0) return 0;
  for (int i = 1; i <= r.size_count; i++) if (r.sample_sizes[i] == size) return i;
  if (r.size_count >= 254) return -1;
  r.sample_sizes[++r.size_count] = size;
  return r.size_count;
}

typedef struct Placement {
  Bounds bounds;
  double x0, y0, ratio, spacing;
  bool aligned, sparse;
} Placement;

static bool Bounds.empty(Bounds b) => b.right <= b.x || b.bottom <= b.y;
static bool Bounds.contains(Bounds b, Bounds other) =>
  b.x <= other.x && b.y <= other.y && b.right >= other.right && b.bottom >= other.bottom;

static Bounds Bounds.intersect(Bounds b, Bounds clip) =>
  (Bounds){b.x > clip.x ? b.x : clip.x, b.y > clip.y ? b.y : clip.y,
           b.right < clip.right ? b.right : clip.right, b.bottom < clip.bottom ? b.bottom : clip.bottom};

// Coordinates of destination pixel zero in the source grid. Subtract in
// double precision before converting any placement to GPU texture coordinates.
Placement Camera.place(const Camera &view, const Camera &src, int step, bool sparse) {
  double ratio = view.scale / src.scale;
  bool aligned = _aligned(view, src);
  double x0 = aligned ? view.left - src.left : fma(view.left, ratio, -src.left) + view.offset_x * ratio - src.offset_x;
  double y0 = aligned ? view.top - src.top : fma(view.top, ratio, -src.top) + view.offset_y * ratio - src.offset_y;
  if (!(ratio > 0) || !isfinite(ratio) || !isfinite(x0) || !isfinite(y0)) return (Placement){0};
  Bounds bounds = {fmax(0, fmin(view.width, ceil((-.5 - x0) / ratio))),
                   fmax(0, fmin(view.height, ceil((-.5 - y0) / ratio))),
                   fmax(0, fmin(view.width, ceil((src.width - .5 - x0) / ratio))),
                   fmax(0, fmin(view.height, ceil((src.height - .5 - y0) / ratio)))};
  return (Placement){bounds, x0, y0, ratio, src.sample_spacing(view, step), aligned, sparse};
}

// Express the source grid in destination pixels for a texture draw.
void Placement.texture_transform(const Placement &p, int step, double &x, double &y, double &scale) {
  x = .5 - (p.x0 + .5 * step) / p.ratio;
  y = .5 - (p.y0 + .5 * step) / p.ratio;
  scale = step / p.ratio;
}

// Texture slots keep their identity as the camera moves. Draw order changes
// with destination sample spacing; for ties the newer source stays in front.
typedef struct LayerPlan {
  Placement slots[MAX_LAYERS];
  int order[MAX_LAYERS], count;
  bool hidden[MAX_LAYERS], covered;
} LayerPlan;

void LayerPlan.add(LayerPlan &p, int slot, Placement placement) {
  p.slots[slot] = placement;
  if (placement.bounds.empty()) return;
  int i = p.count++;
  while (i && p.slots[p.order[i-1]].spacing < placement.spacing) {
    p.order[i] = p.order[i-1];
    i--;
  }
  p.order[i] = slot;
}

void LayerPlan.select(LayerPlan &p, Bounds viewport) {
  for (int i = 0; i < p.count; i++) {
    int slot = p.order[i];
    Placement layer = p.slots[slot];
    if (!layer.sparse && layer.bounds.contains(viewport)) p.covered = true;
    for (int j = i + 1; j < p.count; j++) {
      Placement front = p.slots[p.order[j]];
      if (!front.sparse && front.bounds.contains(layer.bounds)) {
        p.hidden[slot] = true;
        break;
      }
    }
  }
}

// Only aligned samples from the original grid can seed an exact value.
static Bounds _project_rect(const Camera &c, cui_color *pixels, SampleImage &image, Raster &?target,
                            Placement placement, Bounds clip, bool fresh) {
  Bounds painted = placement.bounds.intersect(clip);
  if (!image.colors || painted.empty()) return (Bounds){0};
  int left = painted.x, right = painted.right, top = painted.y, bottom = painted.bottom;
  int step = image.step, cols = (image.camera.width + step - 1) / step, rows = (image.camera.height + step - 1) / step;
  double ratio = placement.ratio, x0 = placement.x0, y0 = placement.y0;
  double size = placement.spacing;
  int spacing = target ? _size_tag(target, size) : 0;
  if (spacing < 0) return (Bounds){0};
  const cui_color *colors = image.colors;
  bool temporal = target && target.motion.overlap.right > target.motion.overlap.x;
  Sampling sampling = projection_sampling(ratio, step, cols, rows, image.sparse, target != NULL, temporal);
  if (sampling.level && !_build_mips(image, cols, rows))
    sampling = projection_sampling(ratio, step, cols, rows, image.sparse, false, temporal);
  if (sampling.level) {
    // Coordinates refer to sample centers. A reduced cell is centered halfway
    // between the first and last original samples it contains.
    const cui_color *level = image.mips;
    for (int i = 0; i < sampling.level; i++) {
      colors = level;
      cols = (cols + 1) / 2; rows = (rows + 1) / 2;
      level += (size_t)cols * rows;
      ratio *= .5; x0 = (x0 - .5) * .5; y0 = (y0 - .5) * .5;
    }
  }
  size_t at = (size_t)top * c.width + left;
  if (placement.aligned && step == 1) {
    for (int y = top; y < bottom; y++, at += c.width) {
      size_t from = (size_t)(int)(y0 + y) * cols + (int)(x0 + left), n = right - left;
      memcpy(pixels + at, colors + from, n * sizeof *pixels);
      if (target) {
        if (target.keys && image.keys) memcpy(target.keys + at, image.keys + from, n * sizeof *target.keys);
        else if (target.keys) { free(target.keys); target.keys = NULL; }
        memcpy(target.samples + at, image.samples + from, n * sizeof *target.samples);
        memset(target.spacing + at, 0, n); memset(target.exact + at, 1, n);
      }
    }
    return painted;
  }
  double width = sampling.width, smoothing = sampling.smoothing;
  if (sampling.phases != AREA_FILTER) {
    if (target && sampling.phases == SIX_TAP_PHASES &&
        _reduce_rows(pixels+at, target.spacing+at, c.width, spacing, target.sample_sizes, fresh, colors,
                     cols, rows, right-left, bottom-top, x0+left*ratio, y0+top*ratio, width, smoothing)) return painted;
    if (!_resample_rows(pixels + at, target ? target.spacing + at : NULL, c.width, spacing, target ? target.sample_sizes : NULL, image.sparse, fresh, colors,
                   cols, rows, right-left, bottom-top, (x0 + left*ratio)/step, (y0 + top*ratio)/step, width, smoothing)) return (Bounds){0};
    return painted;
  }
  // A sparse preview can lack reduced levels.
  for (int y = top; y < bottom; y++) {
    double row = fmin(rows - 1, fmax(0, (y0 + y * ratio) / step));
    Footprint vertical = _footprint(row, width, rows);
    for (int x = left; x < right; x++) {
      size_t i = (size_t)y * c.width + x;
      if (target && target.sample_sizes[target.spacing[i]] < size) continue;
      double col = fmin(cols - 1, fmax(0, (x0 + x * ratio) / step));
      cui_color color = _area_color(colors, cols, _footprint(col, width, cols), vertical);
      if (!color.a) continue;
      pixels[i] = _over(pixels[i], color);
      if (target) target.spacing[i] = spacing;
    }
  }
  return painted;
}

void SampleImage.project(SampleImage &image, const Camera &c, cui_color *pixels, Raster &?target) {
  _project_rect(c, pixels, image, target, c.place(image.camera, image.step, image.sparse), (Bounds){0, 0, c.width, c.height}, false);
}

// Reuse an opaque grid through a wheel burst when it covers all four edges
// and its projected cells are small enough to show the surrounding structure.
static bool _inside_grid(const Camera &src, const Camera &view, double ratio, double padding) {
  double x = fma(view.left, ratio, -src.left) + view.offset_x * ratio - src.offset_x;
  double y = fma(view.top, ratio, -src.top) + view.offset_y * ratio - src.offset_y;
  double pad_x = padding * view.width, pad_y = padding * view.height;
  return x - pad_x * ratio >= -.5 && y - pad_y * ratio >= -.5 &&
         x + (view.width - 1 + pad_x) * ratio < src.width - .5 &&
         y + (view.height - 1 + pad_y) * ratio < src.height - .5;
}

static bool _covers_motion(const SampleImage &image, const Camera &view) {
  if (!image.colors) return false;
  double ratio = view.scale / image.camera.scale;
  return image.step <= 32 * ratio && _inside_grid(image.camera, view, ratio, 0);
}

// Compare the outer pixel edges, including the half-pixel offset. A sparse
// grid cannot replace its underlay because unresolved samples are transparent.
static bool _contains(const SampleImage &outer, const SampleImage &inner) {
  Camera a = outer.camera, b = inner.camera;
  double ratio = b.scale / a.scale;
  double x = fma(b.left, ratio, -a.left) + (b.offset_x - .5) * ratio - a.offset_x + .5;
  double y = fma(b.top, ratio, -a.top) + (b.offset_y - .5) * ratio - a.offset_y + .5;
  return !outer.sparse && outer.step * a.scale <= inner.step * b.scale &&
         x >= 0 && y >= 0 && x + b.width * ratio <= a.width && y + b.height * ratio <= a.height;
}

static bool _on_screen(const Camera &view, const Camera &src) {
  double ratio = view.scale / src.scale;
  double x = fma(view.left, ratio, -src.left) + view.offset_x * ratio - src.offset_x;
  double y = fma(view.top, ratio, -src.top) + view.offset_y * ratio - src.offset_y;
  return x < src.width - .5 && y < src.height - .5 &&
         x + (view.width - 1) * ratio >= -.5 && y + (view.height - 1) * ratio >= -.5;
}

// A new pass can be better in the exposed margin and worse in the overlap.
// Keep the original grids until a dense equal-or-finer grid covers them.
void Raster.retain_preview(Raster &r, SampleImage &image, const Bounds &?clip) {
  for (int i = 0; i < r.preview_count; i++) {
    if (_contains(r.previews[i], image)) { image.close(); return; }
  }
  if (clip) _project_rect(r.camera, r.pixels, image, r, r.camera.place(image.camera, image.step, image.sparse), clip, false);
  int keep = 0;
  for (int i = 0; i < r.preview_count; i++) {
    if (_contains(image, r.previews[i])) r.previews[i].close();
    else r.previews[keep++] = r.previews[i];
  }
  memmove(r.previews + 1, r.previews, keep * sizeof image);
  r.previews[0] = image;
  image = (SampleImage){0};
  r.preview_count = keep + 1;
  // Bound retained previews independently of the three exact views. Keep a
  // single large grid at native resolution. Evict offscreen grids before visible ones.
  size_t bytes = 0;
  for (int i = 0; i < r.preview_count; i++) bytes += _preview_bytes(r.previews[i]);
  while (r.preview_count > 1 && (r.preview_count > MAX_PREVIEWS || bytes > 32 * 1024 * 1024)) {
    int worst = 0;
    bool visible = _on_screen(r.camera, r.previews[0].camera);
    for (int i = 1; i < r.preview_count; i++) {
      bool candidate_visible = _on_screen(r.camera, r.previews[i].camera);
      if ((!candidate_visible && visible) || (candidate_visible == visible &&
          _sample_size(r.camera, r.previews[i]) >= _sample_size(r.camera, r.previews[worst]))) {
        worst = i;
        visible = candidate_visible;
      }
    }
    bytes -= _preview_bytes(r.previews[worst]);
    r.previews[worst].close();
    r.preview_count--;
    memmove(r.previews + worst, r.previews + worst + 1, (r.preview_count - worst) * sizeof image);
  }
}

static size_t _preview_bytes(const SampleImage &image) {
  int step = image.step;
  return (size_t)((image.camera.width + step - 1) / step) * ((image.camera.height + step - 1) / step) *
         (sizeof(float) + sizeof(cui_color) + (image.keys ? sizeof(uint16_t) : 0));
}

// A dense grid supplies the entire overlap. Visit lower-resolution sources
// only in the four exposed rectangles. Sparse samples need an underlay.
static void _paint_layers(Raster &r, SampleImage **layers, const LayerPlan &plan, int count,
                          Bounds clip, bool fresh, bool use_hidden) {
  if (clip.empty()) return;
  while (count) {
    int slot = plan.order[--count];
    if (plan.hidden[slot] && !use_hidden) continue;
    SampleImage *image = layers[slot];
    Placement place = plan.slots[slot];
    if (place.bounds.intersect(clip).empty()) continue;
    if (place.sparse) {
      _paint_layers(r, layers, plan, count, clip, fresh, use_hidden);
      _project_rect(r.camera, r.pixels, *image, r, place, clip, false);
      return;
    }
    Bounds box = _project_rect(r.camera, r.pixels, *image, r, place, clip, fresh);
    // If a software filter could not allocate its scratch space, the finer
    // grid did not cover this clip. Try its normally hidden underlays.
    if (box.empty()) { use_hidden = true; continue; }
    if (!box.x && !box.y && box.right == r.camera.width && box.bottom == r.camera.height &&
        place.spacing <= 4 * r.camera.scale) r.covered = true;
    _paint_layers(r, layers, plan, count, (Bounds){clip.x, clip.y, clip.right, box.y}, fresh, use_hidden);
    _paint_layers(r, layers, plan, count, (Bounds){clip.x, box.y, box.x, box.bottom}, fresh, use_hidden);
    _paint_layers(r, layers, plan, count, (Bounds){box.right, box.y, clip.right, box.bottom}, fresh, use_hidden);
    _paint_layers(r, layers, plan, count, (Bounds){clip.x, box.bottom, clip.right, clip.bottom}, fresh, use_hidden);
    return;
  }
}

int Raster.source_layers(Raster &r, SampleImage **layers, SampleImage &?origin) {
  SampleImage *base[] = {&r.backdrop, &r.surroundings, &r.margin, &r.detail_margin,
                         &r.history[2], &r.history[1], &r.history[0]};
  int count = 0;
  for (int i = 0; i < 7; i++) if (base[i].colors) layers[count++] = base[i];
  for (int i = r.preview_count - 1; i >= 0; i--) layers[count++] = &r.previews[i];
  if (origin && !r.step && r.pixels) layers[count++] = &origin;
  return count;
}

unsigned next_texture_id(void) {
  static unsigned texture_id;
  return ++texture_id;
}

typedef struct GpuProjectionPlan {
  SampleImage origin;
  MsetGpuLayer layers[MAX_LAYERS];
  float coefficients[MAX_LAYERS][MSET_GPU_PHASE_FLOATS];
} GpuProjectionPlan;

void GpuProjectionPlan.invalidate(GpuProjectionPlan &p) {
  free(p.origin.mips);
  p.origin = (SampleImage){0};
}

static bool _gpu_layer(SampleImage &image, const Placement &place, MsetGpuLayer &layer,
                       float *coefficients) {
  int w = (image.camera.width + image.step - 1) / image.step;
  int h = (image.camera.height + image.step - 1) / image.step;
  Sampling sampling = projection_sampling(place.ratio, image.step, w, h, image.sparse, true, true);
  if (sampling.width > 8) return false;
  const cui_color *pixels = image.colors;
  if (sampling.level) {
    if (!_build_mips(image, w, h)) return false;
    const cui_color *next = image.mips;
    for (int level = 0; level < sampling.level; level++) {
      w = (w + 1) / 2;
      h = (h + 1) / 2;
      pixels = next;
      next += (size_t)w * h;
    }
  }
  if (!image.texture_id) image.texture_id = next_texture_id();
  double x, y, scale;
  place.texture_transform(image.step, x, y, scale);
  if (sampling.phases)
    memcpy(coefficients, sampling.coefficients(), MSET_GPU_PHASE_FLOATS * sizeof(float));
  layer = (MsetGpuLayer){
    .rgba = pixels, .coefficients = coefficients, .identity = image.texture_id,
    .width = w, .height = h, .level = sampling.level,
    .left = place.bounds.x, .top = place.bounds.y,
    .right = place.bounds.right, .bottom = place.bounds.bottom,
    .x = x, .y = y, .scale = scale * (1u << sampling.level),
    .phases = sampling.phases, .sparse = image.sparse
  };
  return true;
}

int GpuProjectionPlan.prepare(GpuProjectionPlan &p, Raster &r, const Camera &view,
                              MsetGpuPlacement &position) {
  if (!r.pixels) return 0;
  if (!r.step && !r.texture_id) r.texture_id = next_texture_id();
  if (p.origin.texture_id != r.texture_id || p.origin.colors != r.pixels) {
    p.invalidate();
    p.origin = (SampleImage){r.camera, 1, r.samples, r.pixels, .texture_id = r.texture_id};
  }
  Placement origin = view.place(r.camera, 1, false);
  if (!origin.ratio) return 0;
  double x, y, scale;
  origin.texture_transform(1, x, y, scale);
  position = (MsetGpuPlacement){x, y, scale, false};

  SampleImage *images[MAX_LAYERS];
  int count = r.source_layers(images, p.origin);
  LayerPlan plan = {0};
  for (int i = 0; i < count; i++)
    plan.add(i, view.place(images[i]->camera, images[i]->step, images[i]->sparse));
  plan.select((Bounds){0, 0, view.width, view.height});
  if (!plan.covered) return 0;

  int visible = 0;
  for (int i = 0; i < plan.count; i++) {
    int slot = plan.order[i];
    if (plan.hidden[slot]) continue;
    MsetGpuLayer *layer = p.layers + visible;
    if (!_gpu_layer(*images[slot], plan.slots[slot], *layer, p.coefficients[visible])) return 0;
    if (!visible && !layer->sparse && images[slot]->step == 1 &&
        layer->scale == 1 && !layer->level && !layer->x && !layer->y)
      position.exact = true;
    visible++;
  }
  return visible;
}

static void _paint_sources(Raster &r, Bounds clip, bool fresh) {
  if (clip.empty()) return;
  SampleImage *layers[MAX_LAYERS];
  int count = r.source_layers(layers, NULL);
  LayerPlan plan = {0};
  for (int i = 0; i < count; i++) {
    SampleImage *image = layers[i];
    plan.add(i, r.camera.place(image.camera, image.step, image.sparse));
  }
  plan.select((Bounds){0, 0, r.camera.width, r.camera.height});
  _paint_layers(r, layers, plan, plan.count, clip, fresh, false);
}

void update_color_table(const MapSettings &s, const ColorRamp &ramp) {
  int n = FIRST_COLOR + ramp.count * SEGMENT_COLORS;
  ramp.indexed.base[1] = CUI_RGB(0);
  memcpy(ramp.indexed.adjusted, ramp.indexed.base, n * sizeof(cui_color));
  _adjust_colors(ramp.indexed.adjusted, n, s);
}

static void _recolor(Raster &r, const MapSettings &s, const ColorRamp &ramp, bool filter_only) {
  r.dirty = true;
  r.projected = false;
  r.motion.close();
  r.settings = s;
  r.ramp = ramp;
  r.surroundings.recolor(s, ramp, filter_only);
  r.backdrop.recolor(s, ramp, filter_only);
  _smooth_backdrop(r.backdrop);
  r.margin.recolor(s, ramp, filter_only);
  _smooth_backdrop(r.margin);
  r.detail_margin.recolor(s, ramp, filter_only);
  r.pending_margin.recolor(s, ramp, filter_only);
  for (int i = 0; i < 3; i++) r.history[i].recolor(s, ramp, filter_only);
  for (int i = 0; i < r.preview_count; i++) r.previews[i].recolor(s, ramp, filter_only);
  if (!r.samples) return;
  int count = r.camera.width * r.camera.height;
  if (!r.step && filter_only && r.keys) _map_colors(r.pixels, r.keys, count, ramp);
  else if (!r.step) _color_samples(r.pixels, r.samples, count, s, ramp, r.keys);
  else {
    for (int i = 0; i < count; i++) {
      if (r.spacing[i]) r.spacing[i] = 255;
      else if (filter_only && r.keys) r.pixels[i] = ramp.indexed.adjusted[r.keys[i]];
      else _color_samples(r.pixels + i, r.samples + i, 1, s, ramp, r.keys ? r.keys + i : NULL);
    }
    _paint_sources(r, (Bounds){0, 0, r.camera.width, r.camera.height}, false);
  }
}

void Raster.recolor(Raster &r, const MapSettings &s, const ColorRamp &ramp) {
  _recolor(r, s, ramp, false);
}

void Raster.adjust_filters(Raster &r, const MapSettings &s, const ColorRamp &ramp) {
  _recolor(r, s, ramp, ramp.indexed != NULL);
  r.visible = false; // Show a dial edit on the next frame, without a refinement fade.
}

// Keep up to three completed sample planes, newest first. The active frame is separate.
static void _remember(Raster &r) {
  if (r.step || !r.samples) return;
  size_t budget = 64 * 1024 * 1024;
  int slot = 0;
  SampleImage views[4] = {{r.camera, 1, r.samples, r.pixels}, r.history[0], r.history[1], r.history[2]};
  views[0].texture_id = r.texture_id;
  views[0].keys = r.keys;
  r.keys = NULL;
  r.samples = NULL;
  r.pixels = NULL;
  for (int i = 0; i < 4; i++) {
    size_t bytes = (size_t)views[i].camera.width * views[i].camera.height * (sizeof(float) + sizeof(cui_color));
    if (views[i].keys) bytes += (size_t)views[i].camera.width * views[i].camera.height * sizeof(uint16_t);
    if (views[i].samples) bytes += _mip_count(views[i].camera.width, views[i].camera.height) * sizeof(cui_color);
    if (views[i].samples && slot < 3 && bytes <= budget) {
      r.history[slot++] = views[i];
      budget -= bytes;
    } else views[i].close();
  }
  while (slot < 3) r.history[slot++] = (SampleImage){0};
}

bool Raster.set_view(Raster &r, Camera view, const MapSettings &s, const ColorRamp &ramp) {
  Camera old = r.camera;
  if (old.same_view(view)) return true;
  int w = view.width, h = view.height;
  size_t count = (size_t)w * h;
  if (w < 1 || h < 1 || count > INT32_MAX / 4) return false;
  int cols = (w + PREVIEW_STEP - 1) / PREVIEW_STEP, rows = (h + PREVIEW_STEP - 1) / PREVIEW_STEP;
  int tw = (w + TILE_WIDTH - 1) / TILE_WIDTH, th = (h + TILE_HEIGHT - 1) / TILE_HEIGHT;
  Raster next = {.camera = view, .settings = s, .ramp = ramp, .step = PREVIEW_STEP, .limit = PREVIEW_LIMIT,
                 .tile_count = tw * th, .generation = r.generation + 1};
  SampleImage *hit = NULL;
  for (int i = 0; i < 3; i++)
    if (r.history[i].samples && r.history[i].camera.same_view(view)) hit = &r.history[i];
  bool aligned = _aligned(old, view);
  // Unaligned motion has no exact overlap. Reuse the incomplete frame
  // after the new allocations succeed. Its samples stay invalid until accepted.
  bool reuse = !hit && r.step && !aligned && w == old.width && h == old.height;
  if (!reuse) {
    if (ramp.indexed && !hit) next.keys = calloc(count, sizeof *next.keys);
    if (!hit) next.pixels = calloc(count, sizeof *next.pixels);
    next.display = malloc(count * sizeof *next.display);
    if (!hit) next.samples = calloc(count, sizeof *next.samples);
    next.exact = calloc(count, 1);
    next.spacing = malloc(count);
    if (!next.spacing || !next.display || !next.exact || (!hit && (!next.samples || !next.pixels))) {
      next.close();
      return false;
    }
  }
  next.coarse = calloc((size_t)cols * rows, sizeof *next.coarse);
  next.tiles = calloc(next.tile_count, sizeof *next.tiles);
  if (!next.coarse || !next.tiles) {
    next.close();
    return false;
  }
  if (!hit && !r.backdrop.cover(view, s, ramp)) { next.close(); return false; }
  // Restore an exact hit directly. Only zooms and pans during an active
  // transition need an underlay. Project it before reusing the old display.
  if (!hit && old.width == w && old.height == h && r.motion.presented &&
      (!aligned || r.motion.active)) {
    next.motion = r.motion;
    r.motion = (MotionFade){0};
    _align_motion(next.motion, old, r.display, view);
  }
  if (reuse) {
    next.keys = r.keys; r.keys = NULL;
    next.samples = r.samples; r.samples = NULL;
    next.pixels = r.pixels; r.pixels = NULL;
    next.display = r.display; r.display = NULL;
    next.spacing = r.spacing; r.spacing = NULL;
    next.exact = r.exact; r.exact = NULL;
    memset(next.exact, 0, count);
  }
  if (hit) {
    next.texture_id = hit.texture_id;
    next.keys = hit.keys;
    next.samples = hit.samples;
    next.pixels = hit.colors;
    free(hit.mips);
    *hit = (SampleImage){0};
    memset(next.exact, 1, count);
    next.step = 0;
    memcpy(next.display, next.pixels, count * sizeof *next.display);
  }
  if (aligned) {
    memcpy(next.sample_sizes, r.sample_sizes, sizeof next.sample_sizes);
    next.size_count = r.size_count;
  }
  next.sample_sizes[255] = DBL_MAX;
  memset(next.spacing, hit ? 0 : 255, count);
  Bounds kept = {0};
  double dx = view.left - old.left, dy = view.top - old.top;
  if (next.step && aligned) {
    kept = (Bounds){(int)fmin(w, fmax(0, -dx)), (int)fmin(h, fmax(0, -dy)),
                    (int)fmin(w, fmax(0, old.width - dx)), (int)fmin(h, fmax(0, old.height - dy))};
    for (int y = kept.y; kept.right > kept.x && y < kept.bottom; y++) {
      size_t to = (size_t)y * w + kept.x, from = (size_t)(y + dy) * old.width + (size_t)(kept.x + dx);
      size_t n = kept.right - kept.x;
      if (next.keys && r.keys) memcpy(next.keys + to, r.keys + from, n * sizeof *r.keys);
      else if (!r.keys && next.keys) { free(next.keys); next.keys = NULL; }
      memcpy(next.samples + to, r.samples + from, n * sizeof *r.samples);
      memcpy(next.pixels + to, r.pixels + from, n * sizeof *r.pixels);
      memcpy(next.exact + to, r.exact + from, n);
      memcpy(next.spacing + to, r.spacing + from, n);
    }
  }
  next.visible = r.visible && next.step;
  next.last_frame = r.last_frame;
  next.dirty = true;
  next.projected = !next.step || !aligned || !r.fading;
  next.surroundings = r.surroundings; r.surroundings = (SampleImage){0};
  next.pending_surroundings = r.pending_surroundings; r.pending_surroundings = (SampleImage){0};
  next.surround_cursor = r.surround_cursor;
  next.surround_received = r.surround_received;
  next.surround_generation = r.surround_generation;
  next.motion_surroundings = r.motion_surroundings;
  next.detail_margin = r.detail_margin; r.detail_margin = (SampleImage){0};
  next.margin = r.margin; r.margin = (SampleImage){0};
  next.backdrop = r.backdrop;
  r.backdrop = (SampleImage){0};
  memcpy(next.previews, r.previews, r.preview_count * sizeof *r.previews);
  next.preview_count = r.preview_count;
  r.preview_count = 0;
  _remember(r);
  memcpy(next.history, r.history, sizeof r.history);
  memset(r.history, 0, sizeof r.history);
  if (next.step) {
    // The overlap already contains the best published source at these coordinates.
    _paint_sources(next, (Bounds){0, 0, w, kept.y}, true);
    _paint_sources(next, (Bounds){0, kept.y, kept.x, kept.bottom}, true);
    _paint_sources(next, (Bounds){kept.right, kept.y, w, kept.bottom}, true);
    _paint_sources(next, (Bounds){0, kept.bottom, w, h}, true);
    if (_covers_motion(next.surroundings, view)) next.covered = true;
    // Restrict every pass to the region that still lacks published exact pixels.
    Bounds work = {0, 0, w, h};
    if (kept.right > kept.x && kept.bottom > kept.y) {
      work = (Bounds){w, h, 0, 0};
      for (int y = 0; y < h; y++) {
        unsigned char *row = next.spacing + (size_t)y * w;
        int left = 0, right = w;
        while (left < w && !row[left]) left++;
        if (left == w) continue;
        while (!row[right - 1]) right--;
        if (left < work.x) work.x = left;
        if (right > work.right) work.right = right;
        if (y < work.y) work.y = y;
        work.bottom = y + 1;
      }
    }
    next.work = work;
    next.tile_count = 0;
    for (int y = work.y / TILE_HEIGHT * TILE_HEIGHT; y < work.bottom; y += TILE_HEIGHT)
      for (int x = work.x / TILE_WIDTH * TILE_WIDTH; x < work.right; x += TILE_WIDTH)
        next.tiles[next.tile_count++] = (Tile){x, y, 0};
    if (!next.tile_count) next.step = 0;
    memcpy(next.display, next.pixels, count * sizeof *next.display);
    if (r.fading && kept.right > kept.x) {
      for (int y = kept.y; y < kept.bottom; y++)
        memcpy(next.display + (size_t)y * w + kept.x,
               r.display + (size_t)(y + dy) * old.width + (size_t)(kept.x + dx),
               (size_t)(kept.right - kept.x) * sizeof *next.display);
    }
  }
  r.close();
  r = next;
  return true;
}

static int _compare_tiles(const void *first, const void *second) {
  const Tile *a = first, *b = second;
  return b.contrast - a.contrast;
}

static void _rank_tiles(Raster &r) {
  for (int i = 0; i < r.tile_count; i++) {
    Tile *t = r.tiles + i;
    for (int y = t.y; y < t.y + TILE_HEIGHT && y < r.camera.height; y += 2)
      for (int x = t.x + 2; x < t.x + TILE_WIDTH && x < r.camera.width; x += 2) {
        cui_color *p = r.pixels + (size_t)y * r.camera.width + x;
        int delta = abs(p.r - p[-2].r) + abs(p.g - p[-2].g) + abs(p.b - p[-2].b);
        if (delta > t.contrast) t.contrast = delta;
      }
  }
  qsort(r.tiles, r.tile_count, sizeof *r.tiles, _compare_tiles);
}

// Anchor each refinement grid to the complex plane. An integer pan then
// samples the same world coordinates in the overlap, including on reversal.
static int _grid_origin(double camera_edge, int step) {
  int remainder = (int)fmod(camera_edge, step);
  return remainder <= 0 ? -remainder : step - remainder;
}

// Publish a coarse grid only once its neighbors have arrived. Retain the
// independent grid so the next camera need not rescale a rescaled frame.
static void _publish_level(Raster &r) {
  int step = r.step, w = r.camera.width, h = r.camera.height;
  // Include one grid neighbor on each side for interpolation at the work boundary.
  int phase_x = _grid_origin(r.camera.left, step), phase_y = _grid_origin(r.camera.top, step);
  int x0 = phase_x + (int)fmax(0, ((r.work.x - phase_x) / step - 1) * step);
  int y0 = phase_y + (int)fmax(0, ((r.work.y - phase_y) / step - 1) * step);
  if (x0 >= w || y0 >= h) return;
  Camera region = r.camera;
  region.left += x0; region.top += y0;
  region.width = (int)fmin(w, r.work.right + 2 * step) - x0;
  region.height = (int)fmin(h, r.work.bottom + 2 * step) - y0;
  int cols = (region.width + step - 1) / step, rows = (region.height + step - 1) / step;
  size_t count = (size_t)cols * rows;
  SampleImage level = {.camera = region, .step = step};
  level.samples = malloc(count * sizeof *level.samples);
  level.colors = malloc(count * sizeof *level.colors);
  if (!level.samples || !level.colors) { level.close(); return; }
  bool has_sample = false;
  for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++) {
    int sx = x0 + x * step, sy = y0 + y * step;
    size_t i = (size_t)y * cols + x, at = (size_t)sy * w + sx;
    int pitch = (w + PREVIEW_STEP - 1) / PREVIEW_STEP;
    bool known = r.exact[at] || (r.limit == PREVIEW_LIMIT && r.coarse[sy / PREVIEW_STEP * pitch + sx / PREVIEW_STEP].at < 0);
    level.samples[i] = known ? r.samples[at] : NAN;
    has_sample |= known;
  }
  // A short pass can finish without resolving even one deep orbit. Keep
  // the preceding colored grid available to the next pan or wheel event.
  if (!has_sample) { level.close(); return; }
  level.recolor(r.settings, r.ramp, false);
  r.retain_preview(level, r.work);
}

// The displayed colors can lag the newest samples. Reproject the display
// during navigation, but never read it when deciding which samples are exact.
static bool _present_detail(Raster &r, double now, double duration) {
  if (!r.dirty && !r.fading) return false;
  if (r.projected) {
    // set_view already copied these colors to the display.
    r.projected = r.dirty = r.fading = false;
    if (r.limit == DETAIL_LIMIT || !r.step) r.visible = true;
    r.last_frame = now;
    return true;
  }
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

// Smoothstep weights keep the interpolation between its two endpoints. The
// separable reconstruction costs two source reads per horizontal output.
typedef struct MotionTap { int index, weight; } MotionTap;
static double _ease(double t) => t * t * (3 - 2 * t);

static MotionTap _motion_tap(double at, int size) {
  at = fmax(0, fmin(size - 1, at));
  int first = (int)fmin(size - 2, at);
  return (MotionTap){first, (int)(256 * _ease(at - first) + .5)};
}

// Most adjacent output pixels also have adjacent source pixels. Group each
// such run so the compiler can interpolate packed RGBA rows with SIMD.
typedef struct MotionRun { int x, end, from; } MotionRun;

static void _motion_row(cui_color *line, const cui_color *source, const uint16_t *weights,
                        const MotionRun *runs, int count) {
  for (int n = 0; n < count; n++) {
    MotionRun run = runs[n];
    unsigned char *restrict out = (unsigned char *)(line + run.x);
    const unsigned char *p = (const unsigned char *)(source + run.from);
    const uint16_t *w = weights + 4 * run.x;
    for (int i = 0; i < 4 * (run.end - run.x); i++) {
      uint16_t sum = p[i] * (256 - w[i]) + p[i + 4] * w[i] + 128;
      out[i] = sum >> 8;
    }
  }
}

static void _align_motion(MotionFade &m, const Camera &src, const cui_color *source_pixels, const Camera &view) {
  m.overlap = (Bounds){0};
  m.active = m.presented = false;
  double scale = view.scale / src.scale;
  double x0 = fma(view.left, scale, -src.left) + view.offset_x * scale - src.offset_x;
  double y0 = fma(view.top, scale, -src.top) + view.offset_y * scale - src.offset_y;
  if (!(scale > 0) || !isfinite(x0) || !isfinite(y0)) return;
  int w = view.width, h = view.height;
  int left = (int)fmin(w, fmax(0, ceil(-x0 / scale)));
  int right = (int)fmin(w, fmax(0, floor((src.width - 1 - x0) / scale) + 1));
  int top = (int)fmin(h, fmax(0, ceil(-y0 / scale)));
  int bottom = (int)fmin(h, fmax(0, floor((src.height - 1 - y0) / scale) + 1));
  if (left >= right || top >= bottom) return;
  size_t bytes = (size_t)w * h * sizeof *m.prior;
  if (!m.prior) m.prior = malloc(bytes);
  if (!m.output) m.output = malloc(bytes);
  if (!m.prior || !m.output) return;
  m.overlap = (Bounds){left, top, right, bottom};
  if (_aligned(src, view) && x0 == trunc(x0) && y0 == trunc(y0)) {
    for (int y = top; y < bottom; y++)
      memcpy(m.prior + (size_t)y*w + left, source_pixels + (size_t)(y+(int)y0)*w + (left+(int)x0),
             (right - left) * sizeof *m.prior);
    return;
  }
  MotionRun *runs = malloc((size_t)w * sizeof *runs);
  uint16_t *weights = malloc((size_t)4 * w * sizeof *weights);
  cui_color *lines = malloc((size_t)2 * w * sizeof *lines);
  defer free(runs);
  defer free(weights);
  defer free(lines);
  if (!runs || !weights || !lines) { m.overlap = (Bounds){0}; return; }
  int count = 0;
  for (int x = left; x < right; x++) {
    MotionTap tap = _motion_tap(x0 + x * scale, src.width);
    if (!count || tap.index != runs[count - 1].from + x - runs[count - 1].x)
      runs[count++] = (MotionRun){x, x, tap.index};
    runs[count - 1].end = x + 1;
    for (int c = 0; c < 4; c++) weights[4*x + c] = tap.weight;
  }
  int saved[2] = {-1, -1};
  for (int y = top; y < bottom; y++) {
    MotionTap v = _motion_tap(y0 + y * scale, src.height);
    for (int row = v.index; row <= v.index + 1; row++) {
      if (saved[row % 2] == row) continue;
      saved[row % 2] = row;
      const cui_color *source = source_pixels + (size_t)row * src.width;
      cui_color *line = lines + row % 2 * w;
      _motion_row(line, source, weights, runs, count);
    }
    const cui_color *a = lines + v.index % 2 * w + left;
    const cui_color *b = lines + (1 - v.index % 2) * w + left;
    _blend_span(m.prior + (size_t)y * w + left, b, a, a, right - left, v.weight, 0);
  }
}

const cui_color *Raster.shown(const Raster &r) => r.motion.active ? r.motion.output : r.display;

// Start the previous camera at 40% opacity and ease it out over 60 ms.
int motion_opacity(double elapsed) {
  double time = fmin(1, fmax(0, elapsed / .060));
  return (int)round(256 * .4 * (1 - _ease(time)));
}

bool Raster.present(Raster &r, double now, double duration) {
  bool changed = _present_detail(r, now, duration);
  bool was_active = r.motion.active;
  if (duration <= 0 || r.camera.width < 2 || r.camera.height < 2) {
    r.motion.close();
    return changed || was_active;
  }
  if (!r.motion.presented) {
    r.motion.started = now;
    r.motion.presented = true;
  }
  Bounds area = r.motion.overlap;
  int opacity = motion_opacity(now - r.motion.started);
  if (!changed && was_active && opacity == r.motion.opacity) return false;
  r.motion.opacity = opacity;
  r.motion.active = area.right > area.x && opacity > 0;
  if (r.motion.active) {
    int w = r.camera.width;
    if (area.x || area.right != w || area.y || area.bottom != r.camera.height)
      memcpy(r.motion.output, r.display, (size_t)w * r.camera.height * sizeof *r.motion.output);
    for (int y = area.y; y < area.bottom; y++) {
      size_t i = (size_t)y * w + area.x;
      _blend_span(r.motion.output + i, r.motion.prior + i, r.display + i, r.display + i, area.right - area.x, opacity, 0);
    }
  } else if (r.motion.prior || r.motion.output) {
    r.motion.close();
    r.motion.presented = true;
  }
  return changed || r.motion.active || was_active;
}

static void _advance(Raster &r) {
  if (r.tile < r.tile_count || r.outstanding) return;
  r.publication++;
  r.projected = false;
  if (r.step > 1) _publish_level(r);
  else {
    for (int y = r.work.y; y < r.work.bottom; y++) {
      size_t at = (size_t)y * r.camera.width + r.work.x;
      int width = r.work.right - r.work.x;
      _color_samples(r.pixels + at, r.samples + at, width, r.settings, r.ramp, r.keys ? r.keys + at : NULL);
      memset(r.spacing + at, 0, width);
    }
  }
  r.dirty = true;
  if (r.limit == PREVIEW_LIMIT) r.limit = DETAIL_LIMIT;
  else r.step /= 2;
  r.tile = r.cursor = 0;
  if (r.step == 1) _rank_tiles(r);
}

// Do not rebuild a margin for each small drag. Replace it when less than
// half its original padding remains on any side of the moving viewport.
static bool _margin_covers(const SampleImage &image, const Camera &view, int padding_divisor) {
  if (!image.samples || !_aligned(image.camera, view)) return false;
  double x = view.left - image.camera.left, y = view.top - image.camera.top;
  int pad_x = view.width / padding_divisor, pad_y = view.height / padding_divisor;
  return x >= pad_x && y >= pad_y && x + view.width + pad_x <= image.camera.width &&
         y + view.height + pad_y <= image.camera.height;
}

// First sample a wide margin at coarse spacing, then refine the nearer
// margin. Keep each finished grid until another finishes. Only the offscreen
// samples need worker time; the visible viewport is already exact.
static bool _take_margin(Raster &r, RenderJob &job) {
  if (!r.samples || r.camera.width < 8 || r.camera.height < 8) return false;
  if (!r.pending_margin.samples) {
    Camera c = r.camera;
    bool detail = _margin_covers(r.margin, c, 4);
    if (detail && _margin_covers(r.detail_margin, c, 8)) return false;
    int divisor = detail ? 4 : 2;
    int left = c.width / divisor, top = c.height / divisor;
    c.left -= left; c.top -= top;
    c.width += 2 * left; c.height += 2 * top;
    int step = detail ? 1 : 4;
    size_t limit = detail ? 4 * 1024 * 1024 : 512 * 1024;
    while ((size_t)((c.width + step - 1) / step) * ((c.height + step - 1) / step) > limit) step *= 2;
    size_t count = (size_t)((c.width + step - 1) / step) * ((c.height + step - 1) / step);
    r.pending_margin.camera = c;
    r.pending_margin.step = step;
    r.pending_margin.samples = calloc(count, sizeof *r.pending_margin.samples);
    r.pending_margin.colors = malloc(count * sizeof *r.pending_margin.colors);
    if (r.ramp.indexed) r.pending_margin.keys = calloc(count, sizeof *r.pending_margin.keys);
    if (!r.pending_margin.samples || !r.pending_margin.colors) { r.pending_margin.close(); return false; }
    r.margin_cursor = r.margin_received = 0;
  }
  Camera c = r.pending_margin.camera;
  int step = r.pending_margin.step, cols = (c.width + step - 1) / step;
  int left = (c.width - r.camera.width) / 2, top = (c.height - r.camera.height) / 2;
  while (_take_row(r.pending_margin, r.margin_cursor, r.generation, MARGIN_JOB, job)) {
    int x = job.x % cols * step, y = job.x / cols * step - top;
    // Keep the final packet on a worker even for a very short, wide image.
    if (y < 0 || y >= r.camera.height || r.margin_cursor == cols * ((c.height + step - 1) / step)) return true;
    if (x < left || x >= left + r.camera.width) {
      if (x < left) {
        int n = (int)fmin(job.count, (left - x + step - 1) / step);
        r.margin_cursor -= job.count - n;
        job.count = n;
      }
      return true;
    }
    int n = (int)fmin(job.count, (left + r.camera.width - x + step - 1) / step);
    size_t src = (size_t)y * r.camera.width + x - left;
    for (int i = 0; i < n; i++) {
      r.pending_margin.samples[job.x + i] = r.samples[src + i * step];
      r.pending_margin.colors[job.x + i] = r.pixels[src + i * step];
    }
    r.margin_cursor -= job.count - n;
    r.margin_received += n;
  }
  return false;
}

static int _surround_step(const Camera &c, int step, size_t limit) {
  while ((size_t)((c.width + step - 1) / step) * ((c.height + step - 1) / step) > limit) step *= 2;
  return step;
}

// Start visible samples first. Sample a wider grid alongside them and finish
// it at its original world coordinates even if wheel input changes the camera.
bool Raster.take_surroundings(Raster &r, RenderJob &job, Camera c, bool moving_out) {
  if (!r.pending_surroundings.samples) {
    if (!r.samples) return false;
    if (r.step && !r.points) return false;
    Camera src = r.surroundings.camera;
    if (r.surroundings.colors) {
      double ratio = c.scale / src.scale;
      // Keep a quarter viewport of padding across small drags and wheel ticks.
      if (moving_out && ratio < 1.5) return false;
      if (!moving_out && ratio >= .5 && _inside_grid(src, c, ratio, .25) &&
          r.surroundings.step == _surround_step(src, PREVIEW_STEP / 2, 262144)) return false;
    }
    c.left -= c.width; c.top -= c.height;
    c.width *= 3; c.height *= 3;
    // At cold start, publish a small grid before spending the larger budget.
    int step = !moving_out && r.surroundings.colors ? _surround_step(c, PREVIEW_STEP / 2, 262144)
                                     : _surround_step(c, PREVIEW_STEP * 2, 16384);
    size_t count = (size_t)((c.width + step - 1) / step) * ((c.height + step - 1) / step);
    r.pending_surroundings.samples = malloc(count * sizeof *r.pending_surroundings.samples);
    r.pending_surroundings.colors = malloc(count * sizeof *r.pending_surroundings.colors);
    if (!r.pending_surroundings.samples || !r.pending_surroundings.colors) { r.pending_surroundings.close(); return false; }
    r.pending_surroundings.camera = c;
    r.pending_surroundings.step = step;
    r.surround_cursor = r.surround_received = 0;
    r.surround_generation++;
    r.motion_surroundings = moving_out;
  }
  // Reserve most worker slots for the visible view, including on slow orbits.
  int batches = r.limit == PREVIEW_LIMIT ? 1 : 2;
  if (r.step && r.surround_cursor - r.surround_received >= batches * JOBS_PER_BATCH * BATCH) return false;
  return _take_row(r.pending_surroundings, r.surround_cursor, r.surround_generation, SURROUND_JOB, job);
}

bool Raster.next(Raster &r, RenderJob &j) {
  if (r.take_surroundings(j, r.camera, false)) return true;
  while (r.step) {
    if (r.tile == r.tile_count) {
      if (r.outstanding) return false;
      _advance(r);
      continue;
    }
    Tile t = r.tiles[r.tile];
    j.kind = VIEW_JOB;
    j.generation = r.generation;
    j.x = t.x; j.y = t.y; j.step = r.step; j.limit = r.limit; j.count = 0;
    j.left = r.camera.left + t.x + r.camera.offset_x;
    j.top = r.camera.top + t.y + r.camera.offset_y;
    j.scale = r.camera.scale;
    int columns = (TILE_WIDTH / r.step), rows = TILE_HEIGHT / r.step;
    int phase_x = r.step == 1 ? 0 : _grid_origin(r.camera.left, r.step);
    int phase_y = r.step == 1 ? 0 : _grid_origin(r.camera.top, r.step);
    while (r.cursor < rows * columns && j.count < BATCH) {
      int p = r.cursor++, dx = p % columns * r.step + phase_x, dy = p / columns * r.step + phase_y;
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
  return _take_margin(r, j);
}

bool Raster.accept(Raster &r, const RenderJob &j) {
  if (j.kind == SURROUND_JOB) {
    if (!r.pending_surroundings.samples || j.generation != r.surround_generation) return false;
    memcpy(r.pending_surroundings.samples + j.x, j.samples, j.count * sizeof(float));
    r.surround_received += j.count;
    Camera c = r.pending_surroundings.camera;
    int step = r.pending_surroundings.step;
    if (r.surround_received == ((c.width + step - 1) / step) * ((c.height + step - 1) / step)) {
      r.pending_surroundings.recolor(r.settings, r.ramp, false);
      if (r.motion_surroundings && r.surroundings.colors) r.retain_preview(r.surroundings, NULL);
      else r.surroundings.close();
      r.publication++;
      r.surroundings = r.pending_surroundings;
      r.pending_surroundings = (SampleImage){0};
      if (r.step) {
        r.surroundings.project(r.camera, r.pixels, r);
        r.dirty = true;
        r.projected = false;
      }
    }
    return true;
  }
  if (j.generation != r.generation) return false;
  if (j.kind == MARGIN_JOB) {
    memcpy(r.pending_margin.samples + j.x, j.samples, j.count * sizeof(float));
    _color_samples(r.pending_margin.colors + j.x, j.samples, j.count, r.settings, r.ramp, r.pending_margin.keys ? r.pending_margin.keys + j.x : NULL);
    r.margin_received += j.count;
    int step = r.pending_margin.step;
    if (r.margin_received == ((r.pending_margin.camera.width + step - 1) / step) * ((r.pending_margin.camera.height + step - 1) / step)) {
      bool wide = r.pending_margin.camera.width == r.camera.width + 2 * (r.camera.width / 2);
      SampleImage *finished = wide ? &r.margin : &r.detail_margin;
      if (wide) _smooth_backdrop(r.pending_margin);
      (*finished).close();
      r.publication++;
      *finished = r.pending_margin;
      r.pending_margin = (SampleImage){0};
    }
    return true;
  }
  for (int i = 0; i < j.count; i++) {
    int x = j.x + j.indices[i] % TILE_WIDTH, y = j.y + j.indices[i] / TILE_WIDTH;
    if (j.step == PREVIEW_STEP) {
      int pitch = (r.camera.width + PREVIEW_STEP - 1) / PREVIEW_STEP;
      r.coarse[y / PREVIEW_STEP * pitch + x / PREVIEW_STEP] = j.orbits[i];
      if (j.limit == PREVIEW_LIMIT && j.orbits[i].at > 0) continue;
    }
    size_t at = (size_t)y * r.camera.width + x;
    r.samples[at] = j.samples[i];
    if (j.limit == DETAIL_LIMIT) r.exact[(size_t)y * r.camera.width + x] = 1;
  }
  r.outstanding--;
  _advance(r);
  return true;
}

void Raster.batch(Raster &r) {
  RenderJob job;
  if (r.next(job)) { job.run(); r.accept(job); }
}

// Each host can send several small jobs together. Navigation cancels their
// effect through the generation on each job, even if the worker finishes later.
typedef struct RenderBatch { int count; RenderJob jobs[JOBS_PER_BATCH]; } RenderBatch;

bool Raster.take(Raster &r, RenderBatch &b) {
  b.count = 0;
  while (b.count < JOBS_PER_BATCH && r.next(b.jobs[b.count])) b.count++;
  return b.count > 0;
}

void RenderBatch.run(RenderBatch &b) {
  for (int i = 0; i < b.count; i++) b.jobs[i].run();
}

void Raster.receive(Raster &r, const RenderBatch &b) {
  for (int i = 0; i < b.count; i++) r.accept(b.jobs[i]);
}
