// The browser writes its generated colors and stop positions into Wasm memory.
#include "../canvas.x"

static ColorRamp ramp;

cui_color *footer_colors(void) => ramp.colors;
float *footer_positions(void) => ramp.positions;
void footer_set_ramp_count(int count) { ramp.count = count; }

void footer_web_draw(Ui ui, float width, float height, double now) {
  viewer_canvas(ui, (cui_vec2){width, height}, footer_reveal_at(ui, now), ramp, NULL, NULL);
}

// The footer and fractal renderer use separate Wasm memories. Return the plot
// command synchronously so the host can present it in the wheel callback.
static Ui controls;
static WheelZoom plot;
static int raster_width, raster_height;
static double wheel_octaves;
static bool routed;

static bool _wheel_input(Ui ui, const cui_input_event *event, void *unused) {
  if (event.kind != CUI_INPUT_SCROLL) return false;
  routed = plot.route(ui, raster_width, raster_height, wheel_octaves);
  return routed;
}

void footer_bind_wheel(Ui ui) {
  controls = ui;
  ui.set_input_hook(_wheel_input, NULL);
}

const WheelZoom *footer_wheel(double x, double y, double dx, double dy, int mode, int mods,
                              int width, int height) {
  // DOM reports pixels, lines, or pages. Preserve the browser's zoom sensitivity
  // and convert widget input to CUI units (44 logical pixels per unit).
  double units = mode == 1 ? 1.0 / 3 : mode == 2 ? 80 : .01;
  double pixels = mode == 1 ? 16 : mode == 2 ? controls.viewport_size().y : 1;
  wheel_octaves = log2(1.2) * fmax(-240, fmin(240, -dy * units));
  raster_width = width;
  raster_height = height;
  routed = false;
  cui_input_mouse_move(controls, x, y);
  cui_input_scroll(controls, -dx * pixels / 44, -dy * pixels / 44);
  if (!routed) cui_input_key(controls, 0, false, mods);
  return routed ? &plot : NULL;
}

static CanvasGesture gesture;

// Translate the routed result to CUI input. The DOM adapter captures the
// pointer and presents the camera in the renderer's separate Wasm instance.
enum { POINTER_DOWN, POINTER_MOVE, POINTER_UP, POINTER_CANCEL, POINTER_EXIT };

int viewer_pointer(int phase, int id, double x, double y, int w, int h, bool mouse,
                   bool primary, bool held, int mods, double now) {
  int target;
  switch (phase) {
  case POINTER_DOWN: target = gesture.down(controls, id, x, y, w, h, mouse, primary, now); break;
  case POINTER_MOVE: target = gesture.motion(controls, id, x, y, mouse, primary, held, now); break;
  case POINTER_UP: case POINTER_CANCEL: target = gesture.up(id, mouse, now); break;
  case POINTER_EXIT: target = gesture.leave(now); break;
  default: return POINTER_NONE;
  }
  if (target == POINTER_FOOTER) {
    cui_input_key(controls, 0, false, mods);
    cui_input_mouse_move(controls, phase == POINTER_CANCEL ? -1 : x, phase == POINTER_CANCEL ? -1 : y);
    if (phase != POINTER_MOVE) cui_input_mouse_button(controls, CUI_MOUSE_LEFT, phase == POINTER_DOWN);
  } else if (target == POINTER_LEAVE) cui_input_mouse_leave(controls);
  return target;
}

int viewer_cursor(double x, double y, double height) => gesture.cursor(x, y, height);
int plot_contacts(void) => gesture.count;
const PlotMove *plot_move(void) => &gesture.move;
bool footer_held(void) => gesture.footer_owner == POINTER_FOOTER;
void plot_cancel(void) { gesture.count = 0; }
void viewer_blur(void) {
  if (gesture.footer_owner == POINTER_FOOTER) {
    cui_input_mouse_move(controls, -1, -1);
    cui_input_mouse_button(controls, CUI_MOUSE_LEFT, false);
  }
  gesture = (CanvasGesture){0};
  cui_input_mouse_leave(controls);
}
