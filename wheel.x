#include "footer-ui.x"

// Resolve each ordered CUI scroll before widgets accumulate wheel deltas for a frame.
// Coordinates in the resulting command are pixels in the fractal raster.
typedef struct WheelZoom {
  double x, y, octaves;
} WheelZoom;

bool WheelZoom.route(WheelZoom &zoom, Ui ui, int width, int height, double octaves) {
  cui_vec2 p = ui.mouse_pos(), size = ui.viewport_size();
  if (width <= 0 || height <= 0 || p.x < 0 || p.y < 0 || p.x >= size.x || p.y >= size.y)
    return false;
  cui_rect toolbar = cui_get_rect(ui, cui_make_id(ui, "toolbar"));
  if ((toolbar.h > 0 && p.y >= toolbar.y) || footer_over_info(p.x, p.y) || footer_over_panel(p.x, p.y))
    return false;

  zoom = (WheelZoom){(double)p.x * width / size.x, (double)p.y * height / size.y, octaves};
  return true;
}
