import "x2cui" with App, Ui;
#include "palette.x"
#include "../navigation.x"
#include "workers.x"
#include <stdio.h>
#include <stdlib.h>
#include "../canvas.x"
#include "host.h"
#include "time.x"

typedef struct Explorer {
  Raster raster;
  NativeWorkers workers;
  ColorRamp ramp;
  Ui ui;
  void *window;
  cui_texture texture;
  int texture_width, texture_height;
  CanvasGesture gesture;
  bool inside, keyboard_controls;
  cui_vec2 pointer, down;
  double last_click, last_camera_change, last_zoom_change, reveal, density;
  Navigation nav;
} Explorer;

int main(void) {
  App app = auto App.open(title: "mset", width: 768, height: 512, min_width: 320, min_height: 240,
                          hidden: getenv("CUI_SCREENSHOT") != NULL);
  app.set_title_visible(false);
  Ui ui = app.ui();
  ui.set_theme(CUI_THEME_DARK);
  Explorer viewer = {
    .ui = ui, .window = cui_app_native_window(app),
    .nav = home_navigation(),
  };
  if (!_apply_palette(viewer)) return 1;
  void *pinch = mset_install_pinch(viewer.window, _pinch_at, &viewer);
  defer mset_remove_pinch(pinch);
  ui.set_input_hook(_viewer_input, &viewer);
  defer ui.set_input_hook(NULL, NULL);
  defer viewer.raster.close();
  defer viewer.workers.close();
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

  if (!e.workers.slots && !e.workers.open()) {
    fprintf(stderr, "Could not allocate refinement workers.\n");
    return false;
  }
  if (w != e.raster.camera.width || h != e.raster.camera.height) e.gesture.count = 0;
  unsigned generation = e.raster.generation;
  double scale = e.raster.camera.scale;
  if (!e.nav.frame(e.raster, w, h, *mandelbrot_footer_state(), e.ramp)) {
    fprintf(stderr, "Could not allocate the view.\n");
    return false;
  }
  if (scale && scale != e.raster.camera.scale) e.last_zoom_change = now;
  if (generation != e.raster.generation) e.last_camera_change = now;
  // Use the sampled view through a zoom burst. Resume refinement after the
  // same 50 ms pause used by the browser, or as soon as coverage runs out.
  double still = now - e.last_camera_change;
  if (!e.raster.covered || now - e.last_zoom_change >= .05)
    e.workers.frame(e.raster, still < 1.0 / 30 ? 0 : .005,
                    still < .05 ? MOTION_WORKERS : e.workers.capacity);
  if (e.raster.present(now, .5) && !_upload_texture(e)) return false;

  double max_zoom = e.nav.max_zoom(w, h);
  _draw_controls(e, size, max_zoom);
  unsigned events = footer_events();
  if (events && !_handle_controls(e, events, max_zoom)) return false;
  if (e.raster.motion.active || e.raster.fading || e.workers.active || e.raster.step || events || (e.reveal > 0 && e.reveal < 1))
    cui_request_redraw(e.ui);
  return true;
}

static bool _upload_texture(Explorer &e) {
  int w = e.raster.camera.width, h = e.raster.camera.height;
  if (!e.texture || w != e.texture_width || h != e.texture_height) {
    e.ui.image_destroy(e.texture);
    e.texture = e.ui.image_create(w, h, e.raster.shown());
    if (!e.texture) {
      fprintf(stderr, "Could not allocate the display texture.\n");
      return false;
    }
    e.texture_width = w;
    e.texture_height = h;
  } else {
    cui_image_update(e.ui, e.texture, 0, 0, w, h, e.raster.shown(), w * 4);
  }
  return true;
}

static void _draw_controls(Explorer &e, cui_vec2 size, double max_zoom) {
  Ui ui = e.ui;
  bool show = (e.inside && e.pointer.y >= size.y - 58) || (footer_popup() & PALETTE_OPEN) || e.keyboard_controls;
  double change = fmin(1, cui_delta_time(ui) / .16);
  e.reveal = show ? fmin(1, e.reveal + change) : fmax(0, e.reveal - change);
  footer_set_view(log(e.nav.zoom) / log(max_zoom), mset_is_fullscreen(e.window));
  viewer_canvas(ui, size, e.reveal, e.ramp, _paint, &e);
}

static bool _handle_controls(Explorer &e, unsigned events, double max_zoom) {
  if (events & (1u << FULLSCREEN)) mset_fullscreen(e.window);
  if (events & (1u << DEPTH)) e.nav.depth(footer_depth(), max_zoom);
  if (events & (1u << NEXT)) mandelbrot_footer_step(1, arc4random());
  if (events & (1u << PREVIOUS)) mandelbrot_footer_step(-1, 0);
  unsigned palette_events = (1u << NEXT) | (1u << PREVIOUS) | (1u << RAMP) | (1u << RESET_PALETTE);
  for (int id = STOPS; id <= BRIGHTNESS; id++) palette_events |= 1u << id;
  if (events & palette_events) {
    if (!_apply_palette(e)) return false;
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

static void _begin_move(Explorer &e) {
  e.nav.begin_move(e.raster.camera.width, e.raster.camera.height);
}

static void _apply_move(Explorer &e) {
  PlotMove m = e.gesture.move;
  e.nav.move_from_start(m.from.x, m.from.y, m.to.x, m.to.y, m.factor);
  cui_request_redraw(e.ui);
}

static void _pinch_at(void *user, double x, double y, double factor, bool begin, bool end) {
  Explorer *e = user;
  if (begin) e.gesture.release(-1);
  if (begin && !e.gesture.count &&
      e.gesture.press(e.ui, -1, x, y, e.raster.camera.width, e.raster.camera.height, true))
    _begin_move(*e);
  if ((!end || factor != 1) && e.gesture.track(-1, x, y, factor)) _apply_move(*e);
  if (end) e.gesture.release(-1);
}

static bool _viewer_input(Ui ui, const cui_input_event *ev, void *user) {
  Explorer *e = user;
  switch (ev.kind) {
  case CUI_INPUT_MOUSE_MOVE: {
    e.keyboard_controls = false;
    if (e.gesture.track(0, ev.position.x, ev.position.y, 1)) _apply_move(*e);
    e.pointer = ev.position;
    e.inside = true;
    break;
  }
  case CUI_INPUT_MOUSE_BUTTON:
    if (ev.button != CUI_MOUSE_LEFT) break;
    if (!ev.down) {
      if (e.gesture.release(0)) return true;
      break;
    }
    if (e.inside && !e.gesture.count && e.gesture.press(ui, 0, e.pointer.x, e.pointer.y,
        e.raster.camera.width, e.raster.camera.height, true)) {
      _begin_move(*e);
      double now = Time.monotonic().total_seconds();
      if (now - e.last_click < .35 && hypot(e.pointer.x - e.down.x, e.pointer.y - e.down.y) < 5) {
        PlotPoint p = e.gesture.origin;
        e.nav.move_from_start(p.x, p.y, p.x, p.y, 2);
        _begin_move(*e);
      }
      cui_request_redraw(ui);
      e.last_click = now;
      e.down = e.pointer;
      return true;
    }
    break;
  case CUI_INPUT_SCROLL: {
    WheelZoom zoom;
    Camera c = e.raster.camera;
    if (e.inside && zoom.route(ui, c.width, c.height, fmax(-4, fmin(4, ev.delta.y * .25)))) {
      e.nav.scroll(c.width, c.height, zoom.x, zoom.y, zoom.octaves);
      return true;
    }
    break;
  }
  case CUI_INPUT_KEY:
    if (ev.down && ev.key == CUI_KEY_TAB) e.keyboard_controls = true;
    break;
  case CUI_INPUT_MOUSE_LEAVE:
    e.inside = false;
    break;
  case CUI_INPUT_FOCUS:
    if (!ev.focused) e.gesture.count = 0;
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
           e.nav.zoom == 1 ? -.5 : e.nav.real, e.nav.zoom == 1 ? 0 : e.nav.imaginary, e.nav.zoom, s.seed, s.rotation, s.stops, s.cycles, s.saturation,
           s.contrast, s.brightness);
  if (events & (1u << COPY_LINK)) mset_copy_view(e.ui, fragment, false);
  if (events & (1u << COPY_EMBED)) mset_copy_view(e.ui, fragment, true);
  if (events & (1u << POST_VIEW))
    mset_post(e.window, fragment, e.raster.shown(), e.raster.camera.width, e.raster.camera.height);
  if (events & (1u << DOWNLOAD_IMAGE))
    mset_save_image(e.raster.shown(), e.raster.camera.width, e.raster.camera.height);
  if (events & (1u << AUTHOR_LINK)) mset_open_url("https://flake.org");
  if (events & (1u << REPO_LINK)) mset_open_url("https://github.com/gwf/x2c-mset");
  if (events & (1u << X2C_LINK)) mset_open_url("https://x2c-lang.dev");
}
