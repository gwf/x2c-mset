import "x2cui" with App, Ui;
#include "render.x"
#include <stdio.h>
#include <stdlib.h>
#include "../footer-ui.x"
#include "mac.h"
#include "time.x"

typedef struct Explorer {
  Raster raster;
  ColorRamp ramp;
  Ui ui;
  void *window;
  cui_texture texture;
  int texture_width, texture_height;
  bool upload, dragging, inside, keyboard_controls;
  cui_vec2 pointer, down;
  double last_click, last_input, reveal, density;
  double real, imaginary, zoom;
  double deep_real, deep_imaginary, deep_zoom;
  double flight_started, flight_from, flight_to, flight_x, flight_y, flight_end_x, flight_end_y;
} Explorer;

int main(void) {
  App app = auto App.open(title: "mset", width: 768, height: 512, min_width: 320, min_height: 240);
  app.set_title_visible(false);
  Ui ui = app.ui();
  ui.set_theme(CUI_THEME_DARK);
  Explorer viewer = {
    .ui = ui, .window = cui_app_native_window(app),
    .real = round(-.552269972639047 * 0x1p35) / 0x1p35,
    .imaginary = round(.472756529840722 * 0x1p35) / 0x1p35,
  };
  if (!_apply_palette(viewer)) return 1;
  void *pinch = mset_install_pinch(viewer.window, _pinch_at, &viewer);
  defer mset_remove_pinch(pinch);
  ui.set_input_hook(_viewer_input, &viewer);
  defer ui.set_input_hook(NULL, NULL);
  defer viewer.raster.close();
  defer ui.image_destroy(viewer.texture);

  while (app.frame()) {
    if (!_draw_frame(viewer)) return 1;
  }
  return 0;
}

static bool _draw_frame(Explorer &e) {
  double now = Time.monotonic().total_seconds();
  cui_vec2 size = e.ui.viewport_size();
  e.density = fmin(2, fmax(1, cui_dpi_scale(e.ui)));
  int w = lround(size.x * e.density), h = lround(size.y * e.density);
  if (w < 1 || h < 1) return true;

  double home = home_scale(w, h);
  if (!e.zoom) e.zoom = home * 0x1p35 * e.density;
  _advance_flight(e, now);
  if (!_update_camera(e, w, h, home)) return false;
  _sample_frame(e, now);
  if (e.upload && !_upload_texture(e)) return false;

  double max_zoom = fmin(DBL_MAX, home / centered_camera(w, h, e.deep_real, e.deep_imaginary, 0).scale);
  _draw_controls(e, size, max_zoom);
  unsigned events = footer_events();
  if (events && !_handle_controls(e, events, now, max_zoom)) return false;
  if (e.raster.step || e.upload || e.flight_to || events || (e.reveal > 0 && e.reveal < 1))
    cui_request_redraw(e.ui);
  return true;
}

static bool _update_camera(Explorer &e, int w, int h, double home) {
  Camera next = centered_camera(w, h, e.real, e.imaginary, home / e.zoom);
  if (!e.raster.camera.same_view(next)) {
    if (!e.raster.set_view(next)) {
      fprintf(stderr, "Could not allocate the view.\n");
      return false;
    }
    e.upload = true;
  }
  e.real = (next.left + w * .5) * next.scale;
  e.imaginary = -(next.top + h * .5) * next.scale;
  e.zoom = home / next.scale;
  if (e.zoom >= e.deep_zoom && !e.flight_to) {
    e.deep_zoom = e.zoom;
    e.deep_real = e.real;
    e.deep_imaginary = e.imaginary;
  }
  return true;
}

static void _sample_frame(Explorer &e, double now) {
  double deadline = Time.monotonic().total_seconds() + .007;
  MapSettings *settings = mandelbrot_footer_state();
  while (e.raster.step && (e.raster.limit == PREVIEW_LIMIT || now - e.last_input >= .1)) {
    e.raster.batch(*settings, e.ramp);
    e.upload = true;
    if (Time.monotonic().total_seconds() >= deadline) break;
  }
}

static bool _upload_texture(Explorer &e) {
  int w = e.raster.camera.width, h = e.raster.camera.height;
  if (!e.texture || w != e.texture_width || h != e.texture_height) {
    e.ui.image_destroy(e.texture);
    e.texture = e.ui.image_create(w, h, e.raster.pixels);
    if (!e.texture) {
      fprintf(stderr, "Could not allocate the display texture.\n");
      return false;
    }
    e.texture_width = w;
    e.texture_height = h;
  } else {
    cui_image_update(e.ui, e.texture, 0, 0, w, h, e.raster.pixels, w * 4);
  }
  e.upload = false;
  return true;
}

static void _draw_controls(Explorer &e, cui_vec2 size, double max_zoom) {
  Ui ui = e.ui;
  bool show = (e.inside && e.pointer.y >= size.y - 58) || (footer_popup() & PALETTE_OPEN) || e.keyboard_controls;
  double change = fmin(1, cui_delta_time(ui) / .16);
  e.reveal = show ? fmin(1, e.reveal + change) : fmax(0, e.reveal - change);
  footer_set_view(log(e.zoom) / log(max_zoom), mset_is_fullscreen(e.window), e.zoom <= 1);
  ui.box (dir: stack, width: fill, height: fill, pad: 0) {
    ui.canvas("fractal", fill, fill, _paint, &e, 0);
    footer_draw(ui, size, e.reveal, e.ramp);
  }
}

static bool _handle_controls(Explorer &e, unsigned events, double now, double max_zoom) {
  if (events & (1u << FULLSCREEN)) mset_fullscreen(e.window);
  if (events & (1u << HOME)) _start_flight(e, now);
  if (events & (1u << DEPTH)) {
    double zoom = pow(max_zoom, footer_depth());
    double t = e.deep_zoom > 1 ? fmin(1, (1 - 1 / zoom) / (1 - 1 / e.deep_zoom)) : 1;
    _seek(e, -.5 + (e.deep_real + .5) * t, e.deep_imaginary * t, zoom);
  }
  if (events & (1u << NEXT)) mandelbrot_footer_step(1, arc4random());
  if (events & (1u << PREVIOUS)) mandelbrot_footer_step(-1, 0);
  unsigned palette_events = (1u << NEXT) | (1u << PREVIOUS) | (1u << RAMP) | (1u << RESET_PALETTE);
  for (int id = STOPS; id <= BRIGHTNESS; id++) palette_events |= 1u << id;
  if (events & palette_events) {
    if (!_apply_palette(e)) return false;
    e.upload = true;
  }
  _share(e, events);
  return true;
}

static bool _apply_palette(Explorer &e) {
  MapSettings *settings = mandelbrot_footer_state();
  if (!e.ramp.generate(*settings)) {
    fprintf(stderr, "Could not generate the mset palette.\n");
    return false;
  }
  e.raster.recolor(*settings, e.ramp);
  return true;
}

static void _start_flight(Explorer &e, double now) {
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

static void _seek(Explorer &e, double real, double imaginary, double zoom) {
  if (!isfinite(real) || !isfinite(imaginary) || !isfinite(zoom)) return;
  e.real = real;
  e.imaginary = imaginary;
  e.zoom = fmax(1, zoom);
  e.last_input = Time.monotonic().total_seconds();
  e.flight_to = 0;
}

static bool _over_controls(Explorer &e) {
  float x = e.pointer.x, y = e.pointer.y;
  if (!e.density) return false;
  return footer_over_info(x, y) || footer_over_panel(x, y) ||
         y >= e.raster.camera.height / e.density - 22 - 34 * e.reveal;
}

static void _zoom_at(Explorer &e, double factor) {
  Camera c = e.raster.camera;
  if (!c.width) return;
  double next = fmin(DBL_MAX, fmax(1, e.zoom * factor));
  double shift = c.scale * (1 - e.zoom / next);
  _seek(e, e.real + (e.pointer.x * e.density - c.width * .5) * shift,
       e.imaginary - (e.pointer.y * e.density - c.height * .5) * shift, next);
}

static void _pinch_at(void *user, double x, double y, double factor) {
  Explorer *e = user;
  e.pointer = (cui_vec2){x, y};
  e.inside = true;
  if (e.density && !_over_controls(*e)) {
    _zoom_at(*e, factor);
    cui_request_redraw(e.ui);
  }
}

static bool _viewer_input(Ui ui, const cui_input_event *ev, void *user) {
  Explorer *e = user;
  switch (ev->kind) {
  case CUI_INPUT_MOUSE_MOVE: {
    e.keyboard_controls = false;
    if (e.dragging) {
      double scale = e.raster.camera.scale * e.density;
      _seek(*e, e.real - (ev->position.x - e.pointer.x) * scale,
           e.imaginary + (ev->position.y - e.pointer.y) * scale, e.zoom);
    }
    e.pointer = ev->position;
    e.inside = true;
    break;
  }
  case CUI_INPUT_MOUSE_BUTTON:
    if (ev->button != CUI_MOUSE_LEFT) break;
    if (!ev->down) {
      e.dragging = false;
      break;
    }
    if (e.inside && !_over_controls(*e)) {
      if (footer_popup() & PALETTE_OPEN) footer_adjust(ACCEPT_PALETTE, 0);
      double now = Time.monotonic().total_seconds();
      if (now - e.last_click < .35 &&
          hypot(e.pointer.x - e.down.x, e.pointer.y - e.down.y) < 5)
        _zoom_at(*e, 2);
      e.last_click = now;
      e.down = e.pointer;
      e.dragging = true;
    }
    break;
  case CUI_INPUT_SCROLL:
    if (e.inside && e.raster.camera.width && !_over_controls(*e)) {
      _zoom_at(*e, exp2(fmax(-4, fmin(4, ev->delta.y * .25))));
      return true;
    }
    break;
  case CUI_INPUT_KEY:
    if (ev->down && ev->key == CUI_KEY_TAB) e.keyboard_controls = true;
    break;
  case CUI_INPUT_MOUSE_LEAVE:
    e.inside = false;
    break;
  case CUI_INPUT_FOCUS:
    if (!ev->focused) e.dragging = false;
    break;
  default:
    break;
  }
  return false;
}

static void _paint(Ui ui, cui_rect rect, void *user) {
  Explorer *e = user;
  if (e.texture)
    cui_draw_image(ui, e.texture, rect, (cui_rect){0, 0, 1, 1}, CUI_CORNERS(0), CUI_RGB(0xffffff));
}

static void _share(Explorer &e, unsigned events) {
  MapSettings *s = mandelbrot_footer_state();
  char fragment[320];
  snprintf(fragment, sizeof fragment, "view=%.17g,%.17g,%.17g&palette=%u,%u,%u,%u,%u,%u,%u",
           e.real, e.imaginary, e.zoom, s.seed, s.rotation, s.stops, s.cycles, s.saturation,
           s.contrast, s.brightness);
  if (events & (1u << COPY_LINK)) mset_copy_view(fragment, false);
  if (events & (1u << COPY_EMBED)) mset_copy_view(fragment, true);
  if (events & (1u << POST_VIEW))
    mset_post(e.window, fragment, e.raster.pixels, e.raster.camera.width, e.raster.camera.height);
  if (events & (1u << DOWNLOAD_IMAGE))
    mset_save_image(e.raster.pixels, e.raster.camera.width, e.raster.camera.height);
  if (events & (1u << AUTHOR_LINK)) mset_open_url("https://flake.org");
  if (events & (1u << X2C_LINK)) mset_open_url("https://x2c-lang.dev");
}

static void _advance_flight(Explorer &e, double now) {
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
