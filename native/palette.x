#include "../palettes.x"
#include "host.h"

bool ColorRamp.generate(ColorRamp &c, const MapSettings &s) {
  if (s.stops < 2 || s.stops > MAX_STOPS) return false;
  if (!mset_palette(s.seed, s.stops, s.contrast, (unsigned char *)c.colors, c.positions)) return false;
  c.count = s.stops;
  return true;
}
