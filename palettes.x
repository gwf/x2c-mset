import "x2cui" with Ui;
#include <math.h>
#include <string.h>

// The browser reads these eight unsigned values when it saves or restores a palette.
typedef struct MapSettings {
  unsigned seed, rotation, stops, saturation, contrast, brightness, index, cycles;
} MapSettings;

#include "builds/palette-defaults.x"
enum { MAX_STOPS = 24 };

// Along one palette segment every RGB channel changes monotonically. Each
// distinct rounded color therefore has a distinct Manhattan distance from
// the first stop (0..765). Two reserved entries represent black and a hole.
enum { SEGMENT_COLORS = 3 * 255 + 1, FIRST_COLOR = 2 };
typedef struct IndexedPalette {
  cui_color base[FIRST_COLOR + MAX_STOPS * SEGMENT_COLORS];
  cui_color adjusted[((FIRST_COLOR + MAX_STOPS * SEGMENT_COLORS + 255) / 256) * 256];
} IndexedPalette;

typedef struct ColorRamp {
  cui_color colors[MAX_STOPS];
  float positions[MAX_STOPS];
  int count;
  IndexedPalette *indexed;
} ColorRamp;

const double PALETTE_CYCLES_PER_OCTAVE = 0.125;

static cui_color _mix_color(cui_color a, cui_color b, double weight) {
  return (cui_color){
    (unsigned char)(a.r + weight * (b.r - a.r) + 0.5),
    (unsigned char)(a.g + weight * (b.g - a.g) + 0.5),
    (unsigned char)(a.b + weight * (b.b - a.b) + 0.5), 255
  };
}

void ColorRamp.colorize(const ColorRamp &ramp, cui_color *pixels, const float *escapes,
                       size_t count, const MapSettings &settings, uint16_t *keys) {
  float phase = ((360 - settings.rotation) % 360) / 360.f;
  for (size_t i = 0; i < count; i++) {
    float escape = escapes[i];
    if (escape < 0) {
      pixels[i] = CUI_RGB(0);
      if (keys) keys[i] = 1;
      continue;
    }
    double tone = PALETTE_CYCLES_PER_OCTAVE * log2(1 + escape);
    // Stretch the exterior colors near the boundary.
    if (tone < 0.42) {
      double taper = fmin(1.0, (0.42 - tone) / (0.42 - 0.14));
      tone = fmax(0.0, tone - 0.14 * taper * taper);
    }
    double index = tone * settings.cycles + phase;
    double cycle = index - floor(index);
    int lo = 0, hi = ramp.count;
    while (hi - lo > 1) {
      int mid = (lo + hi) / 2;
      if (cycle < ramp.positions[mid]) hi = mid;
      else lo = mid;
    }
    double end = hi == ramp.count ? 1 : ramp.positions[hi];
    double weight = (cycle - ramp.positions[lo]) / (end - ramp.positions[lo]);
    cui_color a = ramp.colors[lo];
    cui_color c = _mix_color(a, ramp.colors[hi == ramp.count ? 0 : hi], weight);
    pixels[i] = c;
    if (keys) {
      int distance = abs(c.r - a.r) + abs(c.g - a.g) + abs(c.b - a.b);
      int key = FIRST_COLOR + lo * SEGMENT_COLORS + distance;
      keys[i] = key;
      ramp.indexed.base[key] = c;
    }
  }
}

bool MapSettings.same_keys(const MapSettings &s, const MapSettings &other) =>
  s.seed == other.seed && s.rotation == other.rotation &&
  s.stops == other.stops && s.cycles == other.cycles && s.contrast == other.contrast;

int ColorRamp.index_rows(const ColorRamp &ramp) =>
  (FIRST_COLOR + ramp.count * SEGMENT_COLORS + 255) / 256;

inline void palette_adjust_colors(cui_color *pixels, int count, const MapSettings &s) {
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

void ColorRamp.adjust_index(const ColorRamp &ramp, const MapSettings &s) {
  int n = FIRST_COLOR + ramp.count * SEGMENT_COLORS;
  ramp.indexed.base[1] = CUI_RGB(0);
  memcpy(ramp.indexed.adjusted, ramp.indexed.base, n * sizeof(cui_color));
  palette_adjust_colors(ramp.indexed.adjusted, n, s);
}
