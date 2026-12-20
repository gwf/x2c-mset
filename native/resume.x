#include "../navigation.x"
#include "../footer.x"
#include <stdio.h>
#include <limits.h>

// Keep the restart argument below 64 KiB. Each palette takes at most 33 bytes.
// For longer histories keep the selected palette and its nearest neighbors.
enum { RESUME_SIZE = 65536, RESUME_MAPS = 1800 };
#define RESUME_PREFIX "--resume-view="

void save_view(const Navigation &nav, char *argument) {
  const MapEntry *head = mandelbrot_footer_entry(), *tail = head;
  unsigned selected = 0, count = 1;
  while (count < RESUME_MAPS && (head.previous || tail.next)) {
    if (head.previous) { head = head.previous; selected++; count++; }
    if (tail.next && count < RESUME_MAPS) { tail = tail.next; count++; }
  }
  int used = snprintf(argument, RESUME_SIZE, RESUME_PREFIX "%.17g,%.17g,%.17g,%.17g,%.17g,%.17g,%u,%u;",
                      nav.real, nav.imaginary, nav.zoom, nav.deep_real, nav.deep_imaginary, nav.deep_zoom,
                      selected, count);
  for (unsigned i = 0; i < count; i++, head = head.next) {
    MapSettings s = head.values;
    used += snprintf(argument + used, RESUME_SIZE - used, "%u,%u,%u,%u,%u,%u,%u;",
                     s.seed, s.rotation, s.stops, s.cycles, s.saturation, s.contrast, s.brightness);
  }
}

static bool _coordinate(const char **p, double &value) {
  char *end;
  value = strtod(*p, &end);
  if (end == *p || *end != ',' || !isfinite(value)) return false;
  *p = end + 1;
  return true;
}

// The widest home viewport spans at most four units per pixel.
static bool _camera(const char **p, double &real, double &imaginary, double &zoom) =>
  _coordinate(p, real) && fabs(real) <= 4.0 * INT_MAX &&
  _coordinate(p, imaginary) && fabs(imaginary) <= 4.0 * INT_MAX &&
  _coordinate(p, zoom) && zoom >= 1;

static bool _number(const char **p, unsigned &value, unsigned limit, char separator) {
  if (**p < '0' || **p > '9') return false;
  char *end;
  unsigned long long n = strtoull(*p, &end, 10);
  if (*end != separator || n > limit) return false;
  *p = end + 1;
  value = (unsigned)n;
  return true;
}

static bool _settings(const char **p, MapSettings &s) =>
  _number(p, s.seed, UINT_MAX, ',') && _number(p, s.rotation, 359, ',') &&
  _number(p, s.stops, MAX_STOPS, ',') && s.stops >= 2 &&
  _number(p, s.cycles, 10, ',') && s.cycles >= 1 &&
  _number(p, s.saturation, 200, ',') && _number(p, s.contrast, 200, ',') &&
  _number(p, s.brightness, 200, ';');

bool resume_view(Navigation &nav, const char *argument) {
  size_t prefix = sizeof(RESUME_PREFIX) - 1;
  if (strncmp(argument, RESUME_PREFIX, prefix) || strlen(argument) >= RESUME_SIZE) return false;
  const char *p = argument + prefix;
  Navigation next = {0};
  unsigned selected, count;
  if (!_camera(&p, next.real, next.imaginary, next.zoom) ||
      !_camera(&p, next.deep_real, next.deep_imaginary, next.deep_zoom) ||
      !_number(&p, selected, RESUME_MAPS, ',') || !_number(&p, count, RESUME_MAPS, ';') ||
      selected >= count) return false;

  MapEntry head = {0};
  MapEntry *entry = &head, *chosen = &head;
  defer clear_history_after(&head);
  for (unsigned i = 0; i < count; i++) {
    if (i) {
      entry.next = calloc(1, sizeof *entry);
      if (!entry.next) return false;
      entry.next.previous = entry;
      entry = entry.next;
    }
    if (!_settings(&p, entry.values)) return false;
    entry.values.index = i;
    if (i == selected) chosen = entry;
  }
  if (*p) return false;
  mandelbrot_footer_restore(&head, chosen);
  nav = next;
  return true;
}
