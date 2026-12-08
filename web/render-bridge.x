// One instance owns the raster. Each worker instance uses only the job buffer.
#include "../navigation.x"

static Raster raster;
static Navigation nav;
static MapSettings settings;
static ColorRamp ramp;
static RenderBatch batch;

void view_seek(double real, double imaginary, double zoom) {
  if (!nav.zoom) nav = home_navigation();
  nav.seek(real, imaginary, zoom);
}
int view_frame(int w, int h, double now) {
  if (!nav.zoom) nav = home_navigation();
  return nav.frame(raster, w, h, now, settings, ramp);
}
void view_move(double x, double y, double to_x, double to_y, double factor) {
  Camera c = nav.camera(raster.camera.width, raster.camera.height);
  nav.move(c, x, y, to_x, to_y, factor);
}
void view_scroll(double x, double y, double octaves) {
  nav.scroll(raster.camera.width, raster.camera.height, x, y, octaves);
}
void view_home(double now) { nav.fly(now); }
void view_depth(double value) { nav.depth(value, nav.max_zoom(raster.camera.width, raster.camera.height)); }
double view_zoom(void) => nav.zoom;
double view_real(void) => nav.zoom == 1 ? -.5 : nav.real;
double view_imaginary(void) => nav.zoom == 1 ? 0 : nav.imaginary;
double view_slider(void) => log(nav.zoom) / log(nav.max_zoom(raster.camera.width, raster.camera.height));
int view_flying(void) => nav.flight_to != 0;
int view_at_home(void) => nav.zoom == 1 && nav.deep_zoom > 1;

cui_color *view_colors(void) => ramp.colors;
float *view_positions(void) => ramp.positions;
void view_palette(int count, int rotation, int cycles, int saturation, int brightness) {
  ramp.count = count;
  settings = (MapSettings){.rotation = rotation, .cycles = cycles, .saturation = saturation, .brightness = brightness};
  raster.recolor(settings, ramp);
}
const cui_color *view_pixels(void) => raster.shown();
int view_present(double now, double duration) { return raster.present(now, duration); }
int view_fading(void) => raster.fading || raster.motion.active;
int view_step(void) => raster.step;
int view_covered(void) => raster.covered;
int view_preview_ready(void) => raster.limit == DETAIL_LIMIT || !raster.step;
int view_points(void) => (int)raster.points;
RenderBatch *view_jobs(void) => &batch;
int view_take(void) {
  if (!raster.take(batch)) return 0;
  return offsetof(RenderBatch, jobs) + batch.count * sizeof(RenderJob);
}
void view_run(void) { batch.run(); }
void view_accept(void) { raster.receive(batch); }
