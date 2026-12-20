#include "palettes.x"
#include <stdlib.h>
#include "random.x"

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

void mandelbrot_footer_step(int direction) {
  if (direction < 0) {
    if (current.previous) current = current.previous;
    return;
  }
  if (!current.next) {
    MapEntry *entry = calloc(1, sizeof *entry);
    if (!entry) return;
    entry.values = current.values;
    Random.secure_fill(&entry.values.seed, sizeof entry.values.seed);
    entry.values.index++;
    entry.previous = current;
    current.next = entry;
  }
  current = current.next;
}

const MapEntry *mandelbrot_footer_entry(void) => current;

void clear_history_after(MapEntry *entry) {
  while (entry.next) {
    MapEntry *old = entry.next;
    entry.next = old.next;
    free(old);
  }
}

// Transfer the validated list into the footer, retaining its static first entry.
void mandelbrot_footer_restore(MapEntry *head, MapEntry *selected) {
  clear_history_after(&first);
  first = *head;
  head.next = NULL;
  if (first.next) first.next.previous = &first;
  current = selected == head ? &first : selected;
}
