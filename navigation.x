#include "render.x"

typedef struct WheelAnchor {
  double real, imaginary, zoom, x, y, octaves;
  int width, height;
} WheelAnchor;

typedef struct Navigation {
  WheelAnchor wheel;
  Camera gesture_origin;
  double real, imaginary, zoom;
  double deep_real, deep_imaginary, deep_zoom;
} Navigation;

Navigation home_navigation(void) => (Navigation){.real = -.5, .zoom = 1, .deep_real = -.5, .deep_zoom = 1};

Camera Navigation.camera(Navigation &e, int w, int h) {
  double home = home_scale(w, h);
  Camera next = centered_camera(w, h, e.real, e.imaginary, home / e.zoom);
  e.zoom = home / next.scale;
  e.real = (next.left + w * .5) * next.scale;
  e.imaginary = -(next.top + h * .5) * next.scale;
  if (e.zoom > 1 && e.zoom >= e.deep_zoom) {
    e.deep_zoom = e.zoom;
    e.deep_real = e.real;
    e.deep_imaginary = e.imaginary;
  }
  return next;
}

double Navigation.max_zoom(const Navigation &e, int w, int h) =>
  fmin(DBL_MAX, home_scale(w, h) / centered_camera(w, h, e.deep_real, e.deep_imaginary, 0).scale);

void Navigation.seek(Navigation &e, double real, double imaginary, double zoom) {
  if (!isfinite(real) || !isfinite(imaginary) || !isfinite(zoom)) return;
  e.real = real;
  e.imaginary = imaginary;
  e.zoom = fmax(1, zoom);
  e.wheel.zoom = 0;
}

bool Navigation.frame(Navigation &e, Raster &r, int w, int h, const MapSettings &s, const ColorRamp &ramp) =>
  r.set_view(e.camera(w, h), s, ramp);

void Navigation.depth(Navigation &e, double fraction, double max_zoom) {
  double zoom = pow(max_zoom, fraction);
  double t = e.deep_zoom > 1 ? fmin(1, (1 - 1 / zoom) / (1 - 1 / e.deep_zoom)) : 1;
  e.seek(-.5 + (e.deep_real + .5) * t, e.deep_imaginary * t, zoom);
}

void Navigation.move(Navigation &e, const Camera &c, double from_x, double from_y,
                     double to_x, double to_y, double factor) {
  double home = home_scale(c.width, c.height);
  double scale = fmax(home / DBL_MAX, fmin(home, c.scale / factor));
  double anchor_x = (c.left + from_x) * c.scale, anchor_y = -(c.top + from_y) * c.scale;
  e.seek(anchor_x + (c.width * .5 - to_x) * scale, anchor_y - (c.height * .5 - to_y) * scale,
         fmin(DBL_MAX, home / scale));
}

void Navigation.begin_move(Navigation &e, int width, int height) {
  e.gesture_origin = e.camera(width, height);
}

void Navigation.move_from_start(Navigation &e, double x, double y, double to_x, double to_y, double factor) {
  e.move(e.gesture_origin, x, y, to_x, to_y, factor);
}

// Resolve all wheel steps at one pointer position against the same camera.
// Reversing those steps recovers the original grid and its cached detail.
void Navigation.scroll(Navigation &e, int w, int h, double x, double y, double octaves) {
  WheelAnchor a = e.wheel;
  if (!a.zoom || a.width != w || a.height != h || a.x != x || a.y != y)
    a = (WheelAnchor){e.real, e.imaginary, e.zoom, x, y, 0, w, h};
  a.octaves += octaves;
  if (fabs(a.octaves) < 1e-12) {
    e.seek(a.real, a.imaginary, a.zoom);
    return;
  }
  double home = home_scale(w, h);
  double zoom = exp2(fmin(log2(DBL_MAX), fmax(0, log2(a.zoom) + a.octaves)));
  zoom = fmin(DBL_MAX, zoom);
  double shift = home / a.zoom - home / zoom;
  e.seek(a.real + (x - w * .5) * shift, a.imaginary - (y - h * .5) * shift, zoom);
  Camera snapped = centered_camera(w, h, e.real, e.imaginary, home / zoom);
  if (zoom > 1 && snapped.scale == home / zoom) e.wheel = a;
}
