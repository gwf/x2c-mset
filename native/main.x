import "x2cui" with App, AppMenu, Ui;
#include "../palette-generator.x"
#include "../navigation.x"
#include "workers.x"
#include <stdio.h>
#include <string.h>
#include "app-identity.h"
#include "app-update-dialog.x"
#include "app-crash-notice.x"
#include <stdlib.h>
#include "../canvas.x"
#include "host.h"
#include "time.x"
#ifdef MSET_GPU
#include "../gpu-projection.x"
#include "gpu-display-api.x"
#else
typedef struct GpuProjectionPlan GpuProjectionPlan;
typedef struct GpuDisplay *GpuDisplay;
#endif

typedef struct Explorer {
  Raster raster;
  NativeWorkers workers;
  AppMenu menu;
  AppUpdateDialog updates;
  AppCrashNotice crash;
  ColorRamp ramp;
  Ui ui;
  void *window;
  cui_texture texture;
  int texture_width, texture_height;
  CanvasGesture gesture;
  bool inside;
  cui_vec2 pointer, down;
  double last_click, last_camera_change, last_zoom_change, density;
  Navigation nav;
#ifdef MSET_GPU
  GpuProjectionPlan *projection;
  Camera zoom_origin;
  unsigned zoom_publication;
  GpuDisplay display;
  MapSettings palette;
  unsigned palette_revision, key_epoch;
  bool adjustment_pending;
#endif
} Explorer;

int main(int argc, char **argv) {
  if (argc == 2 && !strcmp(argv[1], "--version")) {
    printf("%s %s\n", APP_NAME, APP_VERSION);
    return 0;
  }
  auto App app = NULL;
  bool hidden = getenv("CUI_SCREENSHOT") != NULL;
#ifdef MSET_GPU
  IndexedPalette indexed = {0};
  GpuProjectionPlan projection = {0};
  GpuDisplay display = NULL;
  if (!hidden && getenv("MSET_GPU")) {
    app = _open(hidden, CUI_RENDERER_EXTERNAL);
    if (app) display = GpuDisplay.open(app);
    if (!display) {
      fprintf(stderr, "Could not start GPU rendering. Using the existing renderer.\n");
      app = app.close();
    }
  }
#endif
  if (!app) app = _open(hidden, CUI_RENDERER_AUTO);
  if (!app) return 1;
  app.set_title_visible(false);
  Ui ui = app.ui();
  ui.set_theme(CUI_THEME_DARK);
  auto AppMenu menu = AppMenu.open_with_updates(app, String.new(APP_NAME), String.new(APP_VERSION), false);
  menu.set_about(String.new(APP_BUILD), String.new(APP_AUTHOR),
    String.new(APP_HOMEPAGE), String.new(APP_BUILT_WITH));
  auto AppUpdateDialog updates = AppUpdateDialog.new(APP_ID, APP_SLUG, APP_HOMEPAGE, APP_VERSION, APP_BUILD, APP_COMMIT);
  auto AppCrashNotice crash = AppCrashNotice.new(String.new(APP_ID), String.new(APP_SLUG),
    String.new(APP_NAME), String.new(APP_SUPPORT));
  Explorer viewer = {
    .menu = menu, .updates = updates, .crash = crash,
    .ui = ui, .window = cui_app_native_window(app),
    .nav = home_navigation(),
  };
#ifdef MSET_GPU
  viewer.display = display;
  if (display) {
    viewer.ramp.indexed = &indexed;
    viewer.projection = &projection;
  }
#endif
  if (!_apply_palette(viewer)) return 1;
  void *pinch = mset_install_pinch(viewer.window, _pinch_at, &viewer);
  defer mset_remove_pinch(pinch);
  ui.set_input_hook(_viewer_input, &viewer);
  defer ui.set_input_hook(NULL, NULL);
  defer viewer.raster.close();
  defer viewer.workers.close();
  defer ui.image_destroy(viewer.texture);
  defer _close_projection(viewer);

  while (menu.frame()) {
    menu.draw();
    crash.draw(ui);
    if (!_draw_frame(viewer)) return 1;
    updates.draw(menu, ui);
  }
  return 0;
}

static App _open(bool hidden, cui_renderer_kind renderer) =>
  App.open(title: APP_NAME, app_id: APP_ID, width: 768, height: 512, min_width: 320, min_height: 240,
           hidden: hidden, renderer: renderer);

static void _close_projection(Explorer &e) {
#ifdef MSET_GPU
  if (e.projection) (*e.projection).invalidate();
#else
  (void)e;
#endif
}

static bool _draw_frame(Explorer &e) {
  double now = Time.monotonic().total_seconds();
  cui_vec2 size = e.ui.viewport_size();
  e.density = fmin(2, fmax(1, cui_dpi_scale(e.ui)));
  cui_rect plot = cui_get_rect(e.ui, cui_make_id(e.ui, "fractal"));
  int w = lround(size.x * e.density), h = lround((size.y - plot.y) * e.density);
  if (w < 1 || h < 1) return true;

  if (!e.workers.slots && !e.workers.open()) {
    fprintf(stderr, "Could not allocate refinement workers.\n");
    return false;
  }
  if (w != e.raster.camera.width || h != e.raster.camera.height) e.gesture.count = 0;
  unsigned generation = e.raster.generation;
  double scale = e.raster.camera.scale;
  Camera camera = e.nav.camera(w, h);
#ifdef MSET_GPU
  Camera previous = e.raster.camera;
  bool zoom_changed = previous.scale && previous.scale != camera.scale;
  bool capture_zoom = e.display && zoom_changed && now - e.last_zoom_change >= .05;
  if (capture_zoom) e.zoom_origin = previous;
  if (e.adjustment_pending && !e.raster.camera.same_view(camera)) {
    e.raster.adjust_filters(e.palette, e.ramp);
    _reset_projection(e);
    e.adjustment_pending = false;
  }
#endif
  if (!e.raster.set_view(camera, *mandelbrot_footer_state(), e.ramp)) {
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
  bool changed = e.raster.present(now, .5);
#ifdef MSET_GPU
  if (e.display) {
    _present_gpu(e, w, h, changed);
    if (e.zoom_origin.scale && (zoom_changed || now - e.last_zoom_change < .05))
      _present_zoom(e, camera, now, zoom_changed, capture_zoom);
  }
  else
#endif
  if (changed && !_upload_texture(e)) return false;

  double max_zoom = e.nav.max_zoom(w, h);
  footer_set_view(log(e.nav.zoom) / log(max_zoom), mset_is_fullscreen(e.window));
  viewer_canvas(e.ui, size, footer_reveal_at(e.ui, now), e.ramp, _paint, &e);
  unsigned events = footer_events();
  if (events && !_handle_controls(e, events, max_zoom)) return false;
#ifdef MSET_GPU
  if (e.display && e.display.export_pending()) cui_request_redraw(e.ui);
#endif
  if (e.raster.motion.active || e.raster.fading || e.workers.active || e.raster.step || events)
    cui_request_redraw(e.ui);
  return true;
}

#ifdef MSET_GPU
static void _present_gpu(Explorer &e, int w, int h, bool changed) {
  Raster *r = &e.raster;
  bool settled = !r.step && !r.motion.active && !r.fading && r.keys;
  if (settled && changed) e.ramp.adjust_index(*mandelbrot_footer_state());
  RasterFrame image = {
    .width = w, .height = h, .pixels = e.raster.shown(),
    .keys = settled ? r.keys : NULL, .palette = e.ramp.indexed.adjusted,
    .palette_rows = e.ramp.index_rows(),
    .key_revision = ((uint64_t)r.generation << 32) | e.key_epoch,
    .palette_revision = e.palette_revision
  };
  e.display.stage(image, changed);
}

static void _present_zoom(Explorer &e, const Camera &camera, double now,
                          bool zoom_changed, bool capture) {
  Raster *r = &e.raster;
  if (!zoom_changed && e.zoom_publication == r.publication) {
    e.display.tick(now);
    return;
  }
  e.zoom_publication = r.publication;
  MsetGpuPlacement position;
  int layers = (*e.projection).prepare(*r, camera, position);
  Placement origin = camera.place(e.zoom_origin, 1, false);
  if (!layers || !origin.ratio) return;
  double x, y, ratio;
  origin.texture_transform(1, x, y, ratio);
  position = (MsetGpuPlacement){x, y, ratio, position.exact};
  e.display.zoom((ZoomFrame){
    .layers = e.projection.layers, .count = layers, .placement = position,
    .now = now, .capture = capture, .opacity = motion_opacity
  });
}

static void _reset_projection(Explorer &e) {
  (*e.projection).invalidate();
  e.display.reset();
}
#endif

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

static bool _handle_controls(Explorer &e, unsigned events, double max_zoom) {
  if (events & (1u << FULLSCREEN)) mset_fullscreen(e.window);
  if (events & (1u << DEPTH)) e.nav.depth(footer_depth(), max_zoom);
  if (footer_palette_changed(events) && !_apply_palette(e)) return false;
  _share(e, events);
  return true;
}

static bool _apply_palette(Explorer &e) {
  MapSettings *settings = mandelbrot_footer_state();
#ifdef MSET_GPU
  if (e.display) {
    bool same_keys = e.ramp.count && e.palette.same_keys(*settings);
    e.palette = *settings;
    e.palette_revision++;
    if (same_keys) {
      e.ramp.adjust_index(e.palette);
      e.adjustment_pending = !e.raster.step && !e.raster.motion.active &&
                             !e.raster.fading && e.raster.keys && !e.workers.active;
      if (!e.adjustment_pending) {
        e.raster.adjust_filters(e.palette, e.ramp);
        _reset_projection(e);
      }
      return true;
    }
    e.adjustment_pending = false;
    e.key_epoch++;
    _reset_projection(e);
  }
#endif
  if (!e.ramp.generate(*settings)) {
    fprintf(stderr, "Could not generate the %s palette.\n", APP_NAME);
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
  if (e.updates.visible || e.menu.presenting() || (e.crash && e.crash.preview)) return;
  if (begin) e.gesture.release(-1);
  if (begin && !e.gesture.count &&
      e.gesture.press(e.ui, -1, x, y, e.raster.camera.width, e.raster.camera.height, true))
    _begin_move(*e);
  if ((!end || factor != 1) && e.gesture.track(-1, x, y, factor)) _apply_move(*e);
  if (end) e.gesture.release(-1);
}

static bool _viewer_input(Ui ui, const cui_input_event *ev, void *user) {
  Explorer *e = user;
  if (e.updates.visible || e.menu.presenting() || AppCrashNotice.owns_input(e.crash, ui, ev)) return false;
  switch (ev.kind) {
  case CUI_INPUT_MOUSE_MOVE: {
    if (!e.gesture.count) footer_mouse_focus();
    int target = e.gesture.motion(ui, 0, ev.position.x, ev.position.y, true, true,
                                  ui.mouse_down(CUI_MOUSE_LEFT), Time.monotonic().total_seconds());
    if (target == POINTER_PLOT) _apply_move(*e);
    e.pointer = ev.position;
    e.inside = true;
    break;
  }
  case CUI_INPUT_MOUSE_BUTTON:
    if (ev.button != CUI_MOUSE_LEFT) break;
    if (!ev.down) return e.gesture.up(0, true, Time.monotonic().total_seconds()) == POINTER_PLOT;
    if (!e.inside || e.gesture.count) return true;
    int target = e.gesture.down(ui, 0, e.pointer.x, e.pointer.y, e.raster.camera.width,
                                e.raster.camera.height, true, true, Time.monotonic().total_seconds());
    if (target == POINTER_PLOT) {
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
    return false;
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
    if (ev.down && ev.key == CUI_KEY_TAB) footer_keyboard(true, Time.monotonic().total_seconds());
    break;
  case CUI_INPUT_MOUSE_LEAVE:
    e.inside = false;
    e.gesture.leave(Time.monotonic().total_seconds());
    break;
  case CUI_INPUT_FOCUS:
    if (!ev.focused) {
      e.gesture = (CanvasGesture){0};
      footer_keyboard(false, Time.monotonic().total_seconds());
    }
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
  if (events & (1u << POST_VIEW)) {
#ifdef MSET_GPU
    if (!e.display || !e.display.export_image(e.window, true, fragment))
#endif
      mset_post(e.window, fragment, e.raster.shown(), e.raster.camera.width, e.raster.camera.height);
  }
  if (events & (1u << DOWNLOAD_IMAGE)) {
#ifdef MSET_GPU
    if (!e.display || !e.display.export_image(e.window, false, NULL))
#endif
      mset_save_image(e.raster.shown(), e.raster.camera.width, e.raster.camera.height);
  }
  if (events & (1u << AUTHOR_LINK)) mset_open_url("https://flake.org");
  if (events & (1u << REPO_LINK)) mset_open_url("https://github.com/gwf/x2c-mset");
  if (events & (1u << X2C_LINK)) mset_open_url("https://x2c-lang.dev");
}
