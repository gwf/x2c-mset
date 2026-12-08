// The browser worker and the native viewer call the same orbit and color kernels.
#include "../mandelbrot.x"
#include "../palettes.x"
#include "mac.h"
#include <float.h>
#include <stdlib.h>

enum { PREVIEW_STEP = 16, PREVIEW_LIMIT = 2048, DETAIL_LIMIT = 65536, BATCH = 64 };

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

typedef struct Raster {
  Camera camera;
  float *samples;
  unsigned char *exact;
  cui_color *pixels;
  MandelbrotOrbit *coarse;
  int step, x, y, limit;
} Raster;

void Raster.close(Raster &r) {
  free(r.pixels);
  free(r.exact);
  free(r.samples);
  free(r.coarse);
  r = (Raster){0};
}

bool ColorRamp.generate(ColorRamp &c, const MapSettings &s) {
  if (s.stops < 2 || s.stops > MAX_STOPS) return false;
  if (!mset_palette(s.seed, s.stops, s.contrast, (unsigned char *)c.colors, c.positions)) return false;
  c.count = s.stops;
  return true;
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

void Raster.recolor(Raster &r, const MapSettings &s, const ColorRamp &ramp) {
  if (r.samples) _color_samples(r.pixels, r.samples, r.camera.width * r.camera.height, s, ramp);
}

bool Raster.set_view(Raster &r, Camera view) {
  Camera old = r.camera;
  if (old.same_view(view)) return true;
  int w = view.width, h = view.height;
  size_t count = (size_t)w * h;
  if (w < 1 || h < 1 || count > INT32_MAX / 4) return false;
  int cols = (w + PREVIEW_STEP - 1) / PREVIEW_STEP, rows = (h + PREVIEW_STEP - 1) / PREVIEW_STEP;
  Raster next = {.camera = view, .step = PREVIEW_STEP, .limit = PREVIEW_LIMIT};
  next.pixels = malloc(count * sizeof *next.pixels);
  next.samples = malloc(count * sizeof *next.samples);
  next.exact = calloc(count, 1);
  next.coarse = calloc((size_t)cols * rows, sizeof *next.coarse);
  if (!next.pixels || !next.samples || !next.exact || !next.coarse) {
    next.close();
    return false;
  }
  bool same_grid =
      old.scale == view.scale && old.offset_x == view.offset_x && old.offset_y == view.offset_y;
  for (int y = 0; y < h; y++) {
    double sy = same_grid   ? view.top - old.top + y
                : old.scale ? ((view.top + y + view.offset_y) * view.scale) / old.scale - old.top
                            : -1;
    for (int x = 0; x < w; x++) {
      size_t i = (size_t)y * w + x;
      double sx = same_grid ? view.left - old.left + x
                  : old.scale
                      ? ((view.left + x + view.offset_x) * view.scale) / old.scale - old.left
                      : -1;
      if (sx >= 0 && sx < old.width && sy >= 0 && sy < old.height) {
        size_t j = (size_t)(int)sy * old.width + (int)sx;
        next.pixels[i] = r.pixels[j];
        next.samples[i] = r.samples[j];
        next.exact[i] = same_grid && r.exact[j];
      } else {
        next.pixels[i] = CUI_RGB(0);
        next.samples[i] = -1;
      }
    }
  }
  r.close();
  r = next;
  return true;
}

// A batch fits between input polls even at deep zoom. Only the coarse preview
// keeps orbit records. The final pass visits the still-missing samples.
void Raster.batch(Raster &r, const MapSettings &s, const ColorRamp &ramp) {
  Camera c = r.camera;
  int step = r.step;
  if (!step) return;
  int count = fmin(BATCH, (c.width - r.x + step - 1) / step);
  size_t start = (size_t)r.y * c.width + r.x;
  float samples[BATCH];
  unsigned short missing[BATCH];
  cui_color colors[BATCH];
  if (step == PREVIEW_STEP) {
    int cols = (c.width + step - 1) / step;
    MandelbrotOrbit *orbits = r.coarse + (size_t)(r.y / step) * cols + r.x / step;
    mandelbrot_checkpoint_region(samples, orbits, NULL, count, c.left + r.x + c.offset_x,
                                 c.top + r.y + c.offset_y, c.scale, step, count, 1, r.limit);
  } else {
    int n = 0;
    for (int i = 0; i < count; i++)
      if (!r.exact[start + i * step]) missing[n++] = i * step;
    float values[BATCH];
    if (n)
      mandelbrot_selected_region(values, missing, n, c.left + r.x + c.offset_x,
                                 c.top + r.y + c.offset_y, c.scale, count * step, DETAIL_LIMIT);
    for (int i = 0, j = 0; i < count; i++)
      samples[i] = r.exact[start + i * step] ? r.samples[start + i * step] : values[j++];
  }
  _color_samples(colors, samples, count, s, ramp);
  for (int i = 0; i < count; i++) {
    int x = r.x + i * step;
    for (int dy = 0; dy < step && r.y + dy < c.height; dy++) {
      size_t row = (size_t)(r.y + dy) * c.width + x;
      for (int dx = 0; dx < step && x + dx < c.width; dx++) {
        if (r.exact[row + dx]) continue;
        r.samples[row + dx] = samples[i];
        r.pixels[row + dx] = colors[i];
      }
    }
    if (r.limit == DETAIL_LIMIT) r.exact[start + i * step] = 1;
  }
  r.x += count * step;
  if (r.x < c.width) return;
  r.x = 0;
  r.y += step;
  if (r.y < c.height) return;
  r.y = 0;
  if (r.limit == PREVIEW_LIMIT)
    r.limit = DETAIL_LIMIT;
  else
    r.step = step == 1 ? 0 : step / 4;
}
