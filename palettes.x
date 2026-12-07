import "x2cui" with Ui;
#include <math.h>

// The browser reads these eight unsigned values when it saves or restores a palette.
typedef struct MapSettings {
  unsigned seed, rotation, stops, saturation, contrast, brightness, index, cycles;
} MapSettings;

enum { DEFAULT_STOPS = 4, DEFAULT_CYCLES = 3, MAX_STOPS = 24 };

typedef struct ColorRamp {
  cui_color colors[MAX_STOPS];
  float positions[MAX_STOPS];
  int count;
} ColorRamp;

const double PALETTE_CYCLES_PER_OCTAVE = 0.125;

static cui_color _mix_color(cui_color a, cui_color b, double weight) {
  return (cui_color){
    (unsigned char)(a.r + weight * (b.r - a.r) + 0.5),
    (unsigned char)(a.g + weight * (b.g - a.g) + 0.5),
    (unsigned char)(a.b + weight * (b.b - a.b) + 0.5), 255
  };
}

void colorize_cyclic(cui_color *pixels, const float *escapes, size_t count,
                     const cui_color *map, const float *positions, int map_size, float phase,
                     double cycles_per_octave) {
  double repeats = cycles_per_octave / PALETTE_CYCLES_PER_OCTAVE;
  for (size_t i = 0; i < count; i++) {
    float escape = escapes[i];
    if (escape < 0) {
      pixels[i] = CUI_RGB(0);
      continue;
    }
    double tone = PALETTE_CYCLES_PER_OCTAVE * log2(1 + escape);
    // Stretch the exterior colors near the boundary.
    if (tone < 0.42) {
      double taper = fmin(1.0, (0.42 - tone) / (0.42 - 0.14));
      tone = fmax(0.0, tone - 0.14 * taper * taper);
    }
    double index = tone * repeats + phase;
    double cycle = index - floor(index);
    double sample = cycle * map_size;
    int lo = (int)sample;
    int hi = lo + 1;
    double weight = sample - lo;
    if (positions) {
      lo = 0;
      hi = map_size;
      while (hi - lo > 1) {
        int mid = (lo + hi) / 2;
        if (cycle < positions[mid]) hi = mid;
        else lo = mid;
      }
      double end = hi == map_size ? 1 : positions[hi];
      weight = (cycle - positions[lo]) / (end - positions[lo]);
    }
    pixels[i] = _mix_color(map[lo], map[hi == map_size ? 0 : hi], weight);
  }
}
