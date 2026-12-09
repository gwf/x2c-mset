#include "footer-ui.x"

// Resolve each ordered CUI scroll before widgets accumulate wheel deltas for a frame.
// Coordinates in the resulting command are pixels in the fractal raster.
typedef struct WheelZoom {
  double x, y, octaves;
} WheelZoom;

// The browser supplies a transparent canvas over WebGL. Native paints the raster here.
void viewer_canvas(Ui ui, cui_vec2 size, float reveal, ColorRamp &ramp, cui_paint_fn paint, void *user) {
  ui.box (dir: stack, width: fill, height: fill, pad: 0) {
    ui.canvas("fractal", fill, fill, paint, user, 0);
    footer_draw(ui, size, reveal, ramp);
  }
}

static bool _on_plot(Ui ui, cui_rect rect, double x, double y) {
  if (x < rect.x || y < rect.y || x >= rect.x + rect.w || y >= rect.y + rect.h) return false;
  cui_rect toolbar = cui_get_rect(ui, cui_make_id(ui, "toolbar"));
  return !(toolbar.h > 0 && y >= toolbar.y) && !footer_over_info(x, y) && !footer_over_panel(x, y);
}

bool WheelZoom.route(WheelZoom &zoom, Ui ui, int width, int height, double octaves) {
  cui_vec2 p = ui.mouse_pos();
  cui_rect rect = cui_get_rect(ui, cui_make_id(ui, "fractal"));
  if (width <= 0 || height <= 0 || !_on_plot(ui, rect, p.x, p.y)) return false;
  zoom = (WheelZoom){(double)(p.x - rect.x) * width / rect.w, (double)(p.y - rect.y) * height / rect.h, octaves};
  return true;
}

typedef struct PlotPoint { double x, y; } PlotPoint;
typedef struct PlotMove { PlotPoint from, to; double factor; } PlotMove;

// Routing results for the platform input adapters. FOOTER delivers an event
// to CUI. REVEAL captures the first touch without activating a widget.
enum { POINTER_NONE, POINTER_PLOT, POINTER_FOOTER, POINTER_REVEAL, POINTER_LEAVE, POINTER_REDRAW };

typedef struct CanvasGesture {
  int footer_owner, footer_id, pressed_control;
  bool over_footer;
  int count, ids[2];
  PlotPoint points[2], origin, pixels_per_point;
  cui_rect rect;
  double start_span, magnification;
  PlotMove move;
} CanvasGesture;

static PlotPoint _raster_point(const CanvasGesture &g, double x, double y) =>
  (PlotPoint){(x - g.rect.x) * g.pixels_per_point.x, (y - g.rect.y) * g.pixels_per_point.y};

static PlotPoint _center(const CanvasGesture &g) {
  if (g.count == 1) return g.points[0];
  return (PlotPoint){(g.points[0].x + g.points[1].x) * .5, (g.points[0].y + g.points[1].y) * .5};
}

static double _span(const CanvasGesture &g) =>
  g.count == 2 ? hypot(g.points[0].x - g.points[1].x, g.points[0].y - g.points[1].y) : 0;

static void _anchor(CanvasGesture &g) {
  g.origin = _center(g);
  g.start_span = _span(g);
  g.magnification = 1;
}

static int _contact(const CanvasGesture &g, int id) {
  for (int i = 0; i < g.count; i++) if (g.ids[i] == id) return i;
  return -1;
}

// Ownership lasts until release. A change in contact count starts a new
// one- or two-finger segment at the current camera without moving the image.
bool CanvasGesture.press(CanvasGesture &g, Ui ui, int id, double x, double y, int w, int h, bool primary) {
  if (g.footer_owner || g.count == 2 || _contact(g, id) >= 0 || w <= 0 || h <= 0) return false;
  if (!g.count) {
    g.rect = cui_get_rect(ui, cui_make_id(ui, "fractal"));
    if (!primary || !_on_plot(ui, g.rect, x, y)) return false;
    g.pixels_per_point = (PlotPoint){w / (double)g.rect.w, h / (double)g.rect.h};
    footer_dismiss();
  }
  g.ids[g.count] = id;
  g.points[g.count] = _raster_point(g, x, y);
  g.count++;
  _anchor(g);
  return true;
}

bool CanvasGesture.track(CanvasGesture &g, int id, double x, double y, double magnify) {
  int slot = _contact(g, id);
  if (slot < 0) return false;
  g.points[slot] = _raster_point(g, x, y);
  double span = _span(g);
  if (span > 0) {
    if (!g.start_span) g.start_span = span;
    g.magnification = span / g.start_span;
  } else {
    g.magnification *= magnify;
  }
  g.move = (PlotMove){g.origin, _center(g), g.magnification};
  return true;
}

bool CanvasGesture.release(CanvasGesture &g, int id) {
  int slot = _contact(g, id);
  if (slot < 0) return false;
  g.count--;
  if (g.count) {
    g.ids[slot] = g.ids[g.count];
    g.points[slot] = g.points[g.count];
    _anchor(g);
  }
  return true;
}

int CanvasGesture.down(CanvasGesture &g, Ui ui, int id, double x, double y, int w, int h,
                       bool mouse, bool primary, double now) {
  if (g.press(ui, id, x, y, w, h, primary)) return POINTER_PLOT;
  if (!primary || g.count || g.footer_owner) return POINTER_NONE;
  int zone = footer_proximity(y, ui.viewport_size().y, mouse, true, false, now);
  int control = footer_control_at(x, y);
  bool panel = footer_over_panel(x, y);
  if (!panel && !control) footer_dismiss();
  if (!(zone & FOOTER_ZONE) && !control && !panel && !footer_over_info(x, y)) return POINTER_NONE;
  g.footer_id = id;
  g.pressed_control = control;
  g.footer_owner = zone & REVEAL_TOUCH ? POINTER_REVEAL : POINTER_FOOTER;
  g.over_footer = true;
  return g.footer_owner;
}

int CanvasGesture.motion(CanvasGesture &g, Ui ui, int id, double x, double y, bool mouse,
                         bool primary, bool held, double now) {
  if (g.track(id, x, y, 1)) return POINTER_PLOT;
  if (g.footer_owner && g.footer_id != id) return POINTER_NONE;
  if (g.footer_owner == POINTER_REVEAL) return POINTER_REVEAL;
  if (g.count || !primary || (held && !g.footer_owner)) return POINTER_NONE;
  int zone = footer_proximity(y, ui.viewport_size().y, mouse, false, !held, now);
  if (g.footer_owner || (zone & FOOTER_ZONE) || footer_control_at(x, y) || footer_over_info(x, y) || footer_popup()) {
    g.over_footer = true;
    return POINTER_FOOTER;
  }
  if (g.over_footer) {
    g.over_footer = false;
    return POINTER_LEAVE;
  }
  return zone & REDRAW_FOOTER ? POINTER_REDRAW : POINTER_NONE;
}

int CanvasGesture.up(CanvasGesture &g, int id, bool mouse, double now) {
  if (g.release(id)) return POINTER_PLOT;
  if (!g.footer_owner || g.footer_id != id) return POINTER_NONE;
  int owner = g.footer_owner;
  g.footer_owner = g.pressed_control = 0;
  if (!mouse) footer_hide(now, true);
  return owner;
}

int CanvasGesture.leave(CanvasGesture &g, double now) {
  if (g.footer_owner || g.count) return POINTER_NONE;
  bool hovered = g.over_footer;
  g.over_footer = false;
  bool hiding = footer_hide(now, false);
  if (hovered) return POINTER_LEAVE;
  return hiding ? POINTER_REDRAW : POINTER_NONE;
}

int CanvasGesture.cursor(const CanvasGesture &g, double x, double y, double height) {
  if (g.count) return -1;
  int id = g.pressed_control ? g.pressed_control : footer_control_at(x, y);
  if (id >= STOPS && id <= BRIGHTNESS) return CUI_CURSOR_RESIZE_NS;
  if (id == RAMP || id == DEPTH) return CUI_CURSOR_RESIZE_EW;
  if (id == PREVIOUS && !mandelbrot_footer_state().index) return CUI_CURSOR_ARROW;
  if (id) return CUI_CURSOR_HAND;
  if (footer_over_strip(y, height) || footer_over_panel(x, y)) return CUI_CURSOR_ARROW;
  return -1; // Plot crosshair.
}
