// The browser writes its generated colors and stop positions into Wasm memory.
#include "../footer-ui.x"

static ColorRamp ramp;

cui_color *footer_colors(void) => ramp.colors;
float *footer_positions(void) => ramp.positions;
void footer_set_ramp_count(int count) { ramp.count = count; }

void footer_web_draw(Ui ui, float width, float height, float reveal) {
  footer_draw(ui, (cui_vec2){width, height}, reveal, ramp);
}
