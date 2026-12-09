#include "render.x"

typedef struct WheelAnchor {
  double real, imaginary, zoom, x, y, octaves;
  int width, height;
} WheelAnchor;

typedef struct Navigation {
  WheelAnchor wheel;
  double real, imaginary, zoom;
  double deep_real, deep_imaginary, deep_zoom;
  unsigned flight_id;
  int segment;
  double progress_time, prepare_started, prepare_cost;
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
  e.wheel.zoom = 0;
}

void Navigation.fly(Navigation &e, double now) {
  bool outward = e.zoom > 1;
  e.wheel.zoom = 0;
  e.flight_id++;
  e.segment = -1;
  e.progress_time = e.prepare_cost = 0;
  e.prepare_started = -1;
  e.flight_to = outward ? 1 : e.deep_zoom;
  e.flight_from = e.zoom;
  e.flight_started = now;
  e.flight_x = e.real;
  e.flight_y = e.imaginary;
  e.flight_end_x = outward ? -.5 : e.deep_real;
  e.flight_end_y = outward ? 0 : e.deep_imaginary;
  if (e.flight_to == e.flight_from) e.flight_to = 0;
}

static Camera _along(const Navigation &e, int w, int h, double t) {
  double zoom = e.flight_from * pow(e.flight_to / e.flight_from, t);
  double u = (1 / zoom - 1 / e.flight_from) / (1 / e.flight_to - 1 / e.flight_from);
  return centered_camera(w, h, e.flight_x + (e.flight_end_x - e.flight_x) * u,
                         e.flight_y + (e.flight_end_y - e.flight_y) * u, home_scale(w, h) / zoom);
}

bool Navigation.frame(Navigation &e, Raster &r, int w, int h, double now,
                      const MapSettings &s, const ColorRamp &ramp) {
  if (w != r.camera.width || h != r.camera.height) e.flight_to = 0;
  if (!e.flight_to) {
    if (r.flight.id) {
      if (r.flight.current.samples) r.retain_preview(r.flight.current, NULL);
      r.flight.close();
      r.dirty = true;
    }
    return r.set_view(e.camera(w, h), s, ramp);
  }

  FlightFrames *f = &r.flight;
  if (f->id != e.flight_id) {
    FlightFrames.close(*f);
    f->id = e.flight_id;
  }
  bool home = e.flight_to == 1;
  double octaves = fabs(log2(e.flight_to / e.flight_from));
  int segments = (int)ceil(octaves);
  double elapsed = fmax(0, now - e.flight_started);
  const double seconds_per_octave = .18;
  double duration = fmax(fmax(.25, octaves * seconds_per_octave), e.prepare_cost * segments * (home ? 2.4 : 1.8));
  double t = fmin(1, e.progress_time + elapsed / duration);
  e.flight_started = now;
  double progress = home ? t * (2 - t) : t * t * (3 - 2 * t);
  if (e.segment < segments - 1) {
    int next = e.segment + 1;
    if (!f->next.samples) {
      e.prepare_started = now;
      double wide = (next + (home ? 1 : 0)) / (double)segments;
      int step = home && (next == 0 || e.prepare_cost > seconds_per_octave) ? 4 : 2;
      if (!FlightFrames.prepare(*f, _along(e, w, h, wide), step)) return false;
    }
    bool ready = FlightFrames.ready(*f);
    if (e.prepare_started >= 0 && ready) {
      e.prepare_cost = fmax(now - e.prepare_started, e.prepare_cost * .8);
      e.prepare_started = -1;
    }
    if (home && next > 0 && !ready) {
      // Approach the edge of the prepared octave gradually if sampling is late.
      double previous = e.progress_time * (2 - e.progress_time);
      double room = fmax(0, next / (double)segments - previous);
      progress = fmin(progress, previous + room * -expm1(-2 * elapsed / seconds_per_octave));
    }
    if (progress * segments >= next) {
      if (ready) {
        f->current.close();
        f->current = f->next;
        f->next = (SampleImage){0};
        f->current.recolor(s, ramp);
        e.segment = next;
        progress = fmin(progress, (next + 1.) / segments);
      } else if (home && next == 0) {
        // Start from retained detail. Approach half an octave while the workers
        // sample the first wider view, without exposing a large coarse margin.
        double lead = -.5 * expm1(-4 * (now - e.prepare_started)) / segments;
        progress = fmin(progress, lead);
      } else return true;
    }
  }
  // Recover the outward clock from the distance actually shown. Waiting for
  // detail must not accumulate time and jump the camera when a preview arrives.
  e.progress_time = home ? progress / (1 + sqrt(1 - progress)) : t;
  Camera view = _along(e, w, h, progress);
  if (home && e.segment < 0 && !r.backdrop.cover(view, s, ramp)) return false;
  e.zoom = home_scale(w, h) / view.scale;
  e.real = (view.left + w * .5) * view.scale;
  e.imaginary = -(view.top + h * .5) * view.scale;
  r.paint_flight(view);
  if (progress == 1) {
    e.seek(e.flight_end_x, e.flight_end_y, e.flight_to);
    return e.frame(r, w, h, now, s, ramp);
  }
  return true;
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
