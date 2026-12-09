import "x2cui" with App, Ui;
#include "palette.x"
#include "../navigation.x"
#include "workers.x"
#include <stdio.h>
#include <stdlib.h>
#include "../footer-ui.x"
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
  bool dragging, inside, keyboard_controls;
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
  ui.box (dir: stack, width: fill, height: fill, pad: 0) {
    ui.canvas("fractal", fill, fill, _paint, &e, 0);
    footer_draw(ui, size, e.reveal, e.ramp);
  }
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

static bool _over_controls(Explorer &e) {
  float x = e.pointer.x, y = e.pointer.y;
  if (!e.density) return false;
  return footer_over_info(x, y) || footer_over_panel(x, y) ||
         y >= e.raster.camera.height / e.density - 22 - 34 * e.reveal;
}

static void _zoom_at(Explorer &e, double factor) {
  if (!e.raster.camera.width) return;
  Camera c = e.nav.camera(e.raster.camera.width, e.raster.camera.height);
  double x = e.pointer.x * e.density, y = e.pointer.y * e.density;
  e.nav.move(c, x, y, x, y, factor);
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
  switch (ev.kind) {
  case CUI_INPUT_MOUSE_MOVE: {
    e.keyboard_controls = false;
    if (e.dragging) {
      Camera c = e.nav.camera(e.raster.camera.width, e.raster.camera.height);
      e.nav.move(c, e.pointer.x * e.density, e.pointer.y * e.density,
                 ev.position.x * e.density, ev.position.y * e.density, 1);
    }
    e.pointer = ev.position;
    e.inside = true;
    break;
  }
  case CUI_INPUT_MOUSE_BUTTON:
    if (ev.button != CUI_MOUSE_LEFT) break;
    if (!ev.down) {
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
      e.nav.scroll(e.raster.camera.width, e.raster.camera.height, e.pointer.x * e.density,
                   e.pointer.y * e.density, fmax(-4, fmin(4, ev.delta.y * .25)));
      return true;
    }
    break;
  case CUI_INPUT_KEY:
    if (ev.down && ev.key == CUI_KEY_TAB) e.keyboard_controls = true;
    break;
  case CUI_INPUT_MOUSE_LEAVE:
    e.inside = false;
    break;
  case CUI_INPUT_FOCUS:
    if (!ev.focused) e.dragging = false;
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
