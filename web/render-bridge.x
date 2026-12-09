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

// Snapshot original sample grids only after visible and offscreen work settles.
typedef struct ProjectionLayer {
  double pixels, cols, rows, x, y, scale, step, left, top, right, bottom;
} ProjectionLayer;
enum { MOTION_MARGINS = 5 };
static ProjectionLayer descriptors[9 + MAX_PREVIEWS + MOTION_MARGINS];
static Camera source_cameras[9 + MAX_PREVIEWS + MOTION_MARGINS], destination;
static int source_count, origin_index, added_margins;
static Camera published_margin;

ProjectionLayer *view_layer_data(void) => descriptors;
int view_motion_opacity(double elapsed) => motion_opacity(elapsed);
int view_origin_layer(void) => origin_index;
float *view_phases(double width, int dense, int six) => projection_phases(width, dense, six);

static ProjectionLayer describe(const SampleImage &layer) {
  int step = layer.step;
  return (ProjectionLayer){.pixels = (uintptr_t)layer.colors,
      .cols = (layer.camera.width + step - 1) / step, .rows = (layer.camera.height + step - 1) / step, .step = step};
}

int view_cache_layers(void) {
  added_margins = 0;
  published_margin = raster.surroundings.camera;
  source_count = 0;
  if (raster.step || raster.fading || raster.motion.active || nav.flight_to) return 0;
  SampleImage origin = {raster.camera, 1, raster.samples, raster.pixels};
  SampleImage *layers[9 + MAX_PREVIEWS];
  int count = raster.source_layers(raster.camera, layers, &origin);
  for (int i = 0; i < count; i++) {
    SampleImage *layer = layers[i];
    if (!layer->colors) continue;
    if (layer->sparse) return 0; // The raster composites unfinished grids over their underlay.

    if (layer == &origin) origin_index = source_count;
    source_cameras[source_count] = layer->camera;
    descriptors[source_count++] = describe(*layer);
  }
  return source_count;
}

int view_project_layers(void) {
  Camera view = nav.camera(raster.camera.width, raster.camera.height);
  destination = view;
  double previous_spacing = DBL_MAX;
  int first = -1;
  for (int i = 0; i < source_count; i++) {
    Camera src = source_cameras[i];
    ProjectionLayer *layer = descriptors + i;
    // A previously aligned grid can lose priority at the new scale. Let the
    // full compositor reorder the sources before drawing that camera.
    double spacing = src.sample_spacing(view, (int)layer->step);
    if (spacing > previous_spacing) return -1;
    previous_spacing = spacing;
    // Compute the source sample at destination pixel zero first, as in the
    // software projector. Subtract deep world coordinates before converting to GPU floats.
    double ratio = view.scale / src.scale;
    double dx = fma(view.left, ratio, -src.left) + view.offset_x*ratio - src.offset_x;
    double dy = fma(view.top, ratio, -src.top) + view.offset_y*ratio - src.offset_y;
    layer->x = .5 - (dx + .5*layer->step)/ratio;
    layer->y = .5 - (dy + .5*layer->step)/ratio;
    layer->scale = layer->step/ratio;
    layer->left = fmax(0, ceil((-.5 - dx)/ratio));
    layer->top = fmax(0, ceil((-.5 - dy)/ratio));
    layer->right = fmin(view.width, ceil((src.width - .5 - dx)/ratio));
    layer->bottom = fmin(view.height, ceil((src.height - .5 - dy)/ratio));
    if (layer->left == 0 && layer->top == 0 && layer->right == view.width && layer->bottom == view.height) first = i;
  }
  return first;
}

// While the settled image moves, sample the next three-viewport margin.
// Retain the preceding margins at their original positions through reversals.
int view_take_margin(void) {
  if (added_margins == MOTION_MARGINS) return 0;
  batch.count = 0;
  while (batch.count < JOBS_PER_BATCH && raster.take_surroundings(batch.jobs[batch.count], destination, true))
    batch.count++;
  return batch.count ? offsetof(RenderBatch, jobs) + batch.count * sizeof(RenderJob) : 0;
}

int view_new_margin(void) {
  SampleImage *next = &raster.surroundings;
  if (!next->colors || added_margins == MOTION_MARGINS || published_margin.same_view(next->camera)) return -1;
  published_margin = next->camera;
  double size = next->camera.scale * next->step;
  int i = 0;
  while (i < source_count && source_cameras[i].scale * descriptors[i].step > size) i++;
  memmove(source_cameras + i + 1, source_cameras + i, (source_count - i) * sizeof(Camera));
  memmove(descriptors + i + 1, descriptors + i, (source_count - i) * sizeof(ProjectionLayer));
  source_cameras[i] = next->camera;
  descriptors[i] = describe(*next);
  if (i <= origin_index) origin_index++;
  source_count++;
  added_margins++;
  return i;
}
