import "x2cui" with Ui;
#include "footer.x"
#include <string.h>
#include "time.x"

// These IDs also identify the equivalent accessible controls in footer.js.
enum {
  PREVIOUS = 1, NEXT, RAMP, TRAY, FULLSCREEN, DEPTH, INFO,
  COPY_LINK, COPY_EMBED, AUTHOR_LINK, X2C_LINK, DOWNLOAD_IMAGE, POST_VIEW,
  STOPS, CYCLES, PHASE, SATURATION, CONTRAST, BRIGHTNESS,
  ACCEPT_PALETTE, RESET_PALETTE, CANCEL_PALETTE, REPO_LINK, RESET_VIEW, HOME_LINK, CONTROL_COUNT
};
enum { PALETTE_CHANGED = CONTROL_COUNT };
enum { INFO_OPEN = 1, PALETTE_OPEN = 2 };

static cui_rect bounds[CONTROL_COUNT];
static Ui context;
static unsigned events;
static bool fullscreen;
static bool app_menu;

void footer_app_menu(bool enabled) { app_menu = enabled; }
static float depth;
static MapSettings opening;
static MapSettings *editing;
static bool close_palette, dismissing_tray, dismissing_menu;
static int mirror_focus;
// footer.js reports what a Post click did: 1 copied the image, 2 could not.
static int post_notice;

// The host supplies monotonic seconds for input and drawing, including after idle.
static bool expanded, keyboard_visible, reveal_target;
static double hide_at, previous_frame, reveal_phase;

bool footer_reveal(void) {
  bool changed = !expanded;
  hide_at = 0;
  expanded = true;
  return changed;
}

bool footer_hide(double now, bool touch) {
  if (!expanded || keyboard_visible || hide_at) return false;
  hide_at = now + (touch ? 2.2 : .25);
  return true;
}

void footer_mouse_focus(void) { keyboard_visible = false; }

void footer_keyboard(bool focused, double now) {
  keyboard_visible = focused;
  if (focused) footer_reveal();
  else footer_hide(now, false);
}

// The host captures the first touch in the closed strip until release.
enum { FOOTER_ZONE = 1, REVEAL_TOUCH = 2, REDRAW_FOOTER = 4 };
int footer_proximity(double y, double height, bool mouse, bool down, bool hover, double now) {
  if (y >= height - (expanded ? 64 : 24)) {
    int result = FOOTER_ZONE;
    if (down && !mouse && !expanded) result |= REVEAL_TOUCH;
    if ((down || mouse) && footer_reveal()) result |= REDRAW_FOOTER;
    return result;
  }
  return hover && footer_hide(now, false) ? REDRAW_FOOTER : 0;
}

bool footer_over_strip(double y, double height) => y >= height - (expanded ? 56 : 22);

float footer_reveal_at(Ui ui, double now) {
  if (hide_at && now >= hide_at) {
    expanded = false;
    hide_at = 0;
  }
  if (hide_at) cui_request_wakeup(ui, hide_at - now);
  bool target = expanded || ui.popover_is_open("palette");
  double elapsed = target == reveal_target ? fmax(0, now - previous_frame) : 0;
  previous_frame = now;
  reveal_target = target;
  // Keep the current position when the mouse reverses a partially open row.
  if (reveal_phase != target) {
    if (cui_theme_get(ui).motion == 0) reveal_phase = target;
    else if (target) reveal_phase = fmin(1, reveal_phase + elapsed / .180);
    else reveal_phase = fmax(0, reveal_phase - elapsed / .140);
    cui_request_redraw(ui);
  }
  double closed = 1 - reveal_phase;
  return 1 - closed * closed * closed;
}

void footer_draw(Ui ui, cui_vec2 size, float reveal, ColorRamp &ramp) {
  context = ui;
  if (!ui.popover_is_open("info")) post_notice = 0;
  if (editing && cui_mouse_clicked(ui, CUI_MOUSE_LEFT)) {
    cui_vec2 p = ui.mouse_pos();
    cui_rect b = bounds[TRAY];
    dismissing_tray = p.x >= b.x && p.x < b.x + b.w && p.y >= b.y && p.y < b.y + b.h;
  }
  memset(bounds, 0, sizeof bounds);
  ui.column (width: fill, height: fill) {
    _info_card(ui, size.x, size.y);
    ui.spacer();
    _toolbar(ui, size.x, reveal, ramp);
  }
  if (!ui.mouse_down(CUI_MOUSE_LEFT)) dismissing_tray = dismissing_menu = false;
  // Popup actions run inside a scoped widget ID. Close the outer popover
  // here, in the same ID scope where it was opened.
  if (close_palette) {
    ui.popover_close("palette");
    close_palette = false;
  }
  if (editing && !ui.popover_is_open("palette")) {
    _restore_palette();
    editing = NULL;
  }
}

void footer_post_notice(int notice) { post_notice = notice; }

void footer_mirror_focus(int id) { mirror_focus = id; }

static void _highlight(Ui ui, int id) {
  if (id == mirror_focus && bounds[id].w > 0)
    cui_draw_rect_border(ui, bounds[id], CUI_CORNERS(3), CUI_RGBA(0), CUI_RGB(0xc9dfff), 2);
}

static void _mark(Ui ui, int id) {
  bounds[id] = ui.last_rect();
  _highlight(ui, id);
}

static void _changed(int id) { events |= 1u << id; }
bool footer_palette_changed(unsigned actions) => (actions & (1u << PALETTE_CHANGED)) != 0;

unsigned footer_events(void) {
  unsigned result = events;
  events = 0;
  return result;
}
cui_rect *footer_bounds(void) => bounds;
int footer_control_at(double x, double y) {
  for (int id = 1; id < CONTROL_COUNT; id++) {
    cui_rect b = bounds[id];
    if (x >= b.x && y >= b.y && x < b.x + b.w && y < b.y + b.h) return id;
  }
  return 0;
}

int footer_popup(void) {
  if (!context) return 0;
  int info = context.popover_is_open("info") ? INFO_OPEN : 0;
  int palette = context.popover_is_open("palette") ? PALETTE_OPEN : 0;
  return info | palette;
}

int footer_over_panel(float x, float y) {
  if (!context) return 0;
  const char *ids[] = {"info", "palette"};
  for (int i = 0; i < 2; i++) {
    if (!context.popover_is_open(ids[i])) continue;
    cui_rect r = cui_get_rect(context, cui_make_id(context, ids[i]));
    if (x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h) return 1;
  }
  return 0;
}

int footer_over_info(float x, float y) {
  if (!context) return 0;
  cui_rect pill = cui_get_rect(context, cui_make_id(context, "info-pill"));
  return x >= pill.x && x < pill.x + pill.w && y >= pill.y && y < pill.y + pill.h;
}

void footer_set_view(float position, bool full) {
  depth = position;
  fullscreen = full;
}

float footer_depth(void) => depth;

static void _restore_palette(void) {
  if (editing) {
    *editing = opening;
    _changed(PALETTE_CHANGED);
  }
}

void footer_adjust(int id, int v) {
  MapSettings *s = mandelbrot_footer_state();
  switch (id) {
  case NEXT:
  case PREVIOUS:
    if (editing) {
      _restore_palette();
      editing = NULL;
      close_palette = true;
    }
    mandelbrot_footer_step(id == NEXT ? 1 : -1);
    break;
  case RAMP:
  case PHASE:
    if ((v % 360 + 360) % 360 == (int)s.rotation) return;
    mandelbrot_footer_rotate(v);
    break;
  case STOPS:
    s.stops = fmax(2, fmin(MAX_STOPS, v));
    break;
  case CYCLES:
    s.cycles = fmax(1, fmin(10, v));
    break;
  case SATURATION:
    s.saturation = fmax(0, fmin(200, v));
    break;
  case CONTRAST:
    s.contrast = fmax(0, fmin(200, v));
    break;
  case BRIGHTNESS:
    s.brightness = fmax(0, fmin(200, v));
    break;
  case RESET_PALETTE:
    _restore_palette();
    return;
  case ACCEPT_PALETTE:
    editing = NULL;
    close_palette = true;
    return;
  case CANCEL_PALETTE:
    _restore_palette();
    editing = NULL;
    close_palette = true;
    return;
  case INFO:
    context.popover_close("palette");
    context.popover_toggle("info");
    return;
  case TRAY:
    context.popover_close("info");
    if (!context.popover_is_open("palette")) {
      editing = s;
      opening = *s;
    }
    context.popover_toggle("palette");
    return;
  default:
    return;
  }
  _changed(PALETTE_CHANGED);
}

void footer_dismiss(void) {
  int popup = footer_popup();
  if (popup & PALETTE_OPEN) footer_adjust(ACCEPT_PALETTE, 0);
  if (popup & INFO_OPEN) context.popover_close("info");
}

static void _paint_ramp(Ui ui, cui_rect r, void *user) {
  const ColorRamp *color_ramp = user;
  MapSettings *s = mandelbrot_footer_state();
  if (color_ramp.count < 2 || color_ramp.count > MAX_STOPS) return;
  for (int x = 0; x < ceilf(r.w); x++) {
    double t = (x + .5) / fmax(1, r.w) * s.cycles - s.rotation / 360.;
    t -= floor(t);
    int i = 0;
    while (i + 1 < color_ramp.count && color_ramp.positions[i + 1] <= t)
      i++;
    int j = (i + 1) % color_ramp.count;
    double f = (t - color_ramp.positions[i]) /
               fmax(.000001, (j ? color_ramp.positions[j] : 1) - color_ramp.positions[i]);
    const unsigned char *lo = (const unsigned char *)&color_ramp.colors[i];
    const unsigned char *hi = (const unsigned char *)&color_ramp.colors[j];
    float rgb[3];
    for (int c = 0; c < 3; c++)
      rgb[c] = lo[c] + (hi[c] - lo[c]) * f;
    float y = .2126 * rgb[0] + .7152 * rgb[1] + .0722 * rgb[2];
    for (int c = 0; c < 3; c++)
      rgb[c] = fmin(255, fmax(0, y + (rgb[c] - y) * s.saturation / 100) * s.brightness / 100);
    // Shorten only the outer four columns to follow the semicircular ends.
    float edge = fmaxf(0, 4 - fminf(x + .5f, r.w - x - .5f));
    float half = edge > 0 ? sqrtf(fmaxf(0, 16 - edge * edge)) : 4;
    ui.draw_rect(
        cui_rect.of(x: r.x + x, y: r.y + r.h / 2 - half, w: fminf(1, r.w - x), h: 2 * half),
        CUI_CORNERS(0), (cui_color){rgb[0], rgb[1], rgb[2], 255});
  }
}

bool footer_ramp_key(int key) {
  int angle = mandelbrot_footer_state().rotation;
  switch (key) {
  case CUI_KEY_LEFT: angle -= 5; break;
  case CUI_KEY_RIGHT: angle += 5; break;
  case CUI_KEY_HOME: angle = 0; break;
  case CUI_KEY_END: angle = 359; break;
  default: return false;
  }
  footer_adjust(RAMP, angle);
  return true;
}

static void _ramp(Ui ui, ColorRamp &ramp) {
  static float origin;
  static int angle;
  static bool dragging;
  cui_canvas_result hit = ui.canvas_input("palette-ramp", CUI_FILL, CUI_PX(30), _paint_ramp, &ramp, 0);
  bounds[RAMP] = hit.rect;
  _highlight(ui, RAMP);
  if (hit.pressed && !dragging) {
    origin = ui.mouse_pos().x;
    angle = mandelbrot_footer_state().rotation;
    dragging = true;
    cui_request_component_focus(ui, ui.last_id());
  }
  if (dragging && ui.mouse_down(CUI_MOUSE_LEFT))
    footer_adjust(RAMP, angle + roundf(360 * mandelbrot_footer_state().cycles *
                                       (ui.mouse_pos().x - origin) / fmaxf(1, hit.rect.w)));
  else
    dragging = false;
  if (cui_component_has_input(ui, ui.last_id())) {
    const int keys[] = {CUI_KEY_LEFT, CUI_KEY_RIGHT, CUI_KEY_HOME, CUI_KEY_END};
    for (int i = 0; i < 4; i++) if (ui.key_pressed(keys[i])) footer_ramp_key(keys[i]);
  }
}
// Match the stock slider's 22-point hit area and its nine-point end insets.
static void _paint_depth(Ui ui, cui_rect r, void *unused) {
  float cy = r.y + r.h / 2;
  float cx = r.x + 9 + depth * (r.w - 18);
  ui.draw_rect(cui_rect.of(x: r.x, y: cy - 1, w: r.w, h: 2), CUI_CORNERS(1), CUI_RGBA(0xebe5df48));
  ui.draw_rect(cui_rect.of(x: r.x, y: cy - 1, w: cx - r.x, h: 2), CUI_CORNERS(1),
               CUI_RGBA(0xf1e9df79));
  cui_draw_circle(ui, (cui_vec2){cx, cy}, 5, CUI_RGBA(0xf9f2e7c4));
}

void footer_seek(float value) {
  float position = roundf(fminf(1, fmaxf(0, value)) * 1000) / 1000;
  if (position == depth) return;
  depth = position;
  _changed(DEPTH);
}

static void _zoom_slider(Ui ui) {
  cui_canvas_result hit = ui.canvas_input("zoom-depth", CUI_FILL, CUI_PX(22), _paint_depth, NULL, 0);
  float value = depth;
  if (hit.pressed && ui.mouse_down(CUI_MOUSE_LEFT) && hit.rect.w > 18) {
    if (cui_mouse_clicked(ui, CUI_MOUSE_LEFT)) cui_request_component_focus(ui, ui.last_id());
    value = (ui.mouse_pos().x - hit.rect.x - 9) / (hit.rect.w - 18);
  }
  if (cui_component_has_input(ui, ui.last_id())) {
    float step = (cui_key_mods(ui) & CUI_MOD_SHIFT) ? .01f : .001f;
    if (ui.key_pressed(CUI_KEY_LEFT) || ui.key_pressed(CUI_KEY_DOWN)) value -= step;
    if (ui.key_pressed(CUI_KEY_RIGHT) || ui.key_pressed(CUI_KEY_UP)) value += step;
    if (ui.key_pressed(CUI_KEY_HOME)) value = 0;
    if (ui.key_pressed(CUI_KEY_END)) value = 1;
  }
  if (value != depth) footer_seek(value);
  _mark(ui, DEPTH);
  if (cui_focus_visible(ui, ui.last_id()))
    cui_draw_rect_border(ui, hit.rect, CUI_CORNERS(3), CUI_RGBA(0), CUI_RGB(0xc9dfff), 1);
}

static void _dial(Ui ui, int id, const char *label, unsigned val, int low, int high, int reset,
                  float size, const char *unit) {
  float value = val;
  ui.column (width: 62, align: center) {
    if (ui.knob(label, value, low, high, step: 1, reset: reset, size: size, unit: unit))
      footer_adjust(id, lroundf(value));
    _mark(ui, id);
  }
}

static void _first_dials(Ui ui, float size) {
  MapSettings *s = mandelbrot_footer_state();
  _dial(ui, STOPS, "Stops", s.stops, 2, MAX_STOPS, DEFAULT_STOPS, size, "");
  _dial(ui, CYCLES, "Cycles", s.cycles, 1, 10, DEFAULT_CYCLES, size, "");
  _dial(ui, PHASE, "Phase", s.rotation, 0, 359, DEFAULT_ROTATION, size, "°");
}

static void _last_dials(Ui ui, float size) {
  MapSettings *s = mandelbrot_footer_state();
  _dial(ui, SATURATION, "Saturation", s.saturation, 0, 200, DEFAULT_SATURATION, size, "%");
  _dial(ui, CONTRAST, "Contrast", s.contrast, 0, 200, DEFAULT_CONTRAST, size, "%");
  _dial(ui, BRIGHTNESS, "Brightness", s.brightness, 0, 200, DEFAULT_BRIGHTNESS, size, "%");
}

static void _actions(Ui ui) {
  if (ui.icon_button(x, size: sm, tooltip: "Cancel palette changes"))
    footer_adjust(CANCEL_PALETTE, 0);
  _mark(ui, CANCEL_PALETTE);
  if (ui.icon_button(undo_2, size: sm, tooltip: "Restore opening values"))
    footer_adjust(RESET_PALETTE, 0);
  _mark(ui, RESET_PALETTE);
  if (ui.icon_button(check, size: sm, tooltip: "Accept palette changes"))
    footer_adjust(ACCEPT_PALETTE, 0);
  _mark(ui, ACCEPT_PALETTE);
}

static void _tray(Ui ui, bool compact, bool actions_below, float size) {
  ui.row (width: fill, gap: 4, align: center, justify: center) {
    if (compact) {
      ui.column (gap: 4) {
        ui.row (gap: 4, align: center) { _first_dials(ui, size); }
        ui.box (width: fill, height: 1, bg: CUI_RGBA(0xffffff38)) {}
        ui.row (gap: 4) { _last_dials(ui, size); }
      }
    } else {
      _first_dials(ui, size);
      ui.box (width: 1, height: size, bg: CUI_RGBA(0xffffff38)) {}
      _last_dials(ui, size);
    }
    if (!actions_below) ui.column (gap: 2) { _actions(ui); }
  }
  if (actions_below) ui.row (width: fill, gap: 4, justify: center) { _actions(ui); }
}
// The last copy action and when it happened, so its row can confirm the copy briefly.
// Measure elapsed time because the host caps each frame's step after idle.
static int copied;
static double copied_at;
// The host handles the selected action after the frame.
static void _action(Ui ui, int id, const char *icon, const char *title, const char *detail,
                    bool brief) {
  double since = Time.monotonic().total_seconds() - copied_at;
  bool done = copied == id && since < 1.5;
  if (done) cui_request_wakeup(ui, (float)(1.5 - since));
  if (done) detail = "Copied";
  const char *symbol = done ? CUI_ICON_CHECK : icon;
  bool clicked = false;
  if (app_menu) {
    // Lay out the icon at the first line inside the same hit target as the text.
    ui.box (dir: stack, width: fill, pad_left: 12) {
      clicked = ui.list_item(title, icon: "", subtitle: brief ? NULL : detail);
      _mark(ui, id);
      ui.row (pad_top: 11) { ui.icon(symbol, 16, text_secondary); }
    }
  } else {
    clicked = ui.list_item(title, icon: symbol, subtitle: brief ? NULL : detail);
    _mark(ui, id);
  }
  if (clicked) {
    _changed(id);
    if (id == COPY_LINK || id == COPY_EMBED) {
      copied = id;
      copied_at = Time.monotonic().total_seconds();
    }
  }
}

static void _info_card(Ui ui, float width, float height) {
  bool tight = height < (app_menu ? 488 : 400);
  bool short_panel = app_menu && height < 360;
  ui.row (width: fill, pad: app_menu ? 0 : 6, justify: end) {
    cui_vec2 mouse = ui.mouse_pos();
    bool emphasized =
        footer_over_info(mouse.x, mouse.y) || mirror_focus == INFO || ui.popover_is_open("info");
    float emphasis =
        cui_animate_spring(ui, cui_make_id(ui, "info-emphasis"), emphasized ? 1 : 0, .16f, 0);
    cui_color background = CUI_RGBA(0x0e0f1200);
    if (!app_menu) background.a = (unsigned char)(150 * emphasis);
    ui.box (id: "info-pill", dir: row, align: center, radius: 14, bg: background,
           opacity: app_menu ? 1 : .6f + .4f * emphasis) {
      if (app_menu) {
        // The centered panel closes on press outside its anchor. Do not reopen on release.
        if (ui.popover_is_open("info") && cui_mouse_clicked(ui, CUI_MOUSE_LEFT))
          dismissing_menu = footer_over_info(mouse.x, mouse.y);
        if (ui.icon_button(ellipsis, size: lg) && !dismissing_menu) footer_adjust(INFO, 0);
      } else if (ui.icon_button(info, size: sm, tooltip: "Help & Share")) footer_adjust(INFO, 0);
      _mark(ui, INFO);
    }
  }
  // Anchor the Home Screen panel to the full width below the menu button.
  if (app_menu) ui.canvas("menu-anchor", fill, CUI_PX(0), NULL, NULL, 0);
  ui.popover ("info", width: fminf(short_panel ? 484 : 300, width - 20),
             placement: app_menu ? CUI_PLACE_BOTTOM : CUI_PLACE_BOTTOM_END,
             pad: short_panel ? 5 : tight ? 10 : 14, gap: short_panel ? 1 : tight ? 3 : 6) {
    ui.heading(app_menu ? "MSet" : "Help & Share", 4);
    // A wider panel keeps the instructions on one line in short landscape views.
    if (app_menu || height >= 280)
      ui.secondary("Drag to pan. Scroll or pinch to zoom. Edit the color map at the bottom.");
    if (!tight) ui.gap(4);
    ui.column (width: fill, gap: 0) {
      const char *posted = "Share this view";
      if (post_notice == 1) posted = "Image copied. Paste it into your post.";
      if (post_notice == 2) posted = "Use Download image to attach a picture.";
      _action(ui, POST_VIEW, CUI_ICON_SHARE_2, "Social post", posted, tight);
      _action(ui, COPY_LINK, CUI_ICON_LINK, "Copy link", "Opens this view as a full page", tight);
      _action(ui, COPY_EMBED, CUI_ICON_CODE, "Copy embed", "An iframe for your own page", tight);
      _action(ui, DOWNLOAD_IMAGE, CUI_ICON_DOWNLOAD, "Download image", "Saves this view as a PNG",
              tight);
    }
    if (!tight && !app_menu) ui.gap(4);
    if (app_menu) {
      ui.separator();
      _action(ui, RESET_VIEW, CUI_ICON_ROTATE_CCW, "Reset view and palette", NULL, true);
      ui.separator();
    }
    ui.row (width: fill, wrap: true, gap: 4, align: center) {
      ui.secondary("Made by");
      if (ui.link("GWF")) _changed(AUTHOR_LINK);
      _mark(ui, AUTHOR_LINK);
      ui.secondary("in");
      ui.row (gap: 0, align: center) {
        if (ui.link("x2c")) _changed(X2C_LINK);
        _mark(ui, X2C_LINK);
        ui.secondary(".");
      }
      if (ui.link("GitHub")) _changed(REPO_LINK);
      _mark(ui, REPO_LINK);
      if (app_menu) {
        ui.secondary("\xc2\xb7");
        if (ui.link("MSet home")) _changed(HOME_LINK);
        _mark(ui, HOME_LINK);
      }
    }
  }
}

static void _toolbar(Ui ui, float width, float reveal, ColorRamp &ramp) {
  ui.column (id: "toolbar", width: fill, bg: CUI_RGBA(0x0e0f12e6), pad_x: 6) {
    // Each dial gets 62 points for its label. Allow four points between
    // columns, 30 for the actions and ten points of padding at each edge.
    bool compact = width < 463;
    bool actions_below = width < 265;
    if (ui.popover_is_open("palette")) {
      // Anchor the floating tray to the full toolbar width.
      ui.canvas("palette-anchor", CUI_FILL, CUI_PX(1), NULL, NULL, 0);
      float tray_width = compact ? 253 : 451;
      if (actions_below) tray_width = 219;
      ui.popover ("palette", placement: top, pad: 10, gap: 4, width: tray_width) {
        _tray(ui, compact, actions_below, width < 600 ? 34 : 44);
      }
    }
    if (!ui.popover_is_open("palette")) {
      _zoom_slider(ui);
    }
    if (reveal > 0) _toolbar_buttons(ui, reveal, ramp);
  }
}

static void _toolbar_buttons(Ui ui, float reveal, ColorRamp &ramp) {
  ui.box (width: fill, height: 34 * reveal, clip: true) {
    ui.row (width: fill, height: 34, gap: 2, pad_bottom: 4, align: center) {
      if (ui.icon_button(chevron_left, size: sm, disabled: mandelbrot_footer_state().index == 0,
                         tooltip: "Previous palette"))
        footer_adjust(PREVIOUS, 0);
      _mark(ui, PREVIOUS);
      if (ui.icon_button(chevron_right, size: sm, tooltip: "Next palette")) footer_adjust(NEXT, 0);
      _mark(ui, NEXT);
      ui.box (width: fill, pad_x: 6) { _ramp(ui, ramp); }
      if (ui.icon_button(sliders_horizontal, size: sm, tooltip: "Palette settings"))
        footer_adjust(dismissing_tray ? CANCEL_PALETTE : TRAY, 0);
      _mark(ui, TRAY);
      if (ui.icon_button(maximize_2, size: sm,
                         tooltip: fullscreen ? "Exit fullscreen" : "Enter fullscreen"))
        _changed(FULLSCREEN);
      _mark(ui, FULLSCREEN);
    }
  }
}
