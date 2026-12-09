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

int plot_press(int id, double x, double y, int w, int h, bool primary) =>
  gesture.press(controls, id, x, y, w, h, primary) ? gesture.count : 0;

const PlotMove *plot_track(int id, double x, double y) =>
  gesture.track(id, x, y, 1) ? &gesture.move : NULL;

// -1 for an unrelated pointer, otherwise the number of contacts still held.
int plot_release(int id) => gesture.release(id) ? gesture.count : -1;
void plot_cancel(void) { gesture.count = 0; }
