#include "palettes.x"
#include <stdlib.h>

typedef struct MapEntry {
  MapSettings values;
  struct MapEntry *previous, *next;
} MapEntry;

static MapEntry first = { .values = { .seed = DEFAULT_SEED, .rotation = DEFAULT_ROTATION, .stops = DEFAULT_STOPS, .cycles = DEFAULT_CYCLES,
  .saturation = DEFAULT_SATURATION, .contrast = DEFAULT_CONTRAST, .brightness = DEFAULT_BRIGHTNESS } };
static MapEntry *current = &first;

MapSettings *mandelbrot_footer_state(void) {
  return &current.values;
}

void mandelbrot_footer_rotate(int degrees) {
  current.values.rotation = (degrees % 360 + 360) % 360;
}

void mandelbrot_footer_step(int direction, unsigned seed) {
  if (direction < 0) {
    if (current.previous) current = current.previous;
    return;
  }
  if (!current.next) {
    MapEntry *entry = calloc(1, sizeof *entry);
    if (!entry) return;
    entry.values = current.values;
    entry.values.seed = seed;
    entry.values.index++;
    entry.previous = current;
    current.next = entry;
  }
  current = current.next;
}
