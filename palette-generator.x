// Build a closed color ramp from a seed so a saved view can reproduce its palette.
// Choose colors by their distance in OKLab. Retain their sRGB bytes for display.
#include "palettes.x"
#include <float.h>

enum { HUES = 12, CANDIDATES = 192 };
static const double _pi = 3.141592653589793;
typedef struct Triple { double x, y, z; } Triple;
typedef struct PaletteStop {
  cui_color rgb;
  Triple lab;
  float position;
  int min_count;
} PaletteStop;
typedef struct HueFamily { double hues[HUES], turn, chroma; } HueFamily;

static const HueFamily _families[] = {
  {{251, 312, 373, 438, 496, 547, 602, 660, 720, 783, 843, 910}, 720, .22},
  {{276, 244, 208, 175, 153, 111, 74, 39, 5, -23, -47, -67}, -360, .17},
  {{294, 323, 381, 412, 370, 399, 461, 523, 589, 651, 701, 682}, 360, .23}
};

static double _random_unit(uint32_t &state) {
  state = state * 1664525u + 1013904223u;
  return state / 4294967296.;
}

// Continue the unwrapped hue path across the seam before interpolating it.
static double _hue_at(const HueFamily &f, double tone) {
  double position = tone * HUES;
  int i = (int)position;
  double t = position - i;
  double a = i ? f.hues[i - 1] : f.hues[HUES - 1] - f.turn;
  double b = f.hues[i], c = f.hues[(i + 1) % HUES] + (i + 1 >= HUES ? f.turn : 0);
  double d = f.hues[(i + 2) % HUES] + (i + 2 >= HUES ? f.turn : 0);
  double left = (c - a) / 2, right = (d - b) / 2;
  return b + t * (left + t * (3 * (c - b) - 2 * left - right + t * (2 * (b - c) + left + right)));
}

static double _cube(double x) => x * x * x;

static Triple _linear_rgb(double lightness, double chroma, double cosine, double sine) {
  double a = chroma * cosine, b = chroma * sine;
  double l = _cube(lightness + .3963377774 * a + .2158037573 * b);
  double m = _cube(lightness - .1055613458 * a - .0638541728 * b);
  double s = _cube(lightness - .0894841775 * a - 1.2914855480 * b);
  return (Triple){4.0767416621 * l - 3.3077115913 * m + .2309699292 * s,
                  -1.2684380046 * l + 2.6097574011 * m - .3413193965 * s,
                  -.0041960863 * l - .7034186147 * m + 1.7076147010 * s};
}

static bool Triple.in_gamut(Triple rgb) =>
  rgb.x >= 0 && rgb.x <= 1 && rgb.y >= 0 && rgb.y <= 1 && rgb.z >= 0 && rgb.z <= 1;

static unsigned char _srgb_byte(double x) =>
  (unsigned char)floor(255 * (x <= .0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - .055) + .5);

static cui_color _display_rgb(double lightness, double chroma, double hue) {
  double radians = hue * _pi / 180, cosine = cos(radians), sine = sin(radians);
  Triple rgb = _linear_rgb(lightness, chroma, cosine, sine);
  if (!rgb.in_gamut()) {
    double low = 0, high = chroma;
    for (int i = 0; i < 12; i++) {
      double mid = (low + high) / 2;
      rgb = _linear_rgb(lightness, mid, cosine, sine);
      if (rgb.in_gamut()) low = mid;
      else high = mid;
    }
    rgb = _linear_rgb(lightness, low, cosine, sine);
  }
  return (cui_color){_srgb_byte(rgb.x), _srgb_byte(rgb.y), _srgb_byte(rgb.z), 255};
}

static double _linear_channel(double v) {
  v /= 255;
  return v <= .04045 ? v / 12.92 : pow((v + .055) / 1.055, 2.4);
}

// Refine the library estimate using the residual of its cube. Keep both
// round-off terms so native and Wasm round the result to the same double.
static double _cube_root(double x) {
  if (!x) return 0;
  double a = cbrt(x), square = a * a;
  double residual = fma(-square, a, x) - fma(a, a, -square) * a;
  return a + residual / (3 * square);
}

static Triple _oklab(double red, double green, double blue) {
  double r = _linear_channel(red), g = _linear_channel(green), b = _linear_channel(blue);
  double l = _cube_root(.4122214708 * r + .5363325363 * g + .0514459929 * b);
  double m = _cube_root(.2119034982 * r + .6806995451 * g + .1073969566 * b);
  double s = _cube_root(.0883024619 * r + .2817188376 * g + .6299787005 * b);
  return (Triple){.2104542553 * l + .793617785 * m - .0040720468 * s,
                  1.9779984951 * l - 2.428592205 * m + .4505937099 * s,
                  .0259040371 * l + .7827717662 * m - .808675766 * s};
}

static double Triple.distance(Triple a, Triple b) {
  double x = a.x - b.x, y = a.y - b.y, z = a.z - b.z;
  // Scale and compensate the sum in the same order used by browser share links.
  double scale = fmax(fabs(x), fmax(fabs(y), fabs(z)));
  if (!scale) return 0;
  x /= scale;
  y /= scale;
  z /= scale;
  double xx = x * x, yy = y * y, sum = xx + yy;
  return sqrt(sum + (z * z - ((sum - xx) - yy))) * scale;
}

static void _candidates(uint32_t &state, PaletteStop *out) {
  HueFamily f = _families[(int)(_random_unit(state) * 3)];
  for (int i = 0; i < HUES; i++) f.hues[i] += 54 * (_random_unit(state) - .5);
  double shift = 360 * _random_unit(state), phase = 2 * _pi * _random_unit(state);
  double swing = 48 * (_random_unit(state) - .5);
  double dark = .40 + .07 * _random_unit(state), bright = .78 + .07 * _random_unit(state);
  double gamma = .7 + .5 * _random_unit(state), saturation = .8 + .4 * _random_unit(state);
  for (int i = 0; i < CANDIDATES; i++) {
    double tone = (i + _random_unit(state)) / CANDIDATES, angle = 2 * _pi * tone;
    double hue = _hue_at(f, tone) + shift + swing * sin(2 * angle + phase) + 64 * (_random_unit(state) - .5);
    double light = pow(.5 - .5 * cos(angle + phase), gamma);
    double lightness = fmax(dark, fmin(bright, dark + (bright - dark) * light + .14 * (_random_unit(state) - .5)));
    double vividness = f.chroma * saturation * (1 - .55 * _cube(light)) * (.7 + .3 * _random_unit(state));
    cui_color rgb = _display_rgb(lightness, vividness, hue);
    out[i] = (PaletteStop){rgb, _oklab(rgb.r, rgb.g, rgb.b)};
  }
}

// Pick separated colors while keeping their nearest neighbor within reach.
static bool _select_colors(uint32_t &state, PaletteStop *chosen) {
  PaletteStop cloud[CANDIDATES];
  double nearest[CANDIDATES];
  _candidates(state, cloud);
  for (int i = 0; i < CANDIDATES; i++) nearest[i] = DBL_MAX;
  chosen[0] = cloud[0];
  for (int n = 1; n < MAX_STOPS; n++) {
    int best = -1;
    for (int i = 0; i < CANDIDATES; i++) {
      nearest[i] = fmin(nearest[i], chosen[n - 1].lab.distance(cloud[i].lab));
      if (nearest[i] >= .05 && nearest[i] <= .15 && (best < 0 || nearest[i] > nearest[best])) best = i;
    }
    if (best < 0) return false;
    chosen[n] = cloud[best];
  }
  return true;
}

typedef struct Tour { int stops[MAX_STOPS]; } Tour;
typedef struct Distances { double edge[MAX_STOPS][MAX_STOPS]; } Distances;
static double Tour.score(const Tour &tour, const Distances &dist) {
  double length = 0, longest = 0;
  for (int i = 0; i < MAX_STOPS; i++) {
    double edge = dist.edge[tour.stops[i]][tour.stops[(i + 1) % MAX_STOPS]];
    length += edge;
    longest = fmax(longest, edge);
  }
  return length + 2 * longest;
}

static void _order_tour(const PaletteStop *chosen, PaletteStop *out) {
  Distances dist;
  for (int i = 0; i < MAX_STOPS; i++) for (int j = 0; j < MAX_STOPS; j++)
    dist.edge[i][j] = chosen[i].lab.distance(chosen[j].lab);
  Tour best;
  double best_score = DBL_MAX;
  // Build a nearest-neighbor tour from each stop. Keep the first equal score:
  // reversing a tied tour also reverses the colors in a saved link.
  for (int start = 0; start < MAX_STOPS; start++) {
    bool used[MAX_STOPS] = {0};
    Tour tour = {{start}};
    used[start] = true;
    for (int n = 1; n < MAX_STOPS; n++) {
      int next = -1, last = tour.stops[n - 1];
      for (int i = 0; i < MAX_STOPS; i++)
        if (!used[i] && (next < 0 || dist.edge[last][i] < dist.edge[last][next])) next = i;
      used[next] = true;
      tour.stops[n] = next;
    }
    double score = tour.score(dist);
    if (score < best_score) {
      best_score = score;
      best = tour;
    }
  }
  // Score every reversal against the same tour before starting another sweep.
  bool improved;
  do {
    improved = false;
    Tour prior = best;
    for (int left = 1; left < MAX_STOPS - 1; left++) for (int right = left + 1; right < MAX_STOPS; right++) {
      Tour trial = prior;
      for (int i = left; i <= right; i++) trial.stops[i] = prior.stops[right - (i - left)];
      double score = trial.score(dist);
      if (score + 1e-9 < best_score) {
        best_score = score;
        best = trial;
        improved = true;
      }
    }
  } while (improved);
  int anchor = 0;
  while (best.stops[anchor] != 0) anchor++;
  for (int i = 0; i < MAX_STOPS; i++) out[i] = chosen[best.stops[(anchor + i) % MAX_STOPS]];
}

static void _simplify_tour(PaletteStop *stops) {
  double positions[MAX_STOPS], length = 0;
  int remaining[MAX_STOPS];
  for (int i = 0; i < MAX_STOPS; i++) {
    remaining[i] = i;
    positions[i] = length;
    length += stops[i].lab.distance(stops[(i + 1) % MAX_STOPS].lab);
  }
  for (int i = 0; i < MAX_STOPS; i++) stops[i].position = (float)(positions[i] / length);
  // Preserve the first stop at phase zero. Drop the least visible change first.
  for (int n = MAX_STOPS; n > 2; n--) {
    int best = 1;
    double best_score = DBL_MAX;
    for (int i = 1; i < n; i++) {
      PaletteStop left = stops[remaining[i - 1]], middle = stops[remaining[i]], right = stops[remaining[(i + 1) % n]];
      double end = i + 1 == n ? 1 : right.position;
      double t = ((double)middle.position - left.position) / (end - left.position);
      Triple blend = _oklab(left.rgb.r + t * (right.rgb.r - left.rgb.r), left.rgb.g + t * (right.rgb.g - left.rgb.g),
                            left.rgb.b + t * (right.rgb.b - left.rgb.b));
      double score = middle.lab.distance(blend) + .5 * left.lab.distance(right.lab);
      if (score < best_score) {
        best_score = score;
        best = i;
      }
    }
    stops[remaining[best]].min_count = n;
    for (int i = best; i < n - 1; i++) remaining[i] = remaining[i + 1];
  }
  stops[remaining[0]].min_count = stops[remaining[1]].min_count = 2;
}

static cui_color _contrast(const PaletteStop &stop, unsigned contrast) {
  if (contrast == 100) return stop.rgb;
  Triple lab = stop.lab;
  double gain = contrast / 100., tone = fmax(0, fmin(1, (lab.x - .36) / .53));
  double above = pow(tone, gain), below = pow(1 - tone, gain);
  return _display_rgb(.36 + .53 * above / (above + below), hypot(lab.y, lab.z), atan2(lab.z, lab.y) * 180 / _pi);
}

bool ColorRamp.generate(ColorRamp &ramp, const MapSettings &settings) {
  // Only seed changes require another tour. Dial changes reuse its stop order.
  static PaletteStop stops[MAX_STOPS];
  static uint32_t seed;
  static bool ready;
  if (settings.stops < 2 || settings.stops > MAX_STOPS) return false;
  if (!ready || seed != settings.seed) {
    uint32_t state = settings.seed;
    PaletteStop chosen[MAX_STOPS];
    // Try eight clouds from this seed, then the known palette from seed zero.
    for (int attempt = 0; ; attempt++) {
      if (attempt == 8) state = 0;
      if (_select_colors(state, chosen)) break;
      if (attempt == 8) return false;
    }
    _order_tour(chosen, stops);
    _simplify_tour(stops);
    seed = settings.seed;
    ready = true;
  }
  ramp.count = 0;
  for (int i = 0; i < MAX_STOPS; i++) {
    if (stops[i].min_count > settings.stops) continue;
    ramp.positions[ramp.count] = stops[i].position;
    ramp.colors[ramp.count++] = _contrast(stops[i], settings.contrast);
  }
  return true;
}
