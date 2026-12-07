#ifdef MANDELBROT_WEB
#include <stdlib.h>
#include <math.h>

// The web host reads these eight unsigned values after each interaction.
typedef struct MapSettings {
  unsigned seed, rotation, stops, saturation, contrast, brightness, index, cycles;
} MapSettings;

typedef struct MapEntry {
  MapSettings values;
  struct MapEntry *previous, *next;
} MapEntry;

enum { DEFAULT_STOPS = 4, DEFAULT_CYCLES = 3 };
static MapEntry first = { .values = { .stops = DEFAULT_STOPS, .saturation = 100,
  .contrast = 100, .brightness = 100, .cycles = DEFAULT_CYCLES } };
static MapEntry *current = &first;

MapSettings *mandelbrot_footer_state(void) {
  return &current->values;
}

static unsigned pad_value(double position, unsigned low, unsigned high) {
  return low + (unsigned)round(fmin(1, fmax(0, position)) * (high - low));
}

void mandelbrot_footer_pad(int tone, double x, double y) {
  if (!isfinite(x) || !isfinite(y)) return;
  if (tone) {
    current->values.contrast = pad_value(x, 0, 200);
    current->values.brightness = pad_value(y, 0, 200);
  } else {
    current->values.stops = pad_value(x, 2, 24);
    current->values.saturation = pad_value(y, 0, 200);
  }
}

void mandelbrot_footer_rotate(int degrees) {
  current->values.rotation = (degrees % 360 + 360) % 360;
}

void mandelbrot_footer_step(int direction, unsigned seed) {
  if (direction < 0) {
    if (current->previous) current = current->previous;
    return;
  }
  if (!current->next) {
    MapEntry *entry = calloc(1, sizeof *entry);
    if (!entry) return;
    entry->values = current->values;
    entry->values.seed = seed;
    entry->values.index++;
    entry->previous = current;
    current->next = entry;
  }
  current = current->next;
}
#endif
