#include "render.x"

typedef struct Navigation {
  double real, imaginary, zoom;
  double deep_real, deep_imaginary, deep_zoom;
  double flight_started, flight_from, flight_to, flight_x, flight_y, flight_end_x, flight_end_y;
} Navigation;

Navigation home_navigation(void) => (Navigation){.real = -.5, .zoom = 1, .deep_real = -.5, .deep_zoom = 1};

Camera Navigation.camera(Navigation &e, int w, int h) {
  double home = home_scale(w, h);
  Camera next = centered_camera(w, h, e.real, e.imaginary, home / e.zoom);
  e.zoom = home / next.scale;
  e.real = (next.left + w * .5) * next.scale;
  e.imaginary = -(next.top + h * .5) * next.scale;
  if (e.zoom > 1 && e.zoom >= e.deep_zoom && !e.flight_to) {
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
  e.flight_to = 0;
}

void Navigation.fly(Navigation &e, double now) {
  bool outward = e.zoom > 1;
  e.flight_to = outward ? 1 : e.deep_zoom;
  e.flight_from = e.zoom;
  e.flight_started = now;
  e.flight_x = e.real;
  e.flight_y = e.imaginary;
  e.flight_end_x = outward ? -.5 : e.deep_real;
  e.flight_end_y = outward ? 0 : e.deep_imaginary;
  if (e.flight_to == e.flight_from) e.flight_to = 0;
}

void Navigation.advance(Navigation &e, double now) {
  if (!e.flight_to) return;
  double duration = fmax(.25, fabs(log2(e.flight_to / e.flight_from)) * .18);
  double t = fmin(1, (now - e.flight_started) / duration);
  t = t * t * (3 - 2 * t);
  e.zoom = e.flight_from * pow(e.flight_to / e.flight_from, t);
  double u = (1 / e.zoom - 1 / e.flight_from) / (1 / e.flight_to - 1 / e.flight_from);
  e.real = e.flight_x + (e.flight_end_x - e.flight_x) * u;
  e.imaginary = e.flight_y + (e.flight_end_y - e.flight_y) * u;
  if (t >= 1) e.flight_to = 0;
}

void Navigation.depth(Navigation &e, double fraction, double max_zoom) {
  double zoom = pow(max_zoom, fraction);
  double t = e.deep_zoom > 1 ? fmin(1, (1 - 1 / zoom) / (1 - 1 / e.deep_zoom)) : 1;
  e.seek(-.5 + (e.deep_real + .5) * t, e.deep_imaginary * t, zoom);
}

void Navigation.move(Navigation &e, const Camera &c, double from_x, double from_y,
                     double to_x, double to_y, double factor) {
  double zoom = fmin(DBL_MAX, fmax(1, e.zoom * factor));
  double scale = home_scale(c.width, c.height) / zoom;
  e.seek(e.real + (from_x - c.width * .5) * c.scale - (to_x - c.width * .5) * scale,
         e.imaginary - (from_y - c.height * .5) * c.scale + (to_y - c.height * .5) * scale, zoom);
}
